import Foundation

/// Shared between the Metal worker and audio callbacks for one uninterrupted
/// playback. Cancellation unblocks a producer waiting for the HFP route.
final class SpeechTicket: @unchecked Sendable {
    private let gate = NSCondition()
    private var stopped = false
    private var frames = 0
    private let capacity: Int
    init(capacity: Int = 3 * NativeSerena.rate) { self.capacity = capacity }
    var cancelled: Bool { gate.withLock { stopped } }
    func cancel() {
        gate.lock()
        stopped = true
        gate.broadcast()
        gate.unlock()
    }
    func reserve(_ count:Int) throws {
        guard count > 0, count <= capacity else { throw SerenaFailure.empty }
        let deadline = Date().addingTimeInterval(12)
        gate.lock()
        defer { gate.unlock() }
        while !stopped && frames + count > capacity {
            if !gate.wait(until:deadline) { throw SerenaFailure.stalled }
        }
        if stopped { throw CancellationError() }
        frames += count
    }
    func release(_ count:Int) {
        gate.lock()
        frames = max(0,frames-count)
        gate.signal()
        gate.unlock()
    }
}

enum SpeechEvent: Sendable {
    case audio([Float])
    case finished
    case failure(SerenaFailure)
}

protocol SpeechProducer: Sendable {
    func enqueue(_ text:String, ticket:SpeechTicket, deliver:@escaping @MainActor @Sendable (SpeechEvent)->Void)
}

private final class LoadingResult: @unchecked Sendable {
    private let lock = NSLock()
    private var completion:CheckedContinuation<Void,Error>?
    init(_ value:CheckedContinuation<Void,Error>) { completion = value }
    func finish(_ result:Result<Void,Error>) {
        let receiver = lock.withLock {
            defer { completion = nil }
            return completion
        }
        receiver?.resume(with:result)
    }
}

/// All loading, inference and disposal use this single serial queue. An
/// interrupted inference must unwind before the next one can enter Metal.
final class SerenaWorker: SpeechProducer, @unchecked Sendable {
    static let shared = SerenaWorker()
    private let queue = DispatchQueue(label:"iris.serena",qos:.userInitiated)
    private var engine: NativeSerena?
    private init() {}

    func prepare(ticket:SpeechTicket) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                let result = LoadingResult(continuation)
                DispatchQueue.global().asyncAfter(deadline:.now()+45) {
                    result.finish(.failure(SerenaFailure.stalled))
                }
                queue.async { [self] in
                    do {
                        guard !ticket.cancelled else { throw CancellationError() }
                        if engine == nil {
                            guard NativeSerena.supported,
                                  let library = Bundle.main.url(forResource:"default",withExtension:"metallib") else {
                                throw SerenaFailure.unavailable
                            }
                            let root = try SerenaFiles.installed { ticket.cancelled }
                            guard !ticket.cancelled else { throw CancellationError() }
                            let loaded = try NativeSerena(directory:root,library:library,
                                cache:URL.cachesDirectory.appendingPathComponent("SerenaDecoder",isDirectory:true))
                            guard !ticket.cancelled else { throw CancellationError() }
                            engine = loaded
                        }
                        result.finish(.success(()))
                    } catch is CancellationError { result.finish(.failure(CancellationError())) }
                    catch { result.finish(.failure((error as? SerenaFailure) ?? SerenaFailure.unavailable)) }
                }
            }
        } onCancel: { ticket.cancel() }
    }

    func unload() { queue.async { [self] in engine = nil } }

    func enqueue(_ text:String, ticket:SpeechTicket, deliver:@escaping @MainActor @Sendable (SpeechEvent)->Void) {
        queue.async { [self] in
            guard !ticket.cancelled else { return }
            do {
                guard let engine else { throw SerenaFailure.unavailable }
                try autoreleasepool {
                    try engine.produce(text,cancelled:{ ticket.cancelled }) { chunk in
                        try ticket.reserve(chunk.count)
                        DispatchQueue.main.async { deliver(.audio(chunk)) }
                    }
                }
                DispatchQueue.main.async { deliver(.finished) }
            } catch {
                guard !ticket.cancelled else { return }
                let cause = (error as? SerenaFailure) ?? .stopped
                DispatchQueue.main.async { deliver(.failure(cause)) }
            }
        }
    }
}

