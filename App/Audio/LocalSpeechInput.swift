import Foundation
import AVFAudio
import IrisSpeech

/// The audio tap copies mono samples only. Resampling, VAD and decoding run on
/// one worker per capture. Generation checks apply at ingress and delivery.
enum LocalDictationEvent:Sendable {
    case began(TimeInterval)
    case decoding
    case result(WhisperEngine.Transcript,TimeInterval,TimeInterval)
    case ignored
    case tooLong
    case failed
}

final class InputResampler {
    private var converter:AVAudioConverter?
    private var inputRate:Double?
    private final class Supply:@unchecked Sendable {
        var buffer:AVAudioPCMBuffer?
        init(_ buffer:AVAudioPCMBuffer) { self.buffer = buffer }
    }
    func samples(_ input:[Float], rate:Double) throws -> [Float] {
        guard rate.isFinite,(8000...192000).contains(rate),!input.isEmpty else { throw WhisperProblem.conversion }
        if rate == 16000 { return input }
        if converter == nil || inputRate != rate {
            guard let from = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
                  let to = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1),
                  let conversion = AVAudioConverter(from:from,to:to) else { throw WhisperProblem.conversion }
            converter = conversion
            inputRate = rate
        }
        let capacity = Int(ceil(Double(input.count)*16000/rate))+256
        guard let converter,
              let src = AVAudioPCMBuffer(pcmFormat:converter.inputFormat,frameCapacity:AVAudioFrameCount(input.count)),
              let dst = AVAudioPCMBuffer(pcmFormat:converter.outputFormat,frameCapacity:AVAudioFrameCount(capacity)),
              let ptr = src.floatChannelData?[0] else { throw WhisperProblem.conversion }
        src.frameLength = src.frameCapacity
        input.withUnsafeBufferPointer { ptr.update(from:$0.baseAddress!,count:$0.count) }
        var problem:NSError?
        let supply = Supply(src)
        let state = converter.convert(to:dst,error:&problem) { _,status in
            guard let data = supply.buffer else { status.pointee = .noDataNow; return nil }
            supply.buffer = nil
            status.pointee = .haveData
            return data
        }
        guard state != .error, problem == nil, let output = dst.floatChannelData?[0] else {
            throw WhisperProblem.conversion
        }
        return Array(UnsafeBufferPointer(start:output,count:Int(dst.frameLength)))
    }
}

final class LocalSpeechStream {
    private enum Decoder {
        case whisper(WhisperEngine)
        case coreML(IrisSpeech)
    }
    private let decoder:Decoder
    private let detector:SpeechDetector16k
    private let language:String
    private let delay:Double
    private var segmenter:SpeechSegmenter
    private var pending = [Float]()
    private var resampler = InputResampler()
    init(choice:RecognitionChoice, files:RecognitionFiles, language:String, delay:Double) throws {
        guard RecognitionLanguage(language).options.contains(choice) else { throw WhisperProblem.model }
        if let weights = choice.asset {
            decoder = .whisper(try WhisperEngine(model:files.path(for:weights)))
        } else if let engine = IrisSpeech.Engine(rawValue:choice.rawValue) {
            decoder = .coreML(try IrisSpeech(engine:engine,folder:files.folder(choice)))
        } else { throw WhisperProblem.model }
        detector = try SpeechDetector16k(model:files.path(for:.detector))
        self.language = language
        self.delay = delay
        segmenter = SpeechSegmenter(delay:delay)
    }

    private func transcribe(_ audio:[Float],ticket:RecognitionTicket) async throws -> WhisperEngine.Transcript? {
        switch decoder {
        case .whisper(let engine):
            guard let output = try engine.transcribe(audio,locale:language,ticket:ticket),
                  output.confidence >= 0.45,output.silence < 0.70 else { return nil }
            return output
        case .coreML(let engine):
            let words = try await engine.recognize(audio).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !ticket.cancelled else { throw CancellationError() }
            let text = language == "zh-CN" ?
                words.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? words : words
            // Never borrow a Whisper confidence threshold for another model.
            // A voice-only call needs explicit confirmation on this path.
            return .init(text:text,silence:0,confidence:0)
        }
    }

    func reset() {
        detector.reset()
        segmenter = SpeechSegmenter(delay:delay)
        resampler = InputResampler()
        pending = []
    }

