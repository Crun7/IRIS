import AVFoundation
import Speech
import SwiftUI
import Accelerate

/// Keep the audio callback independent of the main actor. Retiring a request
/// atomically stops feeding it, even if the engine has another buffer in flight.
final class MicrophonePipe: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechAudioBufferRecognitionRequest?
    private var lastMeter = 0.0
    let meter: @Sendable (Float) -> Void
    private let local:LocalSpeechInput?
    private let apple:AppleInput?
    init(local:LocalSpeechInput? = nil,apple:AppleInput? = nil,meter: @escaping @Sendable (Float) -> Void) {
        self.local = local
        self.apple = apple
        self.meter = meter
    }
    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        let old = current
        current = request
        lock.unlock()
        old?.endAudio()
    }
    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        current?.append(buffer)
        let now = ProcessInfo.processInfo.systemUptime
        let ready = now - lastMeter >= 0.075
        if ready { lastMeter = now }
        lock.unlock()
        apple?.consume(buffer)
        local?.consume(buffer)
        if ready, let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(channel, 1, &rms, vDSP_Length(buffer.frameLength))
            meter(min(1, max(0, (20 * log10(max(rms, 0.0001)) + 52) / 42)))
        }
    }
}

@MainActor
class VoiceIO: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    struct RouteChoice: Identifiable {
        let id: String
        let name: String
        let bluetooth: Bool
    }
    var dotName = "Dot"
    @Published private(set) var choices: [RouteChoice] = []
    private var selectedRoute: String?
    private var pick: CheckedContinuation<String, Error>?
    func pickRoute(_ id: String?) {
        let ready = pick
        pick = nil
        choices = []
        if let id { ready?.resume(returning:id) }
        else { ready?.resume(throwing:CancellationError()) }
    }
    @Published private(set) var active = false
    @Published private(set) var speaking = false
    @Published private(set) var route = String(iris:"System audio")
    @Published private(set) var hardwareInput = ""
    @Published private(set) var isHeadset = false
    @Published private(set) var echoProcessing = false
    @Published private(set) var level: Float = 0

    var inputChoice:RecognitionChoice = .system
    var inputDelay:Double = 0.95
    private var downloadedInput:LocalSpeechInput?
    private var appleInput:AppleInput?
    @Published private(set) var inputName = ""
    @Published private(set) var loadingRecognition = false
    @Published private(set) var decoding = false
    var onLocalWords:((LocalDictationEvent)->Void)?
    var onWords: ((String,Bool) -> Void)?
    var onVoiceStarted: (() -> Void)?
    var onLevel: ((Float,TimeInterval)->Void)?
    var onPlaybackEnd: (() -> Void)?
    var onProblem: ((String) -> Void)?
    private let audio = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var synth = AVSpeechSynthesizer()
    @Published private(set) var preparingSerena = false
    private var loading: SpeechTicket?
    private var serenaPlayback: SerenaPlayback?
    private var releaseModel:Task<Void,Never>?
    private var pipe: MicrophonePipe?
    private var listening: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var renewal: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var speechID = UUID()
    private var lifecycle = UUID()
    private var originalOut: String?
    private var originalIn: String?
    private var outstanding: Set<ObjectIdentifier> = []
    private var lastSpoken = ""
    private var echoUntil = 0.0
    private var startedAt = 0.0
    private var failures = 0
    private var localeID = "zh-CN"
    private var allowBargeIn = true
    private var dictationHeld = false
    private var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    private var selectedVoice: String?
    private var preparing = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var playbackText: String { speaking || now < echoUntil ? lastSpoken : "" }
    var canInterrupt: Bool { allowBargeIn || (!speaking && now >= echoUntil) }

    override init() {
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true
    }

    func permissions(recognize: Bool) async throws {
        if recognize && inputChoice != .system && !RecognitionFiles().installed(inputChoice) {
            throw AppIssue(String(iris:"Download the selected model in Settings → Conversation → Speech recognition."))
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        guard mic else { throw AppIssue(String(iris:"Microphone access is required to speak. Enable it in Settings or type.")) }
    }

    // Only the legacy API uses this authorization. SpeechAnalyzer and
    // downloaded recognizers work with microphone permission alone.
    private func authorizeLegacyDictation() async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw AppIssue(String(iris:"Allow Speech Recognition in Settings or type instead.")) }
    }

    func start(headsetRequired: Bool, language: String, bargeIn: Bool, speed: SpeechPace,
               voice: String, serena: Bool, recognize: Bool = true) async throws {
        stop()
        preparing = true
        let tag = lifecycle
        do {
            localeID = language
            allowBargeIn = bargeIn
            selectedVoice = !voice.isEmpty && AVSpeechSynthesisVoice(identifier:voice)?.language == language ? voice : nil
            rate = speed.systemRate
            if recognize && inputChoice != .system {
                inputName = inputChoice.label
                loadingRecognition = true
                defer { if lifecycle == tag { loadingRecognition = false } }
                do {
                    let local = try await LocalSpeechInput.prepare(inputChoice,language:language,delay:inputDelay) { [weak self] event in
                        guard let self,self.lifecycle == tag,self.active,!self.dictationHeld else { return }
                        switch event {
                        case .failed:
                            self.problem(String(iris:"Recognition stopped. Check your download or select Apple."))
                        case .tooLong:
                            self.problem(String(iris:"That utterance was too long. Nothing was sent. Try shorter questions."))
                        case .decoding: self.decoding = true
                        default: self.decoding = false
                        }
                        if self.lifecycle == tag { self.onLocalWords?(event) }
                    }
                    try Task.checkCancellation()
                    guard lifecycle == tag else { throw CancellationError() }
                    downloadedInput = local
                } catch is CancellationError { throw CancellationError() }
                catch { throw AppIssue(String(iris:"Couldn’t load the model. Check your download or select Apple.")) }
            } else if recognize {
                loadingRecognition = true
                defer { if lifecycle == tag { loadingRecognition = false } }
                let plan = await AppleSpeechPlan.resolve(language)
                guard !Task.isCancelled,lifecycle == tag else { throw CancellationError() }
                guard let ready = plan.ready else {
                    throw AppIssue(String(iris:"Get Apple’s on-device files in Settings → Conversation → Speech recognition, or type."))
                }
                inputName = ready.engine.rawValue
                if #available(iOS 26,*),ready.engine != .legacy {
                    do {
                        let live = try await LiveAppleSpeech.prepare(ready) { [weak self] text,final in
                            guard let self,self.lifecycle == tag,self.active,!self.dictationHeld else { return }
                            self.onWords?(text,final)
                        } failed: { [weak self] in
                            guard let self,self.lifecycle == tag else { return }
                            self.problem(String(iris:"On-device recognition stopped. Check the voice files or type."))
                        }
                        guard !Task.isCancelled,lifecycle == tag else { live.stop(); throw CancellationError() }
                        appleInput = live
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw AppIssue(String(iris:"On-device recognition stopped. Check the voice files or type.")) }
                } else {
                    try await authorizeLegacyDictation()
                    guard !Task.isCancelled,lifecycle == tag else { throw CancellationError() }
                    guard let local = SFSpeechRecognizer(locale:ready.locale), local.supportsOnDeviceRecognition else {
                        throw AppIssue(String(iris:"No on-device dictation files. Check your conversation language and dictation files in Iris or type."))
                    }
                    recognizer = local
                }
            }
            if serena {
                releaseModel?.cancel()
                let ticket = SpeechTicket()
                loading = ticket
                preparingSerena = true
                do { try await SerenaWorker.shared.prepare(ticket:ticket) }
                catch let issue as SerenaFailure { throw AppIssue(issue.explanation) }
                guard tag == lifecycle, !Task.isCancelled, !ticket.cancelled else { throw CancellationError() }
                loading = nil
                preparingSerena = false
            }
            try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try audio.setActive(true)
            let inputs = audio.availableInputs ?? []
            let bluetooth = inputs.filter { $0.portType == .bluetoothHFP }
            var preferred: AVAudioSessionPortDescription?
            if !bluetooth.isEmpty {
                let activeID = audio.currentRoute.inputs.first?.uid
                let ordered = bluetooth.sorted { a,b in (a.uid == activeID ? 0 : 1) < (b.uid == activeID ? 0 : 1) }
                if let existing = ordered.first(where: { $0.uid == selectedRoute }), existing.uid == activeID || ordered.count == 1 {
                    preferred = existing
                } else {
                    let choice: String = try await withCheckedThrowingContinuation { continuation in
                        self.pick = continuation
                        self.choices = ordered.map { RouteChoice(id:$0.uid, name:$0.portName, bluetooth:true) }
                    }
                    guard tag == lifecycle, let device = ordered.first(where: { $0.uid == choice }) else { throw CancellationError() }
                    preferred = device
                }
            }
            if let preferred { try audio.setPreferredInput(preferred) }
            let requireBT = preferred != nil || headsetRequired
            if requireBT {
                for _ in 0..<25 {
                    if hasBluetooth && preferred?.uid == audio.currentRoute.inputs.first?.uid { break }
                    try await Task.sleep(for: .milliseconds(100))
                    guard tag == lifecycle else { throw CancellationError() }
                }
                guard let preferred, hasBluetooth, preferred.uid == audio.currentRoute.inputs.first?.uid else {
                    throw AppIssue(String(iris:"Connect your glasses and select them in Control Centre, then try again."))
                }
                selectedRoute = preferred.uid
            } else if let output = audio.currentRoute.outputs.first, [.builtInReceiver,.builtInSpeaker].contains(output.portType) {
                // Speaker consent is per activation, including after diagnostics.
                let result: String = try await withCheckedThrowingContinuation { continuation in
                    self.pick = continuation
                    self.choices = [RouteChoice(id:"builtin",name:String(iris:"Use iPhone speaker"),bluetooth:false)]
                }
                guard tag == lifecycle, result == "builtin" else { throw CancellationError() }
                selectedRoute = nil
                if audio.currentRoute.outputs.first?.portType == .builtInReceiver {
                    try audio.overrideOutputAudioPort(.speaker)
                }
            }
            try Task.checkCancellation()
            guard tag == lifecycle else { throw CancellationError() }
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            do { try input.setVoiceProcessingEnabled(true) }
            catch { /* Some HFP devices perform their own processing. */ }
            echoProcessing = input.isVoiceProcessingEnabled
            if requireBT && (!hasBluetooth || preferred?.uid != audio.currentRoute.inputs.first?.uid) {
                throw AppIssue(String(iris:"Paused. Select your glasses as the audio output in Control Centre."))
            }
            if serena {
                let output = try SerenaOutput(engine:engine,speed:speed)
                let playback = SerenaPlayback(play:{ [weak self] samples, done in
                    guard let self, self.lifecycle == tag, self.active, self.sameRoute,
                          self.engine?.isRunning == true else { return false }
                    return output.schedule(samples,completion:done)
                },reset:{ output.reset() })
                playback.onStart = { [weak self] line in
                    guard let self, self.lifecycle == tag else { return }
                    self.onVoiceStarted?()
                    self.lastSpoken = String((self.lastSpoken + line).suffix(800))
                }
                playback.onEnd = { [weak self] in
                    guard let self, self.lifecycle == tag, self.active else { return }
                    self.completedSpeech()
                }
                playback.onError = { [weak self] reason in
                    guard let self, self.lifecycle == tag else { return }
                    self.problem(reason)
                }
                serenaPlayback = playback
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AppIssue(String(iris:"The microphone is busy. Try again shortly.")) }
            let collector = MicrophonePipe(local:downloadedInput,apple:appleInput) { [weak self] value in
                Task { @MainActor in
                    guard self?.lifecycle == tag else { return }
                    self?.level = value
                    if let self, self.active, !self.dictationHeld, !self.speaking {
                        self.onLevel?(value,self.now)
                    }
                }
            }
            pipe = collector
            Self.install(collector, on: input, format: format)
            engine.prepare()
            try engine.start()
            guard !requireBT || (hasBluetooth && preferred?.uid == audio.currentRoute.inputs.first?.uid) else {
                throw AppIssue(String(iris:"Paused until Bluetooth call audio is ready."))
            }
            originalIn = audio.currentRoute.inputs.first?.uid
            originalOut = audio.currentRoute.outputs.first?.uid
            hardwareInput = audio.currentRoute.inputs.first?.portName ?? String(iris:"Unknown microphone")
            route = audio.currentRoute.outputs.first?.portName ?? String(iris:"System audio")
            isHeadset = hasBluetooth
            failures = 0
            active = true
            preparing = false
            listenForChanges()
            if recognize { renew() }
        } catch {
            if lifecycle == tag { stop() }
            if error is AppIssue || error is CancellationError { throw error }
            throw AppIssue(String(iris:"Couldn’t start audio. End any other call and check microphone access."))
        }
    }

    private nonisolated static func install(_ pipe: MicrophonePipe, on input: AVAudioInputNode, format: AVAudioFormat) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in pipe.consume(buffer) }
    }

    private var hasBluetooth: Bool {
        audio.currentRoute.inputs.first?.portType == .bluetoothHFP && audio.currentRoute.outputs.first?.portType == .bluetoothHFP
    }
    private var sameRoute: Bool {
        originalOut != nil && originalIn != nil && audio.currentRoute.outputs.first?.uid == originalOut &&
        audio.currentRoute.inputs.first?.uid == originalIn
    }
    private func listenForChanges() {
        let tag = lifecycle
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
            AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange
        ]
        for name in names {
            let observed: AnyObject? = name == .AVAudioEngineConfigurationChange ? engine : nil
            observers.append(center.addObserver(forName: name, object: observed, queue: .main) { [weak self] note in
                let interruption = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle == tag, self.active else { return }
                    if name == AVAudioSession.interruptionNotification,
                       interruption != AVAudioSession.InterruptionType.began.rawValue { return }
                    if name == AVAudioSession.routeChangeNotification || name == .AVAudioEngineConfigurationChange {
                        if self.sameRoute && self.engine?.isRunning == true { return }
                    }
                    self.problem(String(iris:"Audio device or call changed. Check the output before resuming."))
                }
            })
        }
    }

    private func problem(_ message: String) {
        stop()
        onProblem?(message)
    }

    private func cancelRecognition() {
        appleInput?.suspend()
        downloadedInput?.suspend()
        decoding = false
        speechID = UUID()
        renewal?.cancel()
        renewal = nil
        pipe?.set(nil)
        listening?.cancel()
        listening = nil
    }

    func holdDictation(_ hold: Bool) {
        guard dictationHeld != hold else { return }
        dictationHeld = hold
        if hold { cancelRecognition() }
        else if active { renew() }
    }

    func discardUtterance() {
        guard active, !dictationHeld else { return }
        if let downloadedInput { decoding = false; downloadedInput.restart() }
        else { renew() }
    }

    func renew() {
        if let appleInput {
            if active && !dictationHeld { appleInput.renew() }
            return
        }
        // Downloaded models finish an utterance at silence. Keep any speech that
        // arrived while the last sentence was being decoded.
        if let downloadedInput {
            if active && !dictationHeld { downloadedInput.listen() }
            return
        }
        cancelRecognition()
        guard active, !dictationHeld, let recognizer else { return }
        let tag = speechID
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = localeID.hasPrefix("en") ?
            ["Iris", "GPT", "left", "right", "End conversation", "Call my Dot", "Ask my Dot to"] :
            ["Iris", "GPT", "帮我看看", "左边", "右边", "结束对话", "呼叫"+dotName, "交给"+dotName, "交给 Dot"]
        startedAt = now
        listening = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let didFail = error != nil
            Task { @MainActor in
                guard let self, self.speechID == tag, self.active else { return }
                if let words, !words.isEmpty {
                    self.failures = 0
                    self.onWords?(words, final)
                }
                guard self.speechID == tag, final || didFail else { return }
                if didFail && self.now - self.startedAt < 3 { self.failures += 1 } else { self.failures = 0 }
                if self.failures >= 3 {
                    self.problem(String(iris:"On-device dictation is unavailable. Check your dictation language or type."))
                    return
                }
                self.scheduleRestart(delay: didFail ? 0.32 : 0.05)
            }
        }
        pipe?.set(request)
        scheduleRestart(delay: 48)
    }

    private func scheduleRestart(delay: Double) {
        let id = speechID
        renewal?.cancel()
        renewal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard self?.speechID == id else { return }
            self?.renew()
        }
    }

    func say(_ text: String) {
        guard active, !text.isEmpty else { return }
        guard sameRoute else { problem(String(iris:"Audio output changed. Playback stopped.")); return }
        if let serenaPlayback {
            if !speaking && now > echoUntil { lastSpoken = "" }
            speaking = true
            serenaPlayback.speak(text)
            return
        }
        let speech = AVSpeechUtterance(string: text)
        speech.rate = rate
        speech.voice = selectedVoice.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: localeID)
        speech.postUtteranceDelay = 0.025
        if !speaking && now > echoUntil { lastSpoken = "" }
        lastSpoken = String((lastSpoken + text).suffix(800))
        speaking = true
        outstanding.insert(ObjectIdentifier(speech))
        synth.speak(speech)
    }

    func hush() {
        serenaPlayback?.stop()
        outstanding.removeAll()
        if speaking { echoUntil = now + 0.32 }
        speaking = false
        synth.stopSpeaking(at: .immediate)
    }

    private func finished(_ id: ObjectIdentifier) {
        guard outstanding.remove(id) != nil, outstanding.isEmpty else { return }
        completedSpeech()
    }

    // Keep output on the existing route just long enough for a local cue.
    // No mic tap, recognition or new audio session while reading the notice.
    private var cueTimeout:Task<Void,Never>?
    func cancelCue() {
        if cueTimeout != nil { stop() }
    }
    func finishWithCue(_ text:String) {
        guard active, sameRoute else { stop(); return }
        holdDictation(true)
        recognizer = nil
        if pipe != nil { engine?.inputNode.removeTap(onBus:0); pipe = nil }
        level = 0
        cueTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(8)) } catch { return }
            self?.stop()
        }
        say(text)
    }

    private func completedSpeech() {
        if cueTimeout != nil { stop(); return }
        echoUntil = now + 0.52
        speaking = false
        if active && !allowBargeIn { renew() }
        onPlaybackEnd?()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.active, self.outstanding.contains(id) else { return }
            self.onVoiceStarted?()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    func stop() {
        cueTimeout?.cancel()
        cueTimeout = nil
        pickRoute(nil)
        let owned = active || preparing
        if loading != nil || serenaPlayback != nil {
            loading?.cancel()
            loading = nil
            preparingSerena = false
            releaseModel?.cancel()
            releaseModel = Task {
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
                SerenaWorker.shared.unload()
            }
        }
        lifecycle = UUID()
        active = false
        preparing = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        hush()
        echoUntil = 0
        lastSpoken = ""
        cancelRecognition()
        appleInput?.stop()
        appleInput = nil
        inputName = ""
        downloadedInput = nil
        loadingRecognition = false
        recognizer = nil
        dictationHeld = false
        if let engine {
            if pipe != nil { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
        }
        serenaPlayback = nil
        pipe = nil
        engine = nil
        originalIn = nil
        originalOut = nil
        level = 0
        isHeadset = false
        if owned { try? audio.setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
