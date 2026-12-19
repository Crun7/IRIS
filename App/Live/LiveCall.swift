import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import WebRTC

/// A Live call: GPT-Live hears the glasses microphone and sees the glasses
/// camera in real time, and answers in the glasses speakers. Built for a
/// phone that is locked in a pocket after the call starts.
///
/// Order matters (Meta DAT guidance): the Bluetooth call route is settled
/// first, then the camera stream, then the paid session is created.
@MainActor
final class LiveCall: ObservableObject {
    enum Phase: Equatable { case idle, preparing, camera, connecting, active, ending }
    enum Activity: Equatable { case listening, standby, speaking }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var activity = Activity.listening
    @Published private(set) var notice: String?
    @Published private(set) var transcript = LiveTranscript()
    @Published private(set) var meter = LiveMeter()
    @Published private(set) var elapsed = 0
    @Published private(set) var muted = false
    @Published private(set) var paused = false
    @Published private(set) var videoOn = false
    @Published private(set) var cameraStale = false
    @Published private(set) var route = ""
    @Published private(set) var plan: LivePlan?
    @Published private(set) var source: VisionSource = .glasses
    @Published private(set) var framesSent = 0
    @Published private(set) var reconnects = 0
    @Published private(set) var lastOutcome: String?

    /// Replaced in tests with an in-process "server".
    var exchange: ((Data, Bool) async throws -> LiveAnswer)?
    /// Called when the wearer asked for a Dot handoff during the call.
    var onDotTask: ((String) -> Void)?
    /// Off only in tests: no microphone permission, audio session or route
    /// checks, and a peer factory with a silent audio device.
    var usesSystemAudio = true
    var factory: RTCPeerConnectionFactory = LivePeer.factory

    private weak var camera: VisualInput?
    private var peer: LivePeer?
    private var setup: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var generation = UUID()
    private var listeners: [NSObjectProtocol] = []
    private var ownsAudio = false
    private var startedAt: TimeInterval?
    private var lastTick: TimeInterval = 0
    private var lastSaid: TimeInterval = 0
    private var lostSince: TimeInterval?
    private var staleSince: TimeInterval?
    private var sessionStarted = false
    private var handledLines = Set<Int>()
    private var dotLines = Set<Int>()
    private var inputPort: String?
    private var outputPort: String?
    private var thermalSlow = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var isBusy: Bool { phase != .idle }

    // MARK: start

    func start(_ plan: LivePlan, source: VisionSource, video: VisualInput, connector: LiveConnector?) {
        guard phase == .idle else { return }
        guard exchange != nil || connector != nil else { notice = String(iris: "Set up Live first: add a relay or an API key."); return }
        // Never start a paid call from the background; a test host may be inactive.
        guard UIApplication.shared.applicationState != .background else { return }
        let ticket = UUID()
        generation = ticket
        self.plan = plan
        self.source = source
        camera = video
        phase = .preparing
        notice = nil
        lastOutcome = nil
        transcript = LiveTranscript()
        meter = LiveMeter()
        elapsed = 0; muted = false; paused = false; videoOn = false; cameraStale = false
        framesSent = 0; reconnects = 0
        handledLines = []; dotLines = []
        let exchange = self.exchange ?? { body, wantsVideo in try await connector!.exchange(body, video: wantsVideo) }
        setup = Task { [weak self] in
            guard let self else { return }
            do {
                if self.usesSystemAudio { try await self.prepareAudio(glasses: source == .glasses) }
                else { self.route = ""; self.inputPort = "test"; self.outputPort = "test" }
                try Task.checkCancellation()
                if plan.video {
                    self.phase = .camera
                    try await self.startCamera(source, video: video)
                }
                try Task.checkCancellation()
                guard self.generation == ticket else { return }
                try await self.connect(plan, exchange: exchange, ticket: ticket)
            } catch {
                guard self.generation == ticket else { return }
                await self.finish(Self.reason(error))
            }
        }
    }