    func accept(_ samples:[Float],rate:Double,at time:TimeInterval,ticket:RecognitionTicket,
                emit:(LocalDictationEvent)->Void) async throws {
        guard !ticket.cancelled else { throw CancellationError() }
        pending += try resampler.samples(samples,rate:rate)
        var read = 0
        while read + SpeechSegmenter.frame <= pending.count {
            guard !ticket.cancelled else { throw CancellationError() }
            let window = Array(pending[read..<(read+SpeechSegmenter.frame)])
            read += SpeechSegmenter.frame
            let stamp = time - Double(pending.count-read)/16000
            let probability = try detector.probability(window)
            guard let event = segmenter.receive(window,probability:probability,at:stamp) else { continue }
            switch event {
            case .started(let first): emit(.began(first))
            case .dropped: emit(.ignored)
            case .tooLong: emit(.tooLong)
            case .clip(let clip):
                emit(.decoding)
                guard let result = try await transcribe(clip.samples,ticket:ticket),
                      result.text.rangeOfCharacter(from:.alphanumerics) != nil else {
                    emit(.ignored)
                    continue
                }
                emit(.result(result,clip.start,clip.end))
            }
        }
        if read>0 { pending.removeFirst(read) }
    }
}

final class LocalSpeechInput:@unchecked Sendable {
    typealias Receiver = @MainActor @Sendable (LocalDictationEvent)->Void
    private let receiver:Receiver
    private let lock = NSLock()
    private struct Packet:Sendable {
        let audio:[Float]
        let rate:Double
        let at:TimeInterval
        let ticket:RecognitionTicket
    }
    private let feed:AsyncStream<Packet?>.Continuation
    private var worker:Task<Void,Never>?
    private var active:RecognitionTicket?
    private var queued = 0

    private init(stream:LocalSpeechStream,receiver:@escaping Receiver) {
        self.receiver = receiver
        let (inbox,feed) = AsyncStream<Packet?>.makeStream()
        self.feed = feed
        // One consumer owns the mutable VAD and recognizer. Actor-backed Core
        // ML calls can suspend without blocking the audio tap or a dispatch queue.
        worker = Task.detached(priority:.userInitiated) { [weak self] in
            var processing:RecognitionTicket?
            for await item in inbox {
                guard !Task.isCancelled else { return }
                guard let item else { stream.reset(); processing = nil; continue }
                defer { self?.release(item.audio.count) }
                let ticket = item.ticket
                guard !ticket.cancelled else { continue }
                if processing !== ticket {
                    stream.reset()
                    processing = ticket
                }
                do {
                    try await stream.accept(item.audio,rate:item.rate,at:item.at,ticket:ticket) { event in
                        self?.deliver(event,ticket:ticket)
                    }
                } catch is CancellationError { continue }
                catch { self?.deliver(.failed,ticket:ticket) }
            }
        }
    }

    private func release(_ count:Int) { lock.withLock { queued -= count } }
    deinit { active?.cancel(); feed.finish(); worker?.cancel() }

    static func prepare(_ choice:RecognitionChoice, language:String, delay:Double,
                        files:RecognitionFiles = RecognitionFiles(),receiver:@escaping Receiver) async throws -> LocalSpeechInput {
        let preparation = Task.detached(priority:.userInitiated) {
            try files.verify(choice,cancelled:{Task.isCancelled})
            try Task.checkCancellation()
            let stream = try LocalSpeechStream(choice:choice,files:files,language:language,delay:delay)
            try Task.checkCancellation()
            return LocalSpeechInput(stream:stream,receiver:receiver)
        }
        return try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: { preparation.cancel() }
    }

    func listen() {
        lock.withLock {
            if active == nil { active = RecognitionTicket() }
        }
    }
    func suspend() {
        lock.withLock {
            active?.cancel()
            active = nil
            feed.yield(nil)
        }
    }
    func restart() { suspend(); listen() }

    private func deliver(_ event:LocalDictationEvent,ticket:RecognitionTicket) {
        Task { @MainActor [weak self] in
            guard let self, !ticket.cancelled, self.lock.withLock({self.active === ticket}) else { return }
            self.receiver(event)
        }
    }

    func consume(_ buffer:AVAudioPCMBuffer) {
        let rate = buffer.format.sampleRate
        let n = Int(buffer.frameLength)
        guard n>0 else { return }
        let (ticket,overflow) = lock.withLock { () -> (RecognitionTicket?,Bool) in
            guard let active else { return (nil,false) }
            if queued+n>Int(rate*4) { return (active,true) }
            queued += n
            return (active,false)
        }
        guard let ticket else { return }
        if overflow { deliver(.failed,ticket:ticket); return }
        guard let data = buffer.floatChannelData?[0] else {
            lock.withLock { queued -= n }
            deliver(.failed,ticket:ticket)
            return
        }
        let stride = buffer.stride
        let copy = stride == 1 ? Array(UnsafeBufferPointer(start:data,count:n)) : (0..<n).map { data[$0*stride] }
        let time = ProcessInfo.processInfo.systemUptime
        feed.yield(Packet(audio:copy,rate:rate,at:time,ticket:ticket))
    }
}
