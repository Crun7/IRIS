import Foundation
import Combine

/// Carries at most one explicitly selected task. It never scans a Dot inbox
/// or a clipboard. A native share has no receipt and no remote task ID here.
@MainActor final class DotInbox:ObservableObject {
    @Published private(set) var destination:String?
    @Published private(set) var phase:RelayPhase?
    @Published private(set) var running = false
    @Published private(set) var hasTask = false
    @Published private(set) var issue:String?
    @Published private(set) var imported = ""
    @Published private(set) var readyNotice = false
    @Published var hearWhenReady = false
    private var access:RelayAccess?
    private var owner:String?
    private var order:RelayTicket?
    private var job:Task<Void,Never>?
    private var epoch = UUID()
    private var foreground = true
    private let service:DotRelay
    private let persistent:Bool
    private let delay:Duration
    var onReady:((String,Bool)->Void)?
    var onReset:(()->Void)?

    var isFinal:Bool { phase?.terminal == true }
    var knownRequest:Bool { order?.request != nil }
    var canSend:Bool { !hasTask && !running && foreground && access != nil && owner != nil }
    var reply:String {
        if case .reply(let text) = phase { return text }
        return imported
    }
    var taskSummary:String? { order.map {String($0.text.prefix(92))} }
    var status:String? {
        guard hasTask else { return nil }
        switch phase {
        case .queued: return String(iris:"Queued at bridge")
        case .accepted: return String(iris:"Waiting for Dot")
        case .progress: return String(iris:"Dot is working")
        case .reply: return String(iris:"Dot reply ready")
        case .cancelled: return String(iris:"Task cancelled")
        case .expired: return String(iris:"Request expired")
        case .failed: return String(iris:"Delivery failed")
        case nil: return running ? String(iris:"Sending to bridge…") : String(iris:"Delivery unknown")
        }
    }

    init(service:DotRelay = DotRelay(),persistent:Bool = true,delay:Duration = .seconds(5)) {
        self.service = service
        self.persistent = persistent
        self.delay = delay
    }

    func bind(_ scope:String?) {
        guard scope != owner else { return }
        clear()
        owner = scope
        access = persistent ? scope.flatMap(RelayVault.read) : nil
        destination = access?.label
    }

    func configure(site:String,key:String,channel:String) {
        guard let scope = owner, !hasTask, foreground, !running else { return }
        issue = nil
        running = true
        let tag = epoch
        let client = service
        job = Task { [weak self] in
            defer { if self?.epoch == tag { self?.running = false } }
            do {
                let offered = try RelayAccess(site:site,key:key,channel:channel)
                let verified = try await client.verify(offered)
                guard let self,self.epoch == tag,self.owner == scope,self.foreground else { return }
                if self.persistent { try RelayVault.write(verified,scope:scope) }
                self.access = verified
                self.destination = verified.label
            } catch {
                if self?.epoch == tag { self?.issue = AppIssue.readable(error) }
            }
        }
    }

    /// The origin and the exact body have just been confirmed by the user.
    func send(_ text:String,expected:String) {
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard canSend, expected == destination, (1...16000).contains(value.count) else { return }
        onReset?()
        imported = ""
        readyNotice = false
        order = RelayTicket(value)
        hasTask = true
        run()
    }

    /// No implicit retry of an ambiguous POST. A user retry reuses its UUID.
    func refresh(allowRetry:Bool = false) {
        guard knownRequest || allowRetry else { return }
        run()
    }
    private func run() {
        guard let current = order, let credentials = access, let scope = owner,
              foreground, !running, !isFinal else { return }
        let tag = epoch
        let client = service
        let interval = delay
        running = true
        issue = nil
        job = Task { [weak self] in
            defer { if self?.epoch == tag { self?.running = false } }
            var ticket = current
            do {
                for pass in 0..<13 {
                    if pass > 0 { try await Task.sleep(for:interval) }
                    try Task.checkCancellation()
                    guard self?.epoch == tag,self?.foreground == true else { return }
                    let (updated,result) = try await client.check(ticket,access:credentials)
                    guard let self, self.epoch == tag, !Task.isCancelled, self.foreground,
                          self.owner == scope, self.order?.id == updated.id else { return }
                    ticket = updated
                    self.order = ticket
                    if case .progress = self.phase, result == .accepted { continue }
                    self.phase = result
                    if case .reply(let text) = result {
                        self.readyNotice = true
                        self.onReady?(text,self.hearWhenReady)
                        self.hearWhenReady = false
                    }
                    if result.terminal { return }
                }
            } catch {
                guard let self, self.epoch == tag, !Task.isCancelled else { return }
                self.issue = AppIssue.readable(error)
            }
        }
    }

    func importText(_ text:String) {
        guard !hasTask, foreground, !running else { return }
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...64000).contains(value.count) else {
            issue = String(iris:"Select up to 64,000 characters.")
            return
        }
        onReset?()
        issue = nil
        imported = value
        readyNotice = true
    }
    func acknowledge() { readyNotice = false }
    func pause() {
        epoch = UUID()
        job?.cancel()
        job = nil
        running = false
        hearWhenReady = false
    }
    func setForeground(_ active:Bool) {
        foreground = active
        if !active { pause() }
    }
    func clear() {
        pause()
        onReset?()
        issue = nil
        order = nil
        phase = nil
        hasTask = false
        imported = ""
        readyNotice = false
    }
    func disconnect() {
        guard let owner else { return }
        clear()
        do {
            if persistent { try RelayVault.write(nil,scope:owner) }
            access = nil
            destination = nil
        } catch { issue = AppIssue.readable(error) }
    }
}
