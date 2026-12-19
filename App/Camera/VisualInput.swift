import AVFoundation
import MWDATCore
import MWDATCamera
import SwiftUI

@MainActor
final class VisualInput: ObservableObject {
    @Published private(set) var enrollment = GlassesRegistration()
    var registered: Bool { enrollment.granted }
    var registering: Bool { enrollment.pending }
    private var registrationCheck: Task<Void,Never>?
    @Published private(set) var available = false
    @Published private(set) var link = GlassesLink()
    @Published private(set) var retryGlasses = false
    @Published private(set) var standby = false
    @Published private(set) var lastConnection: (reused:Bool, seconds:Double)?
    @Published private(set) var frameSize: CGSize = .zero
    private var standbyTimer: Task<Void,Never>?
    private let standbyDuration: TimeInterval
    private var expiresAt: TimeInterval = 0
    private var connectionStart: TimeInterval?
    private var usingStandby = false
    private(set) var deviceStarts = 0
    init(standbyDuration:TimeInterval = 60) {
        self.standbyDuration = standbyDuration
    }
    var onPairingChanged: ((Bool)->Void)?
    private let drain = GlassesDrain()
    private var pairingMonitor: Task<Void,Never>?
    private var stoppingStream: Task<Void,Never>?
    static var usesWiFi: Bool {
        Bundle.main.object(forInfoDictionaryKey:"UISupportedExternalAccessoryProtocols") == nil
    }
    static var usesAware: Bool {
        if #available(iOS 26.5, *) {
            return usesWiFi && Bundle.main.object(forInfoDictionaryKey:"WiFiAwareServices") != nil
        }
        return false
    }
    @Published private(set) var preview: PreviewFeed?
    private(set) var image: UIImage?
    func currentStill() -> UIImage? {
        guard hasView else { return nil }
        if let preview, preview.surface != nil { return preview.still() }
        return image
    }
    @Published private(set) var status = String(iris:"Camera off")
    @Published private(set) var running: VisionSource = .voice
    @Published private(set) var deviceHint: String?
    @Published var setupError: String?
    var onFailure: ((String) -> Void)?
    var onWearerPause: (() -> Void)?
    private var wear: (any WearablesInterface)?
    private var selector: AutoDeviceSelector?
    private var monitoring: Task<Void,Never>?
    private var prepared = false
    private let infoTokens = ListenerTokenBag()
    private let deviceTokens = ListenerTokenBag()
    private var observedDevice: MWDATCore.Device?
    private let sessionTokens = ListenerTokenBag()
    private let videoTokens = ListenerTokenBag()
    private var session: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private let phone = PhoneCamera()
    private var window = VisualWindow()
    var onSceneSample: ((Picture)->Void)?
    /// Set by a Live call before the camera starts. Frames bypass JPEG sampling.
    var liveFrames: (@Sendable (PreviewFrame) -> Void)?
    var onFramesLost: (() -> Void)?
    private var earliestFrame:TimeInterval = 0

    /// Keep the DAT parent, stream and decoder alive. Reject in-flight JPEGs
    /// captured on the old topic, including callbacks already on the main queue.
    func clearTopicFrames() {
        earliestFrame = now
        window.clear()
        preview?.clear()
        image = nil
        lastFrame = nil
        started = Date()
    }
    private var watchdog: Task<Void,Never>?
    private var resuming: Task<Void,Never>?
    private var retiring: MWDATCamera.Camera?
    private var started = Date()
    private var stamp = UUID()
    private var booting = false
    private var attachment = UUID()
    private(set) var released = false
    private(set) var lastFrame: TimeInterval?
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var hasView: Bool { lastFrame.map { now - $0 <= 2.5 } ?? false }

    func prepare(_ supplied: (any WearablesInterface)? = nil) {
        guard !prepared else { refreshRegistration(); return }
        if let supplied { wear = supplied }
        else {
            do { try Wearables.configure() }
            catch { setupError = String(iris:"Couldn’t start the glasses service. Check your version or use Voice."); return }
            wear = Wearables.shared
        }
        guard let wear else { return }
        prepared = true
        let selector = AutoDeviceSelector(wearables: wear)
        self.selector = selector
        wear.addDevicesListener { [weak self] _ in
            Task { @MainActor in self?.refreshDevice() }
        }.store(in: infoTokens)
        wear.addRegistrationStateListener { [weak self] _ in
            Task { @MainActor in self?.refreshRegistration() }
        }.store(in: infoTokens)
        refreshRegistration()
        let updates = wear.wiFiAwarePairingUpdates
        pairingMonitor = Task { [weak self] in
            for await update in updates {
                guard let self, !Task.isCancelled else { return }
                self.pairingEvent(update)
            }
        }
        monitoring = Task { [weak self] in
            for await _ in selector.activeDeviceStream() {
                guard let self else { return }
                self.refreshDevice()
            }
        }
    }
    deinit { monitoring?.cancel(); registrationCheck?.cancel(); pairingMonitor?.cancel(); stoppingStream?.cancel(); standbyTimer?.cancel() }

    private func pairingEvent(_ update: WiFiAwarePairingState) {
        guard running == .glasses, !released, let session, camera != nil,
              link.attachment == attachment, link.device == session.deviceId else { return }
        switch update {
        case .awaitingConfirmation(let handle):
            guard handle.deviceIdentifier == session.deviceId, lastFrame == nil else { return }
            let request = GlassesLink.Prompt(device:handle.deviceIdentifier,code:handle.pairingCode) { choice in
                switch choice {
                case .confirm: handle.confirm()
                case .hotspot: handle.cancel()
                }
            }
            if link.offer(request,for:attachment,now:now) {
                onPairingChanged?(true)
                status = String(iris:"Waiting for Wi-Fi Aware pairing")
            }
        case .finished(let result):
            let resolution:(GlassesLink.Outcome,DeviceIdentifier)
            switch result {
            case .succeeded(let device): resolution = (.paired,device)
            case .failed(let device): resolution = (.failed,device)
            case .cancelled(let device): resolution = (.cancelled,device)
            @unknown default: return
            }
            if link.finish(resolution.0,device:resolution.1,for:attachment,now:now) {
                status = resolution.0 == .paired ? String(iris:"Paired. Waiting for video") : String(iris:"Trying the glasses hotspot")
            }
        @unknown default: break
        }
    }

    func answerPairing(_ choice:GlassesLink.Prompt.Choice,id:UUID) {
        guard let act = link.choose(choice,id:id) else { return }
        act()
    }
    func abortPairing(id:UUID) {
        guard link.prompt?.id == id else { return }
        fail(String(iris:"Glasses camera stopped."))
    }

    func awaitGlassesFrame() async throws {
        let tag = stamp
        while !hasView || link.withheld {
            guard stamp == tag, running == .glasses else { throw CancellationError() }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard tag == stamp, !Task.isCancelled else { throw CancellationError() }
    }

    #if DEBUG && targetEnvironment(simulator)
    func fixtureFrame(_ source:VisionSource) {
        stop()
        guard let file = Bundle.main.url(forResource:"Field2907",withExtension:"jpg"),
              let fixture = CIImage(contentsOf:file) else { return }
        // Simulate the portrait camera aperture, preserving subject proportions.
        let crop = CGSize(width:720,height:1280)
        let scene = fixture.transformed(by:CGAffineTransform(scaleX:1280/fixture.extent.height,y:1280/fixture.extent.height))
            .transformed(by:CGAffineTransform(translationX:-(fixture.extent.width*1280/fixture.extent.height-720)/2,y:0))
            .cropped(to:CGRect(origin:.zero,size:crop))
        running = source
        frameSize = scene.extent.size
        let stream = PreviewFeed()
        preview = stream
        let context = CIContext()
        let tag = attachment
        var buffer:CVPixelBuffer?
        let params = [kCVPixelBufferIOSurfacePropertiesKey:[:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil,Int(scene.extent.width),Int(scene.extent.height),kCVPixelFormatType_32BGRA,params,&buffer) == kCVReturnSuccess, let buffer else { return }
        context.render(scene,to:buffer)
        status = String(iris:"Local sample")
        Task { [weak self] in
            for _ in 0..<260 {
                guard let self, tag == self.attachment else { return }
                self.lastFrame = self.now
                stream.offer(.init(pixels:buffer,time:self.now))
                try? await Task.sleep(for:.milliseconds(170))
            }
        }
    }
    func fixturePairing(_ code:String) {
        let id = UUID()
        link.start(id,device:"fixture",now:now)
        if link.offer(.init(device:"fixture",code:code,respond:{ _ in }),for:id,now:now) { onPairingChanged?(true) }
    }
    #endif

    // AutoDeviceSelector can exclude glasses that need firmware. Only show
    // fallback advice when there's exactly one device, never guess among pairs.
    private func refreshDevice() {
        guard let wear else { return }
        let active = registered ? selector?.activeDevice : nil
        if standby && (active == nil || active != session?.deviceId) { stop() }
        if available != (active != nil) { available = active != nil }
        let devices = registered ? wear.devices : []
        let id = active ?? (devices.count == 1 ? devices.first : nil)
        let device = id.flatMap { wear.deviceForIdentifier($0) }
        guard observedDevice !== device else {
            if let device { refreshHint(device) }
            return
        }
        deviceTokens.clear()
        observedDevice = device
        deviceHint = nil
        guard let device else { return }
        device.addDeviceStateListener { [weak self, weak device] _ in
            Task { @MainActor in
                guard let self, let device, self.observedDevice === device else { return }
                self.refreshHint(device)
            }
        }.store(in:deviceTokens)
        refreshHint(device)
    }
    private func refreshHint(_ device: MWDATCore.Device) {
        let hint = Self.advice(device.compatibility(), device.linkState, device.hingeState, device.donState)
        if deviceHint != hint { deviceHint = hint }
        if standby && hint != nil { stop() }
    }
    private static func updateAdvice(_ compatibility: Compatibility) -> String? {
        if compatibility == .deviceUpdateRequired { return String(iris:"Glasses firmware is out of date. Tap Check for firmware updates.") }
        if compatibility == .sdkUpdateRequired { return issue(.insufficientSDKVersion) }
        return nil
    }
    static func advice(_ compatibility: Compatibility, _ link: LinkState, _ hinge: HingeState, _ don: DonState) -> String? {
        if let hint = updateAdvice(compatibility) { return hint }
        if hinge == .closed { return String(iris:"Open both arms and put on your glasses.") }
        if link == .disconnected { return String(iris:"Check the glasses connection and Bluetooth in Meta AI.") }
        if link == .connecting { return String(iris:"Connecting to glasses…") }
        if don == .doffed { return String(iris:"Put your glasses on and try again.") }
        return nil
    }
    private func refreshRegistration() {
        guard let wear else { return }
        setRegistration(wear.registrationState)
    }
    private func setRegistration(_ state: RegistrationState) {
        guard enrollment.state != state else { refreshDevice(); return }
        enrollment.observe(state)
        refreshDevice()
        if registered { registrationCheck?.cancel(); setupError = nil }
        if !registered && running == .glasses { fail(String(iris:"Glasses authorization ended. Reconnect to continue.")) }
    }
    /// Meta AI can dismiss its own error without returning a URL. Give a late
    /// callback time to arrive before showing recovery steps, never auto-retry.
    func recheckRegistration(after delay: Duration = .seconds(2)) {
        refreshRegistration()
        guard let wear, registering else { return }
        registrationCheck?.cancel()
        let token = enrollment.attempt
        registrationCheck = Task { [weak self] in
            do { try await Task.sleep(for:delay) } catch { return }
            guard let self, !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            self.enrollment.returned(wear.registrationState,for:token)
            self.refreshDevice()
        }
    }
    func register() async {
        if !prepared { prepare() }
        guard let wear else { return }
        if enrollment.checkOnly {
            enrollment.returned(wear.registrationState,for:nil)
            refreshDevice()
            return
        }
        setRegistration(wear.registrationState)
        guard let token = enrollment.begin() else { return }
        setupError = nil
        recheckRegistration(after:.seconds(8))
        do { try await wear.startRegistration() }
        catch {
            guard token == enrollment.attempt else { return }
            setRegistration(wear.registrationState)
            enrollment.failed(error,for:token)
        }
    }
    func callback(_ url: URL) async {
        guard url.scheme == "iris-dat",
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        prepare()
        guard let wear else { return }
        // A stale or unrelated URL can arrive during a later request. DAT does
        // not expose a matching request ID here. A failed URL must never cancel
        // the current attempt or replace the status of an active camera.
        _ = try? await wear.handleUrl(url)
        refreshRegistration()
    }
    func update(_ firmware: Bool) async {
        guard let wear else { return }
        do {
            if firmware { try await wear.openFirmwareUpdate() }
            else { try await wear.openDATGlassesAppUpdate() }
        } catch { setupError = String(iris:"Update device apps and firmware in Meta AI.") }
    }

    func requestAccess(_ source: VisionSource) async throws {
        if source != .glasses { disconnectStandby() }
        switch source {
        case .voice: return
        case .phone:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                throw AppIssue(String(iris:"Allow camera access in Settings or choose Voice."))
            }
        case .glasses:
            connectionStart = now
            prepare()
            guard let wear, registered else { throw AppIssue(String(iris:"Finish setup under Glasses first.")) }
            retryGlasses = false
            if standby && !canReuse { stop() }
            if !drain.ready {
                status = String(iris:"Closing the last connection…")
                do { try await drain.wait() }
                catch {
                    if !Task.isCancelled { retryGlasses = true }
                    throw error
                }
            }
            guard registered else { throw AppIssue(String(iris:"Glasses authorization ended. Reconnect to continue.")) }
            for _ in 0..<60 {
                if let device = observedDevice, let hint = Self.updateAdvice(device.compatibility()) {
                    throw AppIssue(hint)
                }
                if selector?.activeDevice != nil { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            guard selector?.activeDevice != nil else { throw AppIssue(deviceHint ?? String(iris:"No glasses found. Put them on and check Bluetooth.")) }
            do {
                if try await wear.checkPermissionStatus(.camera) == .granted { return }
                if try await wear.requestPermission(.camera) == .granted { return }
            } catch {
                throw AppIssue(String(iris:"Can’t request camera access. Make sure you’re wearing connected glasses."))
            }
            throw AppIssue(String(iris:"Allow glasses camera access in Meta AI."))
        }
    }

    /// Only the parent DAT session is held. There are no camera listeners,
    /// decoded buffers, samples, or microphone inputs while the app is idle.
    private var canReuse: Bool {
        guard standby, now < expiresAt, registered, let session,
              session.state == .started, selector?.activeDevice == session.deviceId else { return false }
        return deviceHint == nil
    }
    func disconnectStandby() {
        if standby { stop() }
    }
    func restGlasses() {
        if standby { if !canReuse { stop() }; return }
        guard standbyDuration > 0, running == .glasses, !released, !link.withheld,
              lastFrame != nil, hasView, let camera, let session, session.state == .started,
              registered, selector?.activeDevice == session.deviceId, deviceHint == nil else {
            stop()
            return
        }
        standby = true
        expiresAt = now + standbyDuration
        let until = expiresAt
        let duration = standbyDuration
        retiring = camera
        detach()
        running = .voice
        status = String(iris:"Glasses ready · Camera off")
        standbyTimer = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(duration)) } catch { return }
            guard let self, self.standby, self.expiresAt == until else { return }
            self.stop()
        }
    }
    /// A stopped child must release its camera slot before we add another.
    /// A dropped or expired parent takes the ordinary connection path.
    func startGlasses() async throws {
        if standby {
            let until = now + 2
            while canReuse, let old = retiring, old.state != .stopped || old.stream.state != .stopped {
                if now >= until { break }
                try await Task.sleep(for:.milliseconds(40))
            }
            try Task.checkCancellation()
            if canReuse, let old = retiring, old.state == .stopped && old.stream.state == .stopped {
                standbyTimer?.cancel()
                standbyTimer = nil
                standby = false
                retiring = nil
                running = .glasses
                usingStandby = true
                status = String(iris:"Resuming camera")
                attach()
                if self.camera != nil { watch(); return }
                // The parent no longer accepts a camera. Release it and try
                // once through the normal path without retrying a network error.
                stop()
            } else { disconnectStandby() }
        }
        if !drain.ready { try await drain.wait() }
        try Task.checkCancellation()
        try start(.glasses)
    }
    func start(_ source: VisionSource) throws {
        if source == .glasses, session != nil || !drain.ready {
            throw AppIssue(String(iris:"The last connection is still closing. Try again shortly."))
        }
        stop()
        guard source != .voice else { return }
        running = source
        let generation = stamp
        status = String(iris:"Starting camera")
        switch source {
        case .voice: return
        case .phone:
            phone.start(sample: sampler()) { [weak self] in
                Task { @MainActor in
                    guard self?.stamp == generation else { return }
                    self?.fail(String(iris:"Camera unavailable. Check permissions and other camera apps."))
                }
            }
        case .glasses:
            guard let wear, let selector, registered else { stop(); throw AppIssue(String(iris:"Connect your glasses first.")) }
            do {
                let link = try wear.createSession(deviceSelector: selector)
                session = link
                deviceStarts += 1
                link.statePublisher.listen { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.stamp == generation else { return }
                        if self.standby {
                            if value == .stopped || value == .paused { self.stop() }
                            return
                        }
                        switch value {
                        case .started: self.attach()
                        case .paused: self.pauseFromGlasses()
                        case .stopped: self.sessionStopped(generation)
                        default: break
                        }
                    }
                }.store(in: sessionTokens)
                link.errorPublisher.listen { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.stamp == generation else { return }
                        if self.standby { self.stop(); return }
                        if case .unexpectedError = error {
                            self.sessionStopped(generation, error:error)
                        } else {
                            self.fail(Self.issue(error))
                        }
                    }
                }.store(in: sessionTokens)
                try link.start()
            } catch {
                let message = Self.issue(error)
                stop()
                throw AppIssue(message)
            }
        }
        watch()
    }
    private func sessionStopped(_ generation: UUID, error: DeviceSessionError? = nil) {
        let generic = error.map(Self.issue) ?? String(iris:"Glasses session ended. Put them back on to continue.")
        // DAT can deliver .stopped and a generic .unexpectedError before the
        // one-shot update requirement. Give the specific reason priority.
        // An established stream, a user stop or a pause still ends immediately.
        guard !released, lastFrame == nil else { fail(generic); return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for:.milliseconds(180))
            guard let self, self.stamp == generation, self.session?.state != .started else { return }
            if self.camera != nil { self.connectionFailed() }
            else { self.fail(generic) }
        }
    }
    static func issue(_ error: DeviceSessionError) -> String {
        switch error {
        case .deviceNotWorn: return String(iris:"The glasses don’t detect a wearer. Put them on and reconnect.")
        case .noEligibleDevice: return String(iris:"Put your glasses on and wait for a connection.")
        case .notRegistered: return String(iris:"Check device access under Glasses.")
        case .datAppOnTheGlassesUpdateRequired:
            return String(iris:"Update DAT. Open Glasses and tap Update glasses apps.")
        case .insufficientSDKVersion:
            return String(iris:"This Meta SDK is outdated. Update Iris or use Voice or Phone.")
        case .batteryCritical: return String(iris:"Charge your glasses to continue.")
        case .thermalCritical, .thermalEmergency, .peakPowerShutdown: return String(iris:"The glasses are too hot or using too much power. Try later.")
        case .sessionAlreadyExists: return String(iris:"Last session is closing. Try again in a few seconds.")
        default: return String(iris:"Connection lost. Check Bluetooth, fit and device access.")
        }
    }

    private func attach() {
        guard running == .glasses, !standby, let session, camera == nil, !booting, !released, session.state == .started else { return }
        booting = true
        defer { booting = false }
        do {
            let wifi = Self.usesWiFi
            // Live decodes in software for the lock screen, so it asks for a
            // smaller, slower stream. HEVC keeps arriving in the background.
            let config = liveFrames == nil ?
                StreamConfiguration(videoCodec: .hvc1, resolution: wifi ? .high : .low, frameRate: 24) :
                StreamConfiguration(videoCodec: .hvc1, resolution: wifi ? .medium : .low, frameRate: 15)
            guard let camera = try session.addCamera(config: config) else {
                if !usingStandby { fail(String(iris:"Couldn’t start the glasses camera. Try again later.")) }
                return
            }
            self.camera = camera
            link.start(attachment,device:session.deviceId,now:now)
            let id = attachment
            let sink = sampler()
            camera.stream.videoFramePublisher.listen { frame in
                sink.accept(frame.sampleBuffer)
            }.store(in: videoTokens)
            camera.stream.statePublisher.listen { [weak self] state in
                Task { @MainActor in
                    guard let self, self.attachment == id else { return }
                    switch state {
                    case .paused: self.pauseFromGlasses()
                    case .waitingForDevice: self.status = self.deviceHint ?? String(iris:"Waiting for glasses")
                    case .streaming: if self.image == nil { self.status = String(iris:"Connected. Decoding video") }
                    case .starting: self.status = String(iris:"Starting preview")
                    case .stopped: self.streamStopped(id)
                    default: break
                    }
                }
            }.store(in: videoTokens)
            camera.stream.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    guard let self, self.attachment == id else { return }
                    switch error {
                    case .localNetworkPermissionDenied: self.fail(String(iris:"Enable Iris in Settings → Privacy & Security → Local Network."))
                    case .thermalHot, .peakPowerLimit: self.fail(String(iris:"Camera paused while the glasses cool down."))
                    case .batteryLow: self.fail(String(iris:"Glasses battery low. Charge and try again."))
                    case .permissionDenied: self.fail(String(iris:"Glasses camera access denied."))
                    case .hingesClosed: self.pauseFromGlasses()
                    case .deviceNotFound: self.fail(String(iris:"No glasses found. Check Bluetooth and put them on."))
                    case .deviceNotConnected: self.connectionFailed()
                    case .timeout: self.connectionFailed()
                    case .internalError: self.fail(String(iris:"Glasses camera error. Reconnect to continue."))
                    case .videoStreamingError: self.connectionFailed()
                    case .audioStreamingError: self.fail(String(iris:"Glasses audio interrupted. Try again."))
                    default: self.fail(String(iris:"No video from the glasses. Check the connection or use Voice."))
                    }
                }
            }.store(in: videoTokens)
            status = Self.usesAware ? String(iris:"Connecting. Watch for a pairing request") : String(iris:"Waiting for the first frame")
            camera.stream.start()
        } catch { if !usingStandby { fail(Self.issue(error)) } }
    }

    private func streamStopped(_ id:UUID) {
        if lastFrame != nil { connectionFailed(); return }
        // The terminal error and .stopped can arrive on separate publishers.
        guard stoppingStream == nil else { return }
        stoppingStream = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            guard let self, self.attachment == id else { return }
            self.stoppingStream = nil
            if self.camera?.stream.state == .stopped { self.connectionFailed() }
        }
    }
    private func connectionFailed() {
        retryGlasses = true
        if lastFrame != nil {
            fail(String(iris:"Video interrupted. Bring your iPhone closer and tap Reconnect."))
        } else if Self.usesWiFi {
            fail(String(iris:"No video. If iPhone couldn’t join the network, bring it closer to your glasses and tap Reconnect."))
        } else {
            fail(String(iris:"No video. Check Bluetooth and reconnect."))
        }
    }
    private func sampler() -> FrameSampler {
        let id = attachment
        let forward = liveFrames.map { target -> @Sendable (PreviewFrame) -> Void in
            let seen = FrameClock()
            return { [weak self] frame in
                target(frame)
                // Freshness only; at most five main-thread hops a second.
                guard seen.due(frame.time, every: 0.2) else { return }
                Task { @MainActor in
                    guard let self, self.attachment == id, self.liveFrames != nil,
                          frame.time >= self.earliestFrame, self.now - frame.time < 1 else { return }
                    if self.running == .glasses && self.lastFrame == nil {
                        if let start = self.connectionStart {
                            self.lastConnection = (self.usingStandby,max(0,self.now-start))
                            self.connectionStart = nil
                        }
                        self.usingStandby = false
                        let withheld = self.link.withheld
                        self.link.frame()
                        if withheld { self.onPairingChanged?(false) }
                    }
                    self.lastFrame = frame.time
                    let size = CGSize(width:CVPixelBufferGetWidth(frame.pixels),height:CVPixelBufferGetHeight(frame.pixels))
                    if self.frameSize != size { self.frameSize = size }
                    if self.status != String(iris:"Camera connected") { self.status = String(iris:"Camera connected") }
                }
            }
        }
        let sink = FrameSampler(source: running, live: forward) { [weak self] picture in
            Task { @MainActor in
                guard let self, self.attachment == id, self.running == picture.sample.source,
                      !self.released, picture.sample.time >= self.earliestFrame, self.now - picture.sample.time < 2.5 else { return }
                if self.running == .glasses && self.lastFrame == nil {
                    if let start = self.connectionStart {
                        self.lastConnection = (self.usingStandby,max(0,self.now-start))
                        self.connectionStart = nil
                    }
                    self.usingStandby = false
                    let withheld = self.link.withheld
                    self.link.frame()
                    if withheld { self.onPairingChanged?(false) }
                }
                self.image = picture.preview
                if self.frameSize != picture.size { self.frameSize = picture.size }
                self.lastFrame = picture.sample.time
                self.window.insert(picture.sample)
                self.onSceneSample?(picture)
                if self.status != String(iris:"Camera connected") { self.status = String(iris:"Camera connected") }
            }
        }
        preview = sink.preview
        return sink
    }

    func pictures(onset: TimeInterval?, now: TimeInterval) -> [Snapshot] {
        window.select(for: running, onset: onset, now: now)
    }

    private func watch() {
        watchdog?.cancel()
        started = Date()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.running != .voice, !self.released else { return }
                let age = self.lastFrame.map { self.now - $0 }
                if let age, age > 2.5 {
                    self.preview?.clear()
                    self.status = String(iris:"Waiting for a new frame")
                    self.image = nil
                    self.window.clear()
                    self.onFramesLost?()
                }
                if self.running == .glasses && age == nil && self.link.attachment != nil {
                    if self.link.expired(at:self.now) { self.connectionFailed(); return }
                    continue
                }
                if (age ?? 0) > 12 || (age == nil && Date().timeIntervalSince(self.started) > 24) {
                    if self.running == .glasses { self.connectionFailed(); return }
                    self.fail(String(iris:"Preview timed out. Old frames were discarded. Reconnect or choose Voice."))
                    return
                }
            }
        }
    }

    private func pauseFromGlasses() {
        stop()
        onWearerPause?()
    }
    private func fail(_ reason: String) {
        stop()
        onFailure?(reason)
    }
    private func detach() {
        onFramesLost?()
        stoppingStream?.cancel()
        stoppingStream = nil
        link = GlassesLink()
        preview?.clear(close:true)
        preview = nil
        attachment = UUID()
        watchdog?.cancel()
        watchdog = nil
        videoTokens.clear()
        if running == .phone { phone.stop() }
        camera?.stop()
        camera = nil
        window.clear()
        image = nil
        lastFrame = nil
        frameSize = .zero
    }
    /// On glasses with muted audio during camera use, let the camera stop before playback.
    func releaseDuringReply() async throws {
        guard running == .glasses, !released, let old = camera else { return }
        released = true
        retiring = old
        detach()
        status = String(iris:"Pause camera during replies")
        for _ in 0..<35 {
            try Task.checkCancellation()
            if old.state == .stopped && old.stream.state == .stopped { retiring = nil; return }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw AppIssue(String(iris:"Camera couldn’t pause. Choose Voice."))
    }
    func resumeAfterReply() {
        guard running == .glasses, released, resuming == nil else { return }
        let previous = retiring
        let tag = stamp
        status = String(iris:"Resuming camera")
        resuming = Task { [weak self] in
            if let previous {
                for _ in 0..<35 {
                    if previous.state == .stopped && previous.stream.state == .stopped { break }
                    do { try await Task.sleep(for:.milliseconds(80)) } catch { return }
                }
            }
            // The child stream tears down separately from its Camera. Avoid
            // immediately reclaiming it within the same SDK callback cycle.
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard let self, self.stamp == tag, !Task.isCancelled else { return }
            self.resuming = nil
            guard previous == nil || (previous?.state == .stopped && previous?.stream.state == .stopped) else {
                self.fail(String(iris:"Camera not ready. Reconnect to continue."))
                return
            }
            self.retiring = nil
            self.released = false
            self.watch()
            self.attach()
        }
    }
    func stop() {
        standbyTimer?.cancel()
        standbyTimer = nil
        if standby { standby = false }
        usingStandby = false
        expiresAt = 0
        let oldSession = session
        let oldCamera = camera ?? retiring
        stamp = UUID()
        resuming?.cancel()
        resuming = nil
        retiring = nil
        released = false
        sessionTokens.clear()
        detach()
        session = nil
        if let oldSession {
            if oldSession.state != .stopped && oldSession.state != .stopping { oldSession.stop() }
            drain.track {
                let sessionDone = oldSession.state == .stopped || oldSession.state == .idle
                guard let oldCamera else { return sessionDone }
                return sessionDone && oldCamera.state == .stopped && oldCamera.stream.state == .stopped
            }
        }
        running = .voice
        status = String(iris:"Camera off")
    }
}

/// Thread-safe rate gate for frame callbacks.
final class FrameClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -Double.infinity
    func due(_ time: TimeInterval, every interval: TimeInterval) -> Bool {
        lock.withLock {
            guard time - last >= interval else { return false }
            last = time
            return true
        }
    }
}
