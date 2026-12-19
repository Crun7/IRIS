import AVFAudio
import CoreMedia
import Foundation
import Speech

/// Determine what the device can actually run. Checking never requests
/// permission, opens a microphone, installs an asset or enables a server.
enum AppleSpeechEngine:String,Sendable {
    case transcriber = "SpeechTranscriber"
    case dictation = "DictationTranscriber"
    case legacy = "SFSpeechRecognizer"
}

struct AppleSpeechPlan:Sendable {
    struct Resource:Sendable {
        let engine:AppleSpeechEngine
        let locale:Locale
        let installed:Bool

        @available(iOS 26, macOS 26, *)
        func module() -> (any SpeechModule)? {
            switch engine {
            case .transcriber: SpeechTranscriber(locale:locale,preset:.progressiveTranscription)
            case .dictation: DictationTranscriber(locale:locale,preset:.progressiveShortDictation)
            case .legacy: nil
            }
        }

        @available(iOS 26, macOS 26, *)
        func install() async throws {
            guard !installed,let module = module() else { return }
            let request = try await AssetInventory.assetInstallationRequest(supporting:[module])
            try await request?.downloadAndInstall()
        }
    }
    let resources:[Resource]
    var ready:Resource? { resources.first(where:\.installed) }
    var upgrade:Resource? { resources.first.flatMap { $0.installed ? nil : $0 } }

    static func matches(_ language:String,_ candidate:Locale) -> Bool {
        // Never relabel Mandarin as Cantonese (or the reverse).
        let code = candidate.language.languageCode?.identifier
        if language == "zh-HK" { return code == "yue" || (code == "zh" && candidate.region?.identifier == "HK") }
        if language == "zh-CN" { return code == "zh" && candidate.region?.identifier == "CN" }
        return code == Locale(identifier:language).language.languageCode?.identifier
    }

    static func resolve(_ language:String) async -> Self {
        let locale = Locale(identifier:language)
        var result = [Resource]()
        if #available(iOS 26,macOS 26,*) {
            if SpeechTranscriber.isAvailable,
               let match = await SpeechTranscriber.supportedLocale(equivalentTo:locale), matches(language,match),
               let item = await inspect(.transcriber,locale:match) {
                result.append(item)
                if item.installed { return .init(resources:result) }
            }
            if let match = await DictationTranscriber.supportedLocale(equivalentTo:locale), matches(language,match),
               let item = await inspect(.dictation,locale:match) {
                result.append(item)
                if item.installed { return .init(resources:result) }
            }
        }
        if let legacy = SFSpeechRecognizer(locale:locale), matches(language,legacy.locale),
           legacy.supportsOnDeviceRecognition {
            result.append(Resource(engine:.legacy,locale:locale,installed:true))
        }
        return .init(resources:result)
    }

    @available(iOS 26, macOS 26, *)
    private static func inspect(_ engine:AppleSpeechEngine,locale:Locale) async -> Resource? {
        guard let module = Resource(engine:engine,locale:locale,installed:false).module() else { return nil }
        let status = await AssetInventory.status(forModules:[module])
        switch status {
        case .installed,.supported,.downloading: return .init(engine:engine,locale:locale,installed:status == .installed)
        default: return nil
        }
    }
}

protocol AppleInput:AnyObject,Sendable {
    func consume(_ buffer:AVAudioPCMBuffer)
    func renew()
    func suspend()
    func stop()
}

/// The analyzer can revise a phrase repeatedly. Results for an earlier audio
/// range must not trigger a second request after Iris commits or pauses.
struct RecognitionBoundary {
    private(set) var frames:Int64 = 0
    private(set) var floor:Int64 = 0
    private(set) var listening = false
    private(set) var generation = 0

    mutating func move(listening:Bool) {
        self.listening = listening
        generation += 1
        floor = frames
    }
    mutating func advance(by count:Int64,for marker:Int) -> Int64? {
        guard listening,generation == marker,count>0 else { return nil }
        defer { frames += count }
        return frames
    }
    func accepts(start:Int64,end:Int64) -> Bool {
        listening && start >= floor && end > floor && end >= start && start < frames
    }
}

/// One converter, protected by the audio worker queue, including 8/16 kHz
/// Bluetooth inputs. AnalyzerInput owns the converted output after submission.
@available(iOS 26,macOS 26,*)
private final class AnalyzerPCM {
    let format:AVAudioFormat
    private var conversion:AVAudioConverter?
    init(_ format:AVAudioFormat) { self.format = format }
    private final class Source:@unchecked Sendable {
        var next:AVAudioPCMBuffer?
        init(_ buffer:AVAudioPCMBuffer) { next = buffer }
    }
    func reset() { conversion = nil }
    func convert(_ data:[Float],rate:Double) throws -> AVAudioPCMBuffer {
        guard !data.isEmpty,(8000...192000).contains(rate),
              let input = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
              let source = AVAudioPCMBuffer(pcmFormat:input,frameCapacity:AVAudioFrameCount(data.count)),
              let channel = source.floatChannelData?[0] else { throw Failure.format }
        source.frameLength = source.frameCapacity
        data.withUnsafeBufferPointer { channel.update(from:$0.baseAddress!,count:data.count) }
        if input == format { return source }
        if conversion?.inputFormat != input { conversion = AVAudioConverter(from:input,to:format) }
        let capacity = AVAudioFrameCount(ceil(Double(data.count)*format.sampleRate/rate))+256
        guard let conversion,let output = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:capacity) else {
            throw Failure.format
        }
        let feed = Source(source)
        var error:NSError?
        let status = conversion.convert(to:output,error:&error) { _,state in
            guard let next = feed.next else { state.pointee = .noDataNow; return nil }
            feed.next = nil
            state.pointee = .haveData
            return next
        }
        guard error == nil, status != .error else { throw Failure.format }
        return output
    }
    enum Failure:Error { case format, terminated }
}

