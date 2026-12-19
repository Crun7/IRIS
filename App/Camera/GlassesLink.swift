import Foundation
import MWDATCore

/// Ephemeral. Never encode, log or copy pairing codes to a pasteboard.
@MainActor
struct GlassesLink {
    struct Prompt: Identifiable {
        enum Choice { case confirm, hotspot }
        let id = UUID()
        let device: DeviceIdentifier
        let code: String
        let respond: @MainActor (Choice)->Void
        var choice: Choice?
    }
    enum Outcome { case paired, failed, cancelled }
    private(set) var prompt: Prompt?
    private(set) var outcome: Outcome?
    private(set) var withheld = false
    private(set) var deadline: TimeInterval = 0
    private(set) var attachment: UUID?
    private(set) var device: DeviceIdentifier?
    private var offered = false

    mutating func start(_ token: UUID, device: DeviceIdentifier, now:TimeInterval) {
        self = GlassesLink()
        attachment = token
        self.device = device
        deadline = now + 40
    }

    @discardableResult
    mutating func offer(_ request: Prompt, for token: UUID, now: TimeInterval) -> Bool {
        guard attachment == token, request.device == device, !offered else { return false }
        offered = true
        withheld = true
        prompt = request
        // DAT allows 60s to confirm, then can start a hotspot connection.
        // Bound the entire attempt even if its terminal update is lost.
        deadline = now + 100
        return true
    }

    mutating func choose(_ action:Prompt.Choice, id:UUID) -> (@MainActor ()->Void)? {
        guard let current = prompt, current.id == id, current.choice == nil else { return nil }
        prompt?.choice = action
        return { current.respond(action) }
    }

    @discardableResult
    mutating func finish(_ result: Outcome, device: DeviceIdentifier, for token: UUID, now:TimeInterval) -> Bool {
        guard token == attachment, let current = prompt, device == current.device else { return false }
        prompt = nil
        outcome = result
        deadline = min(deadline, now+40)
        return true
    }

    mutating func frame() {
        // A first frame is authoritative even if a terminal update was lost.
        prompt = nil
        withheld = false
        deadline = 0
    }

    func expired(at now: TimeInterval) -> Bool { deadline > 0 && now >= deadline }
}

/// The old DAT objects must stay alive until they report termination.
/// A cancelled wait must never start another session by itself.
@MainActor
final class GlassesDrain {
    private var finished: (() -> Bool)?
    private var ended: TimeInterval?
    private var generation = UUID()
    private let settle: TimeInterval
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(settle:TimeInterval = 0.45) { self.settle = settle }
    func track(_ terminal:@escaping ()->Bool) {
        finished = terminal
        ended = nil
        generation = UUID()
        let tag = generation
        Task { [weak self] in
            for _ in 0..<100 {
                guard let self, self.generation == tag, !self.ready else { return }
                try? await Task.sleep(for:.milliseconds(60))
            }
        }
    }
    var ready: Bool {
        if let finished {
            guard finished() else { return false }
            self.finished = nil
            ended = now
        }
        return ended.map { now-$0 >= settle } ?? true
    }
    func wait(timeout:TimeInterval = 5) async throws {
        let tag = generation
        let until = now + timeout
        while !ready {
            try Task.checkCancellation()
            guard tag == generation else { throw CancellationError() }
            if now >= until { throw AppIssue(String(iris:"Still closing the last connection. Tap Reconnect in a moment.")) }
            try await Task.sleep(for:.milliseconds(60))
        }
        guard tag == generation, !Task.isCancelled else { throw CancellationError() }
    }
}