/// Separate synthesis from actual playback. Neither an empty buffer between
/// chunks nor an obsolete completion can declare a later response finished.
@MainActor final class SerenaPlayback {
    typealias Player = ([Float],@escaping @Sendable ()->Void)->Bool
    private let producer: any SpeechProducer
    private let play: Player
    private let reset: ()->Void
    private let timeout:Duration
    private var ticket = SpeechTicket()
    private var pending = [UUID:String]()
    private var bufferIDs = [UUID]()
    private var starts = [UUID:String]()
    private var completed = Set<UUID>()
    private var watchdog: Task<Void,Never>?
    private(set) var busy = false
    var onStart: ((String)->Void)?
    var onEnd: (()->Void)?
    var onError: ((String)->Void)?
    init(producer:any SpeechProducer = SerenaWorker.shared, timeout:Duration = .seconds(18),
         play:@escaping Player,reset:@escaping ()->Void) {
        self.producer = producer
        self.play = play
        self.reset = reset
        self.timeout = timeout
    }
    deinit { watchdog?.cancel(); ticket.cancel() }

    func speak(_ text:String) {
        guard !text.isEmpty else { return }
        guard pending.count < 48 else { fail(String(iris:"Playback paused for this long reply. Read the rest here.")); return }
        let job = UUID()
        pending[job] = text
        busy = true
        if watchdog == nil { armTimer() }
        let tag = ticket
        producer.enqueue(text,ticket:tag) { [weak self] event in
            guard let self, tag === self.ticket, self.pending[job] != nil else { return }
            self.armTimer()
            switch event {
            case let .audio(samples):
                let id = UUID()
                let count = samples.count
                let first = self.pending[job] ?? ""
                self.pending[job] = ""
                self.bufferIDs.append(id)
                if !first.isEmpty { self.starts[id] = first }
                let ok = self.play(samples) { [weak self] in
                    tag.release(count)
                    Task { @MainActor in self?.played(id,tag:tag) }
                }
                guard ok else { self.fail(String(iris:"Audio unavailable. Check Bluetooth to continue.")); return }
                if self.bufferIDs.first == id { self.started(id) }
            case .finished:
                guard self.pending.removeValue(forKey:job) == "" else {
                    self.fail(SerenaFailure.empty.explanation); return
                }
                self.checkEnd()
            case .failure(let error): self.fail(error.explanation)
            }
        }
    }
    private func started(_ id:UUID) {
        if let line = starts.removeValue(forKey:id) { onStart?(line) }
    }
    private func played(_ id:UUID,tag:SpeechTicket) {
        guard tag === ticket,bufferIDs.contains(id) else { return }
        completed.insert(id)
        while let first = bufferIDs.first, completed.remove(first) != nil {
            bufferIDs.removeFirst()
            if let next = bufferIDs.first { started(next) }
        }
        armTimer()
        checkEnd()
    }
    private func armTimer() {
        watchdog?.cancel()
        let limit = timeout
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for:limit) } catch { return }
            guard let self, self.busy else { return }
            self.fail(SerenaFailure.stalled.explanation)
        }
    }
    private func checkEnd() {
        guard busy, pending.isEmpty, bufferIDs.isEmpty else { return }
        watchdog?.cancel()
        watchdog = nil
        busy = false
        onEnd?()
    }
    private func fail(_ message:String) { stop(); onError?(message) }
    func stop() {
        ticket.cancel()
        ticket = SpeechTicket()
        watchdog?.cancel()
        watchdog = nil
        pending.removeAll()
        bufferIDs.removeAll()
        completed.removeAll()
        starts.removeAll()
        busy = false
        reset()
    }
}
