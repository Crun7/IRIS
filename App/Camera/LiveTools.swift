import Foundation
import Combine

/// Lifetime is shorter than the device connection. No disk, microphone or
/// model access. A camera generation invalidates every delayed OCR callback.
@MainActor final class LiveTools: ObservableObject {
    @Published private(set) var watch:SignWatch?
    @Published private(set) var notice:String?
    @Published private(set) var recalledSeconds:[Int] = []
    private var recent = RecentView()
    private let samples = SceneSamples()
    private var epoch = UUID()
    private var cutoff:TimeInterval = 0
    private var lastRead = -Double.infinity
    private var lastSummary = -Double.infinity
    private var expiry:Task<Void,Never>?
    private var clearNotice:Task<Void,Never>?
    private var errors = 0
    private var clock: () -> TimeInterval
    var onMatch:((String)->Void)?
    var onExpiry:(()->Void)?
    var frameCount:Int { recent.count }
    init(clock:@escaping ()->TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    func clear() {
        resetMemory()
        cancel()
    }

    func resetMemory() {
        epoch = UUID()
        cutoff = clock()
        lastSummary = -.infinity
        recent.clear()
        recalledSeconds = []
    }

    func begin(target:String, source:VisionSource) {
        guard source != .voice, (1...48).contains(target.count) else { return }
        cancel()
        let job = SignWatch(target:target,source:source,started:clock())
        watch = job
        expiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(120)) } catch { return }
            guard let self, self.watch?.id == job.id else { return }
            self.expire()
        }
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        clearNotice?.cancel()
        clearNotice = nil
        lastRead = -.infinity
        errors = 0
        watch = nil
        notice = nil
    }

    func expire() {
        guard watch != nil else { return }
        cancel()
        show(String(iris:"Search ended after two minutes."))
        onExpiry?()
    }

    private func show(_ line:String) {
        notice = line
        clearNotice?.cancel()
        clearNotice = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(10)) } catch { return }
            self?.notice = nil
        }
    }

    func offer(_ picture:Picture, remember:Bool) {
        let frame = picture.sample
        let now = clock()
        guard frame.source != .voice, frame.time >= cutoff, (0...2.5).contains(now-frame.time) else { return }
        if let watch, now >= watch.deadline { expire() }
        let scan = watch?.source == frame.source && frame.time-lastRead >= 0.85
        let keep = remember && frame.time-lastSummary >= 0.76
        guard scan || keep else { return }
        let token = epoch
        let job = watch?.id
        let accepted = samples.offer(picture,target:scan ? watch?.target : nil,signature:keep) { [weak self] frame,map,lines in
            guard let self, token == self.epoch, frame.time >= self.cutoff,
                  (0...2.5).contains(self.clock()-frame.time) else { return }
            if keep { self.recent.insert(frame,signature:map) }
            if scan, let job { self.observe(lines,frame:frame.time,source:frame.source,id:job) }
        }
        if accepted {
            if scan { lastRead = frame.time }
            if keep { lastSummary = frame.time }
        }
    }

    func observe(_ lines:[String]?,frame:TimeInterval,source:VisionSource,id:UUID) {
        guard var job = watch, job.id == id, job.source == source else { return }
        let now = clock()
        guard now < job.deadline else { expire(); return }
        if lines == nil {
            errors += 1
            if errors >= 2 {
                cancel()
                show(String(iris:"Text recognition unavailable. Search stopped."))
                return
            }
        } else { errors = 0 }
        if job.see(lines ?? [],frame:frame,now:now) {
            cancel()
            show(String(format:String(iris:"Spotted “%@”"),job.target))
            onMatch?(job.target)
        } else { watch = job }
    }

    func select(_ query:LookBack, source:VisionSource, onset:TimeInterval?, now:TimeInterval) -> [Snapshot] {
        recent.trim(at:now)
        let chosen = recent.select(query,source:source,onset:onset ?? now,now:now)
        recalledSeconds = chosen.map { max(1,Int((now-$0.time).rounded())) }
        return chosen
    }
    func clearLabel() { if !recalledSeconds.isEmpty { recalledSeconds = [] } }
}