@available(iOS 26,macOS 26,*)
final class LiveAppleSpeech:AppleInput,@unchecked Sendable {
    typealias Words = @MainActor @Sendable (String,Bool) -> Void
    typealias Problem = @MainActor @Sendable () -> Void
    private typealias Input = AsyncThrowingStream<AnalyzerInput,Error>
    private let analyzer:SpeechAnalyzer
    private let writer:Input.Continuation
    private let words:Words
    private let failed:Problem
    private let pcm:AnalyzerPCM
    private let scale:CMTimeScale
    private let queue = DispatchQueue(label:"iris.apple.input",qos:.userInitiated)
    private var converting:Int?
    private let lock = NSLock()
    private var boundary = RecognitionBoundary()
    private var queued = 0
    private var stopped = false
    private var results:Task<Void,Never>?

    private init(analyzer:SpeechAnalyzer,format:AVAudioFormat,writer:Input.Continuation,
                 words:@escaping Words,failed:@escaping Problem) {
        self.analyzer = analyzer
        self.writer = writer
        self.words = words
        self.failed = failed
        pcm = AnalyzerPCM(format)
        scale = CMTimeScale(format.sampleRate.rounded())
    }

    static func prepare(_ profile:AppleSpeechPlan.Resource,
                        words:@escaping Words,failed:@escaping Problem) async throws -> LiveAppleSpeech {
        guard profile.installed,let module = profile.module(),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]),
              format.sampleRate > 0 else { throw AnalyzerPCM.Failure.format }
        let analyzer = SpeechAnalyzer(modules:[module])
        let (input,writer) = Input.makeStream(bufferingPolicy:.bufferingOldest(96))
        let instance = LiveAppleSpeech(analyzer:analyzer,format:format,writer:writer,words:words,failed:failed)
        do {
            try await analyzer.prepareToAnalyze(in:format)
            try Task.checkCancellation()
            instance.results = Task.detached(priority:.userInitiated) { [weak instance] in
                do {
                    if let transcriber = module as? SpeechTranscriber {
                        for try await item in transcriber.results {
                            await instance?.publish(String(item.text.characters),range:item.range,final:item.isFinal)
                        }
                    } else if let transcriber = module as? DictationTranscriber {
                        for try await item in transcriber.results {
                            await instance?.publish(String(item.text.characters),range:item.range,final:item.isFinal)
                        }
                    }
                    if !Task.isCancelled { await instance?.reportProblem() }
                } catch { if !Task.isCancelled { await instance?.reportProblem() } }
            }
            try await analyzer.start(inputSequence:input)
            try Task.checkCancellation()
            return instance
        } catch {
            instance.stop()
            throw error
        }
    }

    @MainActor private func publish(_ text:String,range:CMTimeRange,final:Bool) {
        guard range.start.isNumeric,range.end.isNumeric else { return }
        let start = range.start.convertScale(scale,method:.roundHalfAwayFromZero).value
        let end = range.end.convertScale(scale,method:.roundHalfAwayFromZero).value
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,lock.withLock({ !stopped && boundary.accepts(start:start,end:end) }) else { return }
        words(value,final)
    }
    @MainActor private func reportProblem() {
        if !lock.withLock({ stopped }) { failed() }
    }

    func consume(_ buffer:AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        guard count>0, (8000...192000).contains(rate) else { return }
        let marker:Int? = lock.withLock {
            guard !stopped,boundary.listening else { return nil }
            guard queued+count<=Int(rate*4) else { return -1 }
            queued += count
            return boundary.generation
        }
        guard let marker else { return }
        guard marker >= 0,let channel = buffer.floatChannelData?[0] else {
            Task { @MainActor [weak self] in self?.reportProblem() }
            return
        }
        let stride = buffer.stride
        let copy = stride == 1 ? Array(UnsafeBufferPointer(start:channel,count:count)) : (0..<count).map { channel[$0*stride] }
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.withLock { self.queued -= count } }
            guard self.lock.withLock({ self.boundary.generation == marker && !self.stopped }) else { return }
            do {
                if self.converting != marker { self.converting = marker; self.pcm.reset() }
                let output = try self.pcm.convert(copy,rate:rate)
                guard let start = self.lock.withLock({ self.boundary.advance(by:Int64(output.frameLength),for:marker) }) else { return }
                let input = AnalyzerInput(buffer:output,bufferStartTime:CMTime(value:start,timescale:self.scale))
                guard case .enqueued = self.writer.yield(input) else { throw AnalyzerPCM.Failure.terminated }
            } catch { Task { @MainActor [weak self] in self?.reportProblem() } }
        }
    }

    private func move(listening:Bool) {
        let offset:Int64 = lock.withLock {
            guard !stopped else { return 0 }
            boundary.move(listening:listening)
            return boundary.floor
        }
        if offset > 0 {
            let limit = CMTime(value:offset,timescale:scale)
            Task { [analyzer] in await analyzer.cancelAnalysis(before:limit) }
        }
    }

    func renew() { move(listening:true) }
    func suspend() { move(listening:false) }
    func stop() {
        guard lock.withLock({
            if stopped { return false }
            stopped = true
            boundary.move(listening:false)
            return true
        }) else { return }
        writer.finish()
        results?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
    deinit { stop() }
}