    private func prepareAudio(glasses: Bool) async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw LiveFailure.permission }
        let rtc = RTCAudioSession.sharedInstance()
        rtc.useManualAudio = true
        rtc.isAudioEnabled = false
        let audio = AVAudioSession.sharedInstance()
        rtc.lockForConfiguration()
        do {
            try rtc.setCategory(.playAndRecord, mode: .voiceChat, options: glasses ? [.allowBluetoothHFP] : [.defaultToSpeaker, .allowBluetoothHFP])
            try rtc.setActive(true)
            ownsAudio = true
            if glasses, let port = (audio.availableInputs ?? []).first(where: { $0.portType == .bluetoothHFP }) {
                try audio.setPreferredInput(port)
            }
        } catch {
            rtc.unlockForConfiguration()
            throw LiveFailure.route
        }
        rtc.unlockForConfiguration()
        // Wait for iOS to settle the Bluetooth call route before the camera starts.
        for _ in 0..<40 {
            try Task.checkCancellation()
            let current = audio.currentRoute
            if let mic = current.inputs.first, let speaker = current.outputs.first,
               !glasses || (mic.portType == .bluetoothHFP && speaker.portType == .bluetoothHFP) {
                inputPort = mic.uid
                outputPort = speaker.uid
                route = speaker.portName
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LiveFailure.route
    }

    private func startCamera(_ source: VisionSource, video: VisualInput) async throws {
        video.disconnectStandby()
        video.liveFrames = { [weak self] frame in
            // Called on the decoder queue. The peer drops frames above its rate.
            self?.forward(frame)
        }
        try await video.requestAccess(source)
        switch source {
        case .glasses:
            try await video.startGlasses()
            try await withTimeout(30) { try await video.awaitGlassesFrame() }
        case .phone:
            try video.start(.phone)
            for _ in 0..<60 where !video.hasView { try await Task.sleep(for: .milliseconds(100)) }
        case .voice: return
        }
        guard video.hasView else { throw LiveFailure.camera }
    }

    /// Frames arrive on the decoder queue and go straight to the peer, so a
    /// busy main thread never delays or queues video.
    nonisolated private func forward(_ frame: PreviewFrame) {
        sink.current?.submit(frame.pixels, time: frame.time)
    }
    nonisolated let sink = PeerSlot()

    private func connect(_ plan: LivePlan, exchange: (Data, Bool) async throws -> LiveAnswer, ticket: UUID) async throws {
        phase = .connecting
        let current = plan
        sessionStarted = false
        let peer = try LivePeer(video: current.video, fps: thermalSlow || ProcessInfo.processInfo.thermalState == .serious ? 3 : 6,
                                factory: factory) { [weak self] signal in
            Task { @MainActor in
                guard let self, self.generation == ticket else { return }
                self.handle(signal)
            }
        }
        self.peer = peer
        sink.current = peer
        observeSystem(ticket)
        let offer = try await peer.offer()
        try Task.checkCancellation()
        guard generation == ticket, validRoute else { throw LiveFailure.route }
        let body = try current.body(sdp: offer)
        let answer = try await exchange(body, current.video)
        try Task.checkCancellation()
        guard generation == ticket else { return }
        try await peer.accept(answer.sdp)
        for _ in 0..<150 where !sessionStarted {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(100))
        }
        guard generation == ticket else { return }
        guard sessionStarted else { throw LiveFailure.timeout }
        activate(video: current.video)
    }

    private func activate(video: Bool) {
        phase = .active
        startedAt = startedAt ?? now
        lastTick = now
        if usesSystemAudio { RTCAudioSession.sharedInstance().isAudioEnabled = true }
        peer?.setMicrophone(!muted && !paused)
        videoOn = video && !paused
        peer?.setVideo(videoOn)
        meter.sharingVideo = videoOn
        meter.standingBy = plan?.mode == .talk
        activity = plan?.mode == .talk ? .standby : .listening
        startTicker()
        showOnLockScreen()
    }

    // MARK: events

    private func handle(_ signal: LivePeer.Signal) {
        switch signal {
        case .event(let data):
            guard let event = LiveEvent.parse(data) else { return }
            handle(event)
        case .channelOpen: break
        case .channelClosed:
            if phase == .active { Task { await self.lost() } }
        case .connected:
            lostSince = nil
        case .disconnected:
            lostSince = lostSince ?? now
        case .failed:
            if phase == .active || phase == .connecting { Task { await self.lost() } }
        }
    }

    private func handle(_ event: LiveEvent) {
        switch event {
        case .started:
            sessionStarted = true
        case .closed(let reason, _):
            let text: String?
            switch reason {
            case "expired": text = String(iris: "Live reached its time limit.")
            case "content": text = String(iris: "Live ended by OpenAI's safety filter.")
            case "connection_lost": text = String(iris: "Live lost its connection.")
            default: text = nil
            }
            if phase != .idle && phase != .ending { Task { await self.finish(text, sendClose: false) } }
        case .paused:
            activity = .standby; meter.standingBy = true
        case .resumed:
            activity = .listening; meter.standingBy = false
        case .usage: break
        case .heard(let delta, let start, let end):
            transcript.add(delta, wearer: true, startMS: start, endMS: end)
            if activity == .standby { activity = .listening; meter.standingBy = false }
            checkWearerLine()
        case .said(let delta, let start, let end):
            if let line = transcript.lines.last, line.wearer { finalizeWearerLine(line) }
            transcript.add(delta, wearer: false, startMS: start, endMS: end)
            lastSaid = now
            activity = .speaking
            meter.standingBy = false
        case .delegation(let id):
            answerDelegation(id)
        case .error(let code, let message):
            if code == "responses_validation_failed" { return }
            notice = message ?? code
        case .acknowledged, .other: break
        }
    }

    /// Local commands act at once, even with the phone locked.
    private func checkWearerLine() {
        guard let line = transcript.lines.last, line.wearer, !handledLines.contains(line.id),
              let command = LiveVoiceCommand.parse(line.text) else { return }
        handledLines.insert(line.id)
        switch command {
        case .end: Task { await self.finish(String(iris: "Call ended by voice. Microphone and camera off.")) }
        case .cameraOff: setCamera(false)
        case .cameraOn: setCamera(true)
        }
    }

    private func finalizeWearerLine(_ line: LiveTranscript.Line) {
        guard !dotLines.contains(line.id), let task = DotLink.task(in: line.text) else { return }
        dotLines.insert(line.id)
        onDotTask?(task.isEmpty ? line.text : task)
    }

    private func answerDelegation(_ id: String) {
        let english = plan?.english == true
        let saved = transcript.lines.last(where: \.wearer).map { line -> Bool in
            finalizeWearerLine(line)
            return dotLines.contains(line.id)
        } ?? false
        let reply = saved ?
            (english ? "Saved as a draft for the wearer's Dot. They will review and send it on their phone." :
                "已存成 Dot 草稿，佩戴者会在手机上确认后发送。") :
            (english ? "The app can't do that during Live. Say so briefly." : "Live 里做不了这件事，简短说明即可。")
        peer?.send(LiveCommand.commentary(reply, delegation: id))
    }

    // MARK: controls

    func toggleMute() {
        guard phase == .active else { return }
        muted.toggle()
        peer?.setMicrophone(!muted && !paused)
    }

    func setCamera(_ on: Bool) {
        guard phase == .active, plan?.video == true else { return }
        if on && camera?.hasView != true { return }
        videoOn = on && !paused
        peer?.setVideo(videoOn)
        meter.sharingVideo = videoOn
        let english = plan?.english == true
        peer?.send(LiveCommand.thinking(on ?
            (english ? "The wearer turned the camera back on. Use only the new view." : "佩戴者重新打开了摄像头，只依据新的画面。") :
            (english ? "The wearer turned the camera off. Do not describe the scene until it is back." : "佩戴者关掉了摄像头。在重新打开前不要描述画面。")))
    }

    /// Lock screen pause: nothing from the mic or camera leaves the phone.
    func setPaused(_ value: Bool) {
        guard phase == .active, paused != value else { return }
        paused = value
        peer?.setMicrophone(!muted && !paused)
        videoOn = !paused && plan?.video == true && camera?.hasView == true
        peer?.setVideo(videoOn)
        meter.sharingVideo = videoOn
        showOnLockScreen()
    }

    func end() { Task { await finish(nil) } }

    // MARK: monitoring

    private func observeSystem(_ ticket: UUID) {
        removeObservers()
        let center = NotificationCenter.default
        listeners.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began
            MainActor.assumeIsolated {
                guard let self, self.generation == ticket, began else { return }
                Task { await self.finish(String(iris: "Live stopped for a phone call or another app's audio.")) }
            }
        })
        listeners.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == ticket, !self.validRoute, self.phase != .idle else { return }
                // Never fall back to the loudspeaker from a pocket.
                Task { await self.finish(String(iris: "Audio route changed. Live stopped so nothing plays from your pocket.")) }
            }
        })
        listeners.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == ticket else { return }
                Task { await self.finish(String(iris: "iOS reset audio. Live stopped.")) }
            }
        })
        listeners.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
        listeners.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermal() }
        })
    }

    private func removeObservers() {
        listeners.forEach { NotificationCenter.default.removeObserver($0) }
        listeners.removeAll()
    }

    private var validRoute: Bool {
        guard let inputPort, let outputPort else { return false }
        if !usesSystemAudio { return true }
        let current = AVAudioSession.sharedInstance().currentRoute
        return current.inputs.first?.uid == inputPort && current.outputs.first?.uid == outputPort
    }

    private func enteredBackground() {
        guard phase != .idle else { return }
        if phase != .active { Task { await finish(String(iris: "Live stopped while connecting in the background.")) }; return }
        // iOS stops the phone camera in the background. Glasses keep streaming.
        if source == .phone && videoOn { setCamera(false) }
    }

    private func thermal() {
        guard phase == .active else { return }
        switch ProcessInfo.processInfo.thermalState {
        case .critical:
            if videoOn { setCamera(false) }
            notice = String(iris: "iPhone is too hot. Camera paused; voice continues.")
        case .serious:
            thermalSlow = true
            notice = String(iris: "iPhone is warm. Sending fewer frames.")
        default: break
        }
    }

    private func startTicker() {
        ticker?.cancel()
        let ticket = generation
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, self.generation == ticket else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        guard phase == .active, let plan, let startedAt else { return }
        let t = now
        meter.advance(t - lastTick)
        lastTick = t
        elapsed = Int(t - startedAt)
        if activity == .speaking && t - lastSaid > 1.4 {
            activity = plan.mode == .talk && meter.standingBy ? .standby : .listening
        }
        if let peer {
            framesSent = peer.framesSubmitted
        }
        // A stale picture must never be described as the present.
        if plan.video && videoOn {
            if camera?.hasView != true {
                staleSince = staleSince ?? t
                if !cameraStale && t - (staleSince ?? t) > 2 {
                    cameraStale = true
                    peer?.send(LiveCommand.thinking(plan.english ?
                        "The camera feed paused. Do not describe the scene from memory; say you can't see right now if asked." :
                        "画面暂时中断。被问到时说现在看不到，不要凭记忆描述。"))
                }
                if source == .glasses && t - (staleSince ?? t) > 90 {
                    await finish(String(iris: "No video from the glasses for 90 seconds. Live stopped.")); return
                }
            } else if cameraStale || staleSince != nil {
                if cameraStale { peer?.send(LiveCommand.thinking(plan.english ? "The camera is back." : "画面恢复了。")) }
                cameraStale = false
                staleSince = nil
            }
        }
        if elapsed >= plan.seconds {
            await finish(String(iris: "Time limit reached. Live stopped."), say: plan.english ? "Time's up. Live ended." : "时间到了，Live 已结束。"); return
        }
        if meter.cents >= Double(plan.budgetCents) {
            await finish(String(iris: "Budget for this call reached. Live stopped."), say: plan.english ? "Budget reached. Live ended." : "本次预算用完，Live 已结束。"); return
        }
        if let lostSince, t - lostSince > 12 { await lost() }
        if Int(t) % 5 == 0 { showOnLockScreen() }
    }

    /// The network dropped. One automatic reconnect inside the same call keeps a
    /// pocket call usable; it never extends the time limit or the budget.
    private func lost() async {
        guard phase == .active, let plan else { return }
        let ticket = generation
        if reconnects >= 2 || elapsed + 20 >= plan.seconds {
            await finish(String(iris: "Live lost its connection.")); return
        }
        reconnects += 1
        phase = .connecting
        lostSince = nil
        let old = peer
        peer = nil
        sink.current = nil
        await old?.close(grace: .zero)
        speak(plan.english ? "Connection lost. Reconnecting." : "网络断了，正在重连。")
        let exchange = self.exchange ?? { body, video in
            guard let connector = LiveConnector.load() else { throw LiveFailure.access }
            return try await connector.exchange(body, video: video)
        }
        setup = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.waitForNetwork()
                try await self.connect(plan, exchange: exchange, ticket: ticket)
                self.speak(plan.english ? "Reconnected." : "已重新连上。")
            } catch {
                guard self.generation == ticket else { return }
                await self.finish(Self.reason(error))
            }
        }
    }

    private func waitForNetwork() async throws {
        for _ in 0..<40 {
            try Task.checkCancellation()
            if let url = URL(string: "https://api.openai.com"),
               (try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3))) != nil { return }
            try await Task.sleep(for: .seconds(1.5))
        }
        throw LiveFailure.network
    }

    // MARK: end

    private func finish(_ reason: String?, say: String? = nil, sendClose: Bool = true) async {
        guard phase != .idle, phase != .ending else { return }
        let english = plan?.english == true
        phase = .ending
        generation = UUID()
        setup?.cancel(); setup = nil
        ticker?.cancel(); ticker = nil
        removeObservers()
        // Stop capture before anything else.
        peer?.setVideo(false)
        peer?.setMicrophone(false)
        camera?.liveFrames = nil
        camera?.stop()
        sink.current = nil
        if let peer { await peer.close(grace: sendClose ? .milliseconds(600) : .zero) }
        peer = nil
        if let say { speak(say); try? await Task.sleep(for: .seconds(2.2)) }
        releaseAudio()
        clearLockScreen()
        videoOn = false
        cameraStale = false
        activity = .listening
        startedAt = nil
        inputPort = nil; outputPort = nil
        lastOutcome = String(format: english ? "%d min · about %@" : "%d 分钟 · 约 %@", max(1, (elapsed + 59) / 60), meter.label)
        notice = reason ?? String(iris: "Call ended. Microphone and camera off.")
        phase = .idle
    }

    private func releaseAudio() {
        guard ownsAudio else { return }
        let rtc = RTCAudioSession.sharedInstance()
        rtc.isAudioEnabled = false
        rtc.lockForConfiguration()
        try? rtc.setActive(false)
        rtc.unlockForConfiguration()
        ownsAudio = false
    }

    private let speaker = AVSpeechSynthesizer()
    /// Local speech for connection news, so it works with no network.
    private func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: plan?.english == true ? "en-US" : "zh-CN")
        speaker.speak(utterance)
    }

    // MARK: lock screen

    private func showOnLockScreen() {
        guard phase == .active else { return }
        let center = MPRemoteCommandCenter.shared()
        center.pauseCommand.isEnabled = true
        center.playCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.pauseCommand.removeTarget(nil)
        center.playCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.setPaused(true) }; return .success
        }
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.setPaused(false) }; return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.setPaused(!self.paused) } }; return .success
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: paused ? String(iris: "Iris Live · paused") : "Iris Live",
            MPMediaItemPropertyArtist: meter.label,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(elapsed),
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0
        ]
        MPNowPlayingInfoCenter.default().playbackState = paused ? .paused : .playing
    }

    private func clearLockScreen() {
        let center = MPRemoteCommandCenter.shared()
        center.pauseCommand.removeTarget(nil)
        center.playCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    static func reason(_ error: Error) -> String {
        if error is CancellationError { return String(iris: "Live cancelled.") }
        if let issue = error as? AppIssue { return issue.message }
        switch error as? LiveFailure {
        case .permission: return String(iris: "Allow microphone access in Settings.")
        case .access: return String(iris: "Check the API key or relay token and access to GPT-Live-1.2.")
        case .quota: return String(iris: "Check API billing or rate limits. No automatic retry.")
        case .network: return String(iris: "Live could not connect. Check the network and try again.")
        case .route: return String(iris: "Glasses audio isn't connected. Pick your glasses in Control Center and try again.")
        case .service(let message): return message.map { String(iris: "Live unavailable: ") + $0 } ?? String(iris: "Live session unavailable. Try again.")
        case .timeout: return String(iris: "Live didn't start in time. Nothing more was sent.")
        case .negotiation: return String(iris: "Couldn't agree on audio and video formats with Live.")
        case .camera: return String(iris: "No fresh video. Live didn't start.")
        case .setup: return String(iris: "Set up Live first: add a relay or an API key.")
        case .budget: return String(iris: "Budget for this call reached. Live stopped.")
        case nil: return String(iris: "Live stopped.")
        }
    }
}

func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw LiveFailure.timeout
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw LiveFailure.timeout }
        return first
    }
}

/// The peer that receives decoded frames, readable from any thread.
final class PeerSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var peer: LivePeer?
    var current: LivePeer? {
        get { lock.withLock { peer } }
        set { lock.withLock { peer = newValue } }
    }
}
