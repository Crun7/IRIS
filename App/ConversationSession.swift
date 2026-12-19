import Foundation
import SwiftUI
import AVFAudio

enum SpeechPace: Double, CaseIterable {
    case normal = 1, brisk = 1.25, fast = 1.5, faster = 1.75, double = 2
    var label: String { String(format:"%.2f×",rawValue) }
    var systemRate: Float {
        min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(rawValue))
    }
    static func read(_ defaults: UserDefaults, serena:Bool = false) -> Self {
        // Argument-domain values arrive as strings. Typed accessors also
        // preserve the numeric preferences saved by earlier app versions.
        if defaults.object(forKey:"playbackMultiplier") != nil {
            return Self(rawValue:defaults.double(forKey:"playbackMultiplier")) ?? (serena ? .brisk : .normal)
        }
        if serena { return .brisk }
        // Old builds stored an AVSpeechUtterance rate in 0.40 ... 0.60.
        guard let old = defaults.object(forKey:"speed") as? Double, (0.40...0.60).contains(old) else { return .normal }
        return allCases.min { abs($0.rawValue-old*2) < abs($1.rawValue-old*2) } ?? .normal
    }
}

@MainActor
final class Preferences: ObservableObject {
    private let defaults: UserDefaults
    var locationChanged:(()->Void)?
    @Published var locationMode:LocationMode {
        didSet {
            guard oldValue != locationMode else { return }
            defaults.set(locationMode.rawValue,forKey:"locationMode")
            locationChanged?()
        }
    }
    @Published var concise: Bool { didSet { defaults.set(concise, forKey: "concise") } }
    @Published var interrupt: Bool { didSet { defaults.set(interrupt, forKey: "interrupt") } }
    @Published var stopDuringReply: Bool { didSet { defaults.set(stopDuringReply, forKey: "release") } }
    @Published var quickReturn:Bool { didSet { defaults.set(quickReturn,forKey:"quickReturn") } }
    @Published var dotShortcut:String { didSet { defaults.set(dotShortcut,forKey:"dotShortcut") } }
    @Published var dotConfigured:Bool { didSet { defaults.set(dotConfigured,forKey:"configuredDotShortcut") } }
    @Published var voiceDot:Bool { didSet { defaults.set(voiceDot,forKey:"voiceDot") } }
    @Published var recentView:Bool { didSet { defaults.set(recentView,forKey:"recentView") } }
    @Published var pocket: Bool { didSet { defaults.set(pocket, forKey: "pocket") } }
    @Published var interfaceLanguage:InterfaceLanguage {
        didSet {
            guard oldValue != interfaceLanguage else { return }
            interfaceLanguage.save(to:defaults)
        }
    }
    @Published var recognition:RecognitionChoice {
        didSet { defaults.set(recognition.rawValue,forKey:recognitionLanguage.key) }
    }
    var recognitionLanguage:RecognitionLanguage { RecognitionLanguage(language) }
    func selectRecognizer(_ choice:RecognitionChoice, for group:RecognitionLanguage) {
        guard group.options.contains(choice) else { return }
        if recognitionLanguage == group { recognition = choice }
        else { defaults.set(choice.rawValue,forKey:group.key) }
    }
    func forgetRecognizer(_ choice:RecognitionChoice) {
        for group in RecognitionLanguage.allCases where defaults.string(forKey:group.key) == choice.rawValue {
            selectRecognizer(.system,for:group)
        }
    }
    var foregroundSpeech:Bool { usesSerena || recognition != .system }
    @Published var language: String {
        didSet {
            defaults.set(language,forKey:"language")
            if recognitionLanguage != RecognitionLanguage(oldValue) {
                recognition = RecognitionChoice.read(defaults,language:language)
            }
        }
    }
    var english:Bool { language.hasPrefix("en") }
    var usesSerena:Bool { serena && !english }
    private let presetShortcut:String
    private let presetName:String?
    var dotName:String {
        guard dotConfigured, dotShortcut == presetShortcut, let presetName else { return "Dot" }
        return presetName
    }
    var callLabel:String { String(format:String(iris:"Call %@"),dotName) }
    static func wantsSerena(_ defaults:UserDefaults, hasPack:Bool) -> Bool {
        defaults.object(forKey:"serena") == nil ? hasPack : defaults.bool(forKey:"serena")
    }
    static func defaultLanguage(ui:String, region:String?) -> String {
        if ui.hasPrefix("zh") { return "zh-CN" }
        return region == "GB" ? "en-GB" : "en-US"
    }
    @Published var delay: Double { didSet { defaults.set(delay, forKey: "silence") } }
    @Published var serena: Bool { didSet { defaults.set(serena,forKey:"serena") } }
    @Published var speed: SpeechPace { didSet { defaults.set(speed.rawValue, forKey: "playbackMultiplier") } }
    @Published var voice: String { didSet { defaults.set(voice, forKey: "voice") } }
    init(defaults:UserDefaults = .standard, provisionedDot:String? = Bundle.main.object(forInfoDictionaryKey:"IrisDotShortcut") as? String,
         dotAlias:String? = Bundle.main.object(forInfoDictionaryKey:"IrisDotAlias") as? String) {
        self.defaults = defaults
        interfaceLanguage = InterfaceLanguage.read(defaults)
        defaults.register(defaults: ["concise":true,"interrupt":true,"silence":0.95])
        locationMode = LocationMode.read(defaults)
        concise = defaults.bool(forKey: "concise")
        interrupt = defaults.bool(forKey: "interrupt")
        stopDuringReply = defaults.bool(forKey: "release")
        quickReturn = defaults.object(forKey:"quickReturn") as? Bool ?? true
        let explicit = defaults.bool(forKey:"configuredDotShortcut")
        let preset = provisionedDot?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let provisioned = !preset.contains("$(") && DotLink.run(preset) != nil
        presetShortcut = provisioned ? preset : ""
        let alias = dotAlias?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        presetName = provisioned && !alias.contains("$(") && (1...24).contains(alias.count) &&
            alias.rangeOfCharacter(from:.controlCharacters) == nil && !SpeechGate.normalized(alias).isEmpty ? alias : nil
        dotConfigured = explicit || provisioned
        dotShortcut = explicit ? defaults.string(forKey:"dotShortcut") ?? "" :
            provisioned ? preset : "Call Dot"
        voiceDot = defaults.bool(forKey:"voiceDot")
        recentView = defaults.bool(forKey:"recentView")
        pocket = defaults.bool(forKey: "pocket")
        // Keep existing Mandarin speech on upgrades, even on English phones.
        let ui = Bundle.main.preferredLocalizations.first ?? "en"
        let hasVoicePack = [SerenaFiles.directory, SerenaFiles.cache].contains { FileManager.default.fileExists(atPath:$0.path) }
        let keepMandarin = FileManager.default.fileExists(atPath:SerenaFiles.directory.path) || (hasVoicePack && defaults.bool(forKey:"serena"))
        let selectedLanguage = defaults.string(forKey:"language") ?? (keepMandarin ? "zh-CN" :
            Self.defaultLanguage(ui:ui, region:Locale.current.region?.identifier))
        language = selectedLanguage
        recognition = RecognitionChoice.read(defaults,language:selectedLanguage)
        delay = defaults.double(forKey: "silence")
        let chosen = NativeSerena.showChoice && Self.wantsSerena(defaults,hasPack:hasVoicePack)
        serena = chosen
        speed = SpeechPace.read(defaults,serena:chosen && !selectedLanguage.hasPrefix("en"))
        voice = defaults.string(forKey: "voice") ?? ""
    }
}

enum Screen: String, Identifiable {
    case liveCall, liveSetup, settings, glasses, history, composer, diagnostics, accounts, dot, sound, dialogue, privacy
    var id: String { rawValue }
}

@MainActor
final class ConversationSession: ObservableObject {
    @Published private(set) var source = VisionSource.voice
    @Published private(set) var browsingAgents = false
    var showsConversation:Bool {
        guard !browsingAgents, !testing, !isDemo else { return false }
        return hasSession || !question.isEmpty || incomplete || awaitingImage
    }
    func showAgents() {
        guard !testing,!isDemo,!video.link.withheld else { return }
        reader.stop()
        if live || connecting || waiting || audio.speaking { pause() }
        browsingAgents = true
    }
    func showConversation() { browsingAgents = false }

    @Published private(set) var dialogue = Dialogue()
    @Published private(set) var connecting = false
    @Published private(set) var live = false
    @Published private(set) var paused = false
    @Published private(set) var waiting = false
    @Published private(set) var partial = ""
    @Published private(set) var question = ""
    @Published private(set) var response = ""
    @Published private(set) var typedTurn = false
    @Published private(set) var incomplete = false
    @Published var confirmEnd = false
    private var unsentHandoff: String?
    let sight = LiveTools()
    let reader = LocalReader()
    let inbox = DotInbox()
    @Published private(set) var wantsDotReplies = false
    @Published private(set) var selectedQuote:String?
    @Published private(set) var parked:[ParkedTopic] = []
    @Published private(set) var restoredTopic = false
    @Published private(set) var speechStats = SpeechStats()
    private var rhythm = TurnTiming()
    private var quotePlayback = false
    private var recallJob = false
    private var inForeground = true
    private var playingHint:Task<Void,Never>?
    private var hintID = UUID()
    private var cueInProgress = false
    private var editingTarget = false
    func editTarget(_ editing:Bool) {
        guard live, editing != editingTarget else { return }
        editingTarget = editing
        if editing { resetWords() }
        audio.holdDictation(editing || quotePlayback || cueInProgress || video.link.withheld)
    }
    private(set) var dotTask = ""
    var dotIsCurrentTurn:Bool {
        unsentHandoff == nil && !incomplete && dialogue.turns.last?.question == question &&
            dialogue.turns.last?.answer == response
    }
    var dotDraft:String {
        guard account.signed else { return "" }
        if let unsentHandoff { return unsentHandoff }
        if incomplete && !question.isEmpty { return DotLink.interrupted(question,reply:response,english:prefs.english) }
        if !question.isEmpty && !dotIsCurrentTurn {
            // Local walking directions can reveal the user's route. Never
            // prefill them, nor silently substitute a previous GPT answer.
            return question
        }
        return DotLink.draft(for:dialogue.turns.last,english:prefs.english)
    }
    @Published private(set) var latency: Double?
    @Published private(set) var started: Date?
    @Published private(set) var demoStep: Int?
    @Published private(set) var testing = false
    @Published private(set) var testPhrase = ""
    @Published private(set) var testWords = ""
    @Published private(set) var usesTestDictation = false
    @Published var message: String?
    @Published var sheet: Screen?
    @Published private(set) var savedSession: Checkpoint?
    @Published private(set) var handoffImage: UIImage?
    @Published private(set) var dotCamera: VisionSource?
    @Published private(set) var dotError: String?
    @Published private(set) var wantsDotShare = false
    private(set) var prefillDotTurn = false
    @Published private(set) var openingDot = false
    private var dotLaunchID = UUID()
    var dotLauncher: @MainActor (URL) async -> Bool = { url in
        #if targetEnvironment(simulator)
        return false
        #else
        return await UIApplication.shared.open(url)
        #endif
    }
    private var dotJob: Task<Void,Never>?
    private var dotID = UUID()
    private struct LockedConversation {
        let scope: String
        let record: Checkpoint
        let saved: Checkpoint?
        let parked:[ParkedTopic]
    }
    @Published private var locked: LockedConversation?
    var hasLockedConversation: Bool { locked != nil }
    var hasUnsavedTurns:Bool { unsavedCurrent || parked.contains(where:\.unsaved) }
    var unsavedCurrent: Bool {
        guard !dialogue.transcript.isEmpty else { return false }
        guard let savedSession else { return true }
        return savedSession.lines != Checkpoint(title:"",dialogue:dialogue).lines
    }
    var isDemo: Bool { demoStep != nil }
    var hasSession: Bool { connecting || live || paused || waiting || !dialogue.turns.isEmpty || !parked.isEmpty || isDemo }
    var busy: Bool { waiting || audio.speaking }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    let account: Account
    let video: VisualInput
    /// The separate, paid real-time mode. Owns audio and camera while active.
    let liveCall = LiveCall()
    let liveSettings = LiveSettings()
    let audio: VoiceIO
    let prefs:Preferences
    let surroundings = SceneAssistant()
    @Published private(set) var sceneBadge:String?
    @Published private(set) var hasWalkingRoute = false
    @Published private(set) var firstSentence:Double?
    @Published private(set) var firstAudio:Double?
    private var speechRequestStart:TimeInterval?
    private var estimatedSpeechEnd:TimeInterval?
    func openWalkingRoute() {
        guard hasWalkingRoute else { return }
        surroundings.openRoute()
        pause(String(iris:"Paused. Continue in Apple Maps."))
    }
    func clearPlace() {
        surroundings.clear()
        sceneBadge = nil
        hasWalkingRoute = false
    }
    private var effectiveLocation: LocationMode {
        account.allowsLiveContext && !isBackground && !isDemo && !testing ? prefs.locationMode : .off
    }
    func refreshLocation(active:Bool) {
        surroundings.followWhileTalking(active && live && effectiveLocation == .always)
    }
    func prepareLocationPermission() {
        if effectiveLocation == .always { surroundings.requestPermissionIfNeeded() }
    }
    private var requests = UUID()
    private var session = UUID()
    private var speechTimer: Task<Void, Never>?
    private var pendingFrame: Task<Void, Never>?
    @Published private(set) var awaitingImage = false
    private var process: Task<Void, Never>?
    private var connection: Task<Void, Never>?
    private var speakOnset: TimeInterval?
    private var offlineEnd:TimeInterval?
    private var heardOutput = ""
    private var offlineConfidence:Float = 0
    private var unfinishedSpeech = ""
    private var beganDuringPlayback = false
    // Scoped to the utterance that interrupted generation. A partial "等一下"
    // may resolve into a correction, or into a local stop command.
    private var interruptedQuestion: String?
    private var chunks = SpokenChunks()
    private var diagnosticTimeout: Task<Void,Never>?
    private var diagnosticPlayback: Task<Void,Never>?
    private var lastActive = 0.0
    private var inactivity: Task<Void,Never>?
    private var isBackground = false
    /// A Dot request heard while locked. Shown for review on unlock, never sent.
    private var lockedDotTask: String?

    init(account: Account? = nil, audio: VoiceIO? = nil, video: VisualInput? = nil, prefs:Preferences? = nil) {
        self.prefs = prefs ?? Preferences()
        self.account = account ?? Account()
        self.audio = audio ?? VoiceIO()
        self.video = video ?? VisualInput()
        wire()
    }
    private func wire() {
        liveCall.onDotTask = { [weak self] task in self?.queueDotFromLive(task) }
        inbox.bind(account.allowsLiveContext ? account.signedScope : nil)
        inbox.onReady = { [weak self] text, requested in
            guard let self, requested, self.suitableForCue, self.audio.isHeadset else { return }
            self.readDotWhileLive(text)
        }
        inbox.onReset = { [weak self] in
            self?.selectedQuote = nil
            self?.reader.stop()
            if self?.quotePlayback == true { self?.interrupt() }
        }
        audio.onLevel = { [weak self] value,time in
            guard let self, self.live else { return }
            self.rhythm.observe(value,at:time)
        }
        video.onSceneSample = { [weak self] frame in
            guard let self, self.live,self.inForeground,!self.isBackground,!self.video.link.withheld,
                  self.source == frame.sample.source else { return }
            self.sight.offer(frame,remember:self.prefs.recentView)
        }
        video.onFramesLost = { [weak self] in self?.clearLiveTools() }
        sight.onMatch = { [weak self] target in
            guard let self else { return }
            self.queueHint(self.prefs.english ? "I spotted "+target+"." : "看到"+target+"了。")
        }
        sight.onExpiry = { [weak self] in
            guard let self else { return }
            self.queueHint(self.prefs.english ? "Search ended." : "这次没找到，已停止。")
        }
        prefs.locationChanged = { [weak self] in
            self?.clearPlace()
            self?.refreshLocation(active:true)
        }
        account.didChangeScope = { [weak self] old, new, expired in
            self?.scopeDidChange(from:old,to:new,expired:expired)
        }
        audio.onLocalWords = { [weak self] event in self?.receiveLocal(event) }
        audio.onWords = { [weak self] text, final in self?.receive(text, final: final) }
        audio.onProblem = { [weak self] reason in self?.pause(reason) }
        audio.onVoiceStarted = { [weak self] in
            guard let self, let start = self.speechRequestStart, self.firstAudio == nil else { return }
            self.firstAudio = self.now-start
            if let end = self.estimatedSpeechEnd {
                self.speechStats.record(self.now-end)
                self.estimatedSpeechEnd = nil
            }
        }
        audio.onPlaybackEnd = { [weak self] in
            guard let self else { return }
            let held = self.quotePlayback || self.cueInProgress
            self.endProtectedAudio()
            guard !self.waiting else { return }
            self.video.resumeAfterReply()
            self.lastActive = self.now
            if !held && self.live && self.partial.isEmpty { self.audio.renew() }
            self.objectWillChange.send()
        }
        video.onPairingChanged = { [weak self] waiting in
            guard let self else { return }
            if waiting {
                self.resetWords()
                self.cancelPendingFrame()
                self.testWords = ""
                self.dialogue.purgePictures()
                self.clearLiveTools()
            }
            self.audio.holdDictation(waiting || self.quotePlayback || self.cueInProgress || self.editingTarget)
        }
        video.onFailure = { [weak self] reason in self?.videoStopped(reason) }
        video.onWearerPause = { [weak self] in self?.videoStopped(String(iris:"Glasses paused. Put them back on to continue.")) }
    }
    private func videoStopped(_ reason:String) {
        if dotCamera != nil { stopDotCamera(error:reason) } else { pause(reason) }
    }
    private func scopeDidChange(from old:String?, to new:String?, expired:Bool) {
        // A revoked login may leave the same registered client selected. Hide
        // its draft immediately, independent of SwiftUI's next render pass.
        if expired, let old, (!dialogue.transcript.isEmpty || !parked.isEmpty), !isDemo {
            locked = LockedConversation(scope:old,record:Checkpoint(title:"",dialogue:dialogue),saved:savedSession,parked:parked)
        }
        if sheet != .accounts || expired { sheet = nil }
        dotLaunchID = UUID()
        openingDot = false
        inbox.clear()
        inbox.bind(account.allowsLiveContext ? new : nil)
        speechStats = SpeechStats()
        end(keepDevice:false)
        guard let new else { return }
        defer { locked = nil }
        if let locked, locked.scope == new {
            parked = locked.parked
            apply(locked.record, saved:locked.saved)
            message = String(iris:"Chat restored. The mic and camera are off.")
        }
    }
    func discardLocked() { locked = nil }

    func select(_ mode: VisionSource) {
        guard source != mode, !isDemo, !testing else { return }
        reader.stop()
        clearLiveTools()
        let restart = live
        if busy || live || connecting { pause() }
        if mode != .glasses { video.disconnectStandby() }
        dialogue.purgePictures()
        source = mode
        message = nil
        if mode == .glasses {
            video.prepare()
            if !video.registered { sheet = .glasses; return }
        }
        if restart { begin() }
    }

    func begin(test: Bool = false, testSource: VisionSource = .voice, dictation: Bool = false) {
        guard !connecting, !live, !testing, !isDemo, !waiting, dotCamera == nil, test || (account.ready && sheet == nil) else { return }
        reader.stop()
        clearLiveTools()
        let mode = test ? testSource : source
        if test || !prefs.quickReturn { video.disconnectStandby() }
        if mode == .glasses {
            video.prepare()
            guard video.registered else {
                if test { message = String(iris:"Connect the camera under Glasses first.") } else { sheet = .glasses }
                return
            }
        }
        message = nil
        testPhrase = ""
        testWords = ""
        usesTestDictation = test && dictation
        session = UUID()
        let id = session
        if !test { browsingAgents = false }
        audio.inputChoice = prefs.recognition
        audio.inputDelay = prefs.delay
        testing = test
        connecting = true
        connection = Task { [weak self] in
            guard let self else { return }
            var warmVoice:Task<Void,Never>?
            defer { warmVoice?.cancel() }
            do {
                try await self.video.requestAccess(mode)
                try Task.checkCancellation()
                try await self.audio.permissions(recognize: !test || dictation)
                try Task.checkCancellation()
                guard id == self.session, !self.isBackground, test || self.sheet == nil else { throw CancellationError() }
                if mode == .glasses {
                    // Wait out iOS network selection and pairing before opening the mic.
                    if self.prefs.usesSerena && NativeSerena.supported {
                        warmVoice = Task {
                            // Load local weights alongside the camera handshake. No audio input.
                            try? await SerenaWorker.shared.prepare(ticket:SpeechTicket())
                        }
                    }
                    try await self.video.startGlasses()
                    try await self.video.awaitGlassesFrame()
                    guard id == self.session, !self.isBackground, test || self.sheet == nil else { throw CancellationError() }
                }
                self.audio.dotName = self.prefs.dotName
                try await self.audio.start(headsetRequired: mode == .glasses, language: self.prefs.language,
                                           bargeIn: self.prefs.interrupt, speed: self.prefs.speed,
                                           voice: self.prefs.voice, serena:self.prefs.usesSerena, recognize: !test || dictation)
                try Task.checkCancellation()
                guard id == self.session, !self.isBackground, test || self.sheet == nil else { throw CancellationError() }
                if mode != .glasses { try self.video.start(mode) }
                self.connecting = false
                self.live = !test
                self.refreshLocation(active:true)
                if test {
                    self.diagnosticTimeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(75)) } catch { return }
                        self?.stopTesting()
                    }
                } else {
                    self.paused = false
                    self.started = self.started ?? Date()
                    self.lastActive = self.now
                    self.startInactivityCheck()
                }
            } catch {
                guard id == self.session else { return }
                self.pause(error is CancellationError ? String(iris:"Connection cancelled.") : AppIssue.readable(error))
            }
        }
    }

    private func startInactivityCheck() {
        inactivity?.cancel()
        inactivity = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, self.live else { return }
                if !self.busy && self.now - self.lastActive > 180 {
                    self.pause(String(iris:"Three minutes of silence. Mic and camera paused."))
                    return
                }
            }
        }
    }

    func testSound() {
        guard testing, !connecting, !audio.speaking, diagnosticPlayback == nil,
              video.running == .voice || video.hasView else { return }
        // Diagnostics can be opened before login and have their own source.
        guard video.running == .glasses, prefs.stopDuringReply else {
            playTestPhrase()
            return
        }
        let id = session
        testPhrase = ""
        diagnosticPlayback = Task { [weak self] in
            guard let self, self.session == id, self.testing, !Task.isCancelled else { return }
            do {
                try await self.video.releaseDuringReply()
                guard self.session == id, self.testing, !Task.isCancelled else { return }
                self.diagnosticPlayback = nil
                // onPlaybackEnd resumes the stream just as it does in a conversation.
                self.playTestPhrase()
            } catch {
                guard self.session == id, self.testing, !Task.isCancelled else { return }
                self.pause(AppIssue.readable(error))
            }
        }
    }

    private func playTestPhrase() {
        let phrases = prefs.english ? ["the lighthouse", "a quiet forest", "a blue kite", "a cloud above the hills"] :
            ["海边的灯塔","清晨的松林","蓝色的风筝","山间的云朵"]
        testPhrase = phrases.randomElement()!
        audio.say((prefs.english ? "Sound check, " : "试音，") + testPhrase)
    }

    func stopTesting() {
        guard testing else { return }
        session = UUID()
        connection?.cancel()
        diagnosticTimeout?.cancel()
        diagnosticPlayback?.cancel()
        diagnosticPlayback = nil
        video.stop()
        audio.stop()
        connecting = false
        testing = false
        testPhrase = ""
        testWords = ""
        usesTestDictation = false
    }

    private func resetWords() {
        speechTimer?.cancel()
        speechTimer = nil
        partial = ""
        unfinishedSpeech = ""
        beganDuringPlayback = false
        speakOnset = nil
        offlineEnd = nil
        offlineConfidence = 0
        heardOutput = ""
        interruptedQuestion = nil
    }

    private func receiveLocal(_ event:LocalDictationEvent) {
        guard !isBackground, !video.link.withheld, live || (testing && usesTestDictation) else { return }
        switch event {
        case .began(let onset):
            heardOutput = audio.playbackText
            if !heardOutput.isEmpty { beganDuringPlayback = true }
            if !testing {
                if speakOnset == nil { speakOnset = onset }
                speechTimer?.cancel()
                lastActive = now
                // A headset with active echo processing may stop playback
                // promptly. All interpretation still waits for a final result.
                if !quotePlayback, !cueInProgress, audio.isHeadset, audio.speaking,
                   prefs.interrupt, audio.echoProcessing {
                    if waiting && !typedTurn { interruptedQuestion = question }
                    interrupt(resetInput:false)
                }
            }
        case .result(let result,let onset,let end):
            defer { if partial.isEmpty { resetWords() } }
            guard now-end <= 4.5, end>=onset else {
                message = String(iris:"Recognition fell behind. Please repeat the question.")
                return
            }
            if testing {
                if heardOutput.isEmpty { receive(result.text,final:true) }
                return
            }
            guard !cueInProgress,SpeechGate.accepts(result.text,whilePlaying:heardOutput) else { return }
            if speakOnset == nil { speakOnset = onset }
            offlineEnd = end
            offlineConfidence = result.confidence
            receive(result.text,final:true)
        case .ignored:
            if !testing && !quotePlayback && heardOutput.isEmpty {
                message = String(iris:"I didn’t catch that. Please say it again.")
            }
            resetWords()
        case .decoding,.failed,.tooLong: break
        }
    }

    private func receive(_ text: String, final: Bool) {
        guard !video.link.withheld else { return }
        if testing {
            if usesTestDictation && !connecting && audio.playbackText.isEmpty {
                testWords = String(text.suffix(110))
            }
            return
        }
        guard live, !testing, !text.isEmpty, !cueInProgress, !editingTarget else { return }
        if quotePlayback {
            // External text must not be able to create a prompt or a call.
            // Only a person's local stop/pause can interrupt spoken results.
            guard final,!SpeechGate.isPlaybackEcho(text,spoken:audio.playbackText) else { return }
            switch SpeechGate.action(text) {
            case .interrupt: interrupt()
            case .pause: pause()
            default: break
            }
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !audio.playbackText.isEmpty { beganDuringPlayback = true }
        if beganDuringPlayback && (DotLink.task(in:trimmed,name:prefs.dotName) != nil || DotLink.isCall(trimmed,name:prefs.dotName)) {
            resetWords()
            return
        }
        if beganDuringPlayback && WearCommand.parse(trimmed,name:prefs.dotName) != nil {
            if final { resetWords() }
            return
        }
        let local = SpeechGate.action(trimmed)
        if local == .end, SpeechGate.isPlaybackEcho(trimmed, spoken:audio.playbackText) {
            pause(String(iris:"Iris heard the end command in its own reply. Your chat is paused and intact."))
            return
        }
        if final && local != .question {
            switch local {
            case .pause: pause()
            case .end: requestEnd()
            case .interrupt: interrupt()
            case .question: break
            }
            return
        }
        guard local != .question || audio.canInterrupt else { return }
        guard SpeechGate.accepts(trimmed, whilePlaying: audio.playbackText) else { return }
        if busy {
            if !prefs.interrupt && local == .question { return }
            if waiting && !typedTurn { interruptedQuestion = question }
            interrupt(resetInput: false)
        }
        if awaitingImage { cancelPendingFrame(); message = nil }
        let combined = SpokenText.join(unfinishedSpeech,trimmed)
        if combined == partial && !final { return }
        if speakOnset == nil { speakOnset = now - 0.34 }
        lastActive = now
        partial = combined
        speechTimer?.cancel()
        let continuing = SpokenText.hasContinuation(combined)
        if final && !continuing { commitVoice(); return }
        if final { unfinishedSpeech = combined }
        let id = session
        let changed = now
        speechTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.live, self.session == id, self.partial == combined else { return }
                let remaining = self.rhythm.wait(text:combined,since:changed,now:self.now,delay:self.prefs.delay)
                guard remaining > 0.002 else { self.commitVoice(); return }
                do { try await Task.sleep(for:.seconds(min(remaining,0.15))) } catch { return }
            }
        }
    }

    func commitVoice() {
        let words = partial
        let onset = speakOnset
        let prior = interruptedQuestion
        let eligibleForCall = !beganDuringPlayback
        let allowDirectCall = audio.inputChoice == .system || offlineConfidence >= 0.90
        let localEnd = offlineEnd
        resetWords()
        guard live, !words.isEmpty else { return }
        if let command = WearCommand.parse(words,name:prefs.dotName) {
            guard eligibleForCall, sheet == nil, !isBackground, inForeground else { return }
            audio.renew()
            perform(command)
            return
        }
        if let task = DotLink.task(in:words,name:prefs.dotName) {
            guard eligibleForCall, audio.playbackText.isEmpty, sheet == nil else { return }
            if isBackground {
                // Never send from the lock screen. Keep the words for review on unlock.
                lockedDotTask = task
                audio.say(prefs.english ? "Noted for your Dot. Unlock to review and send." : "已记下，解锁后确认交给 Dot。")
                return
            }
            openDot(task:task, fromVoice:true)
            return
        }
        if DotLink.isCall(words,name:prefs.dotName) {
            guard eligibleForCall, audio.playbackText.isEmpty, !isBackground else { return }
            if prefs.voiceDot && allowDirectCall { requestDotCall() }
            else { pause(keepDevice:false); sheet = .dot }
            return
        }
        switch SpeechGate.action(words) {
        case .end: requestEnd(); return
        case .pause: pause(); return
        case .interrupt: interrupt(); return
        case .question: audio.renew()
        }
        let lastVoice = rhythm.lastSpeech.flatMap { last -> TimeInterval? in
            guard let onset, last >= onset-0.4, (0...2.7).contains(now-last) else { return nil }
            return last
        }
        rhythm.reset()
        ask(words,onset:onset,typed:false,interrupted:prior,endOfVoice:localEnd ?? lastVoice,localEnd:localEnd)
    }

    func typeQuestion(_ words: String) {
        guard !isDemo else { return }
        browsingAgents = false
        sheet = nil
        ask(words, onset: nil, typed: true)
    }

    private func cancelPendingFrame() {
        if awaitingImage { message = nil }
        pendingFrame?.cancel()
        pendingFrame = nil
        awaitingImage = false
    }
    private func ask(_ text: String, onset: TimeInterval?, typed: Bool, interrupted: String? = nil, allowWait: Bool = true, endOfVoice:TimeInterval? = nil, localEnd:TimeInterval? = nil) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !testing, !connecting, account.ready else { return }
        lastActive = now
        if busy { interrupt() }
        let textOnly = FollowUp.textOnly(cleaned,hasHistory:!dialogue.turns.isEmpty || interrupted != nil)
        let mode: VisionSource = live && !typed && !textOnly && selectedQuote == nil ? source : .voice
        let time = now
        restoredTopic = false
        let look = mode == .voice ? nil : LookBack.parse(cleaned)
        sight.clearLabel()
        let pictures:[Snapshot]
        if let look {
            guard inForeground, !isBackground, prefs.recentView else {
                localNotice(String(iris:"Recall is off. Turn it on before a walk. No image was sent."),
                            speech:prefs.english ? "Turn on recall first." : "要先开启回看。")
                return
            }
            pictures = sight.select(look,source:mode,onset:onset,now:time)
            guard !pictures.isEmpty else {
                localNotice(String(iris:"No earlier view is available. Nothing was sent."),
                            speech:prefs.english ? "I missed that view." : "那一刻没拍到。")
                return
            }
        } else {
            // A local transcript may arrive well after the wearer
            // turned away. Never replace the view at speech end with a newer one.
            let anchor = min(time, (localEnd ?? time) + 0.10)
            pictures = mode == .voice ? [] : video.pictures(onset:onset,now:anchor)
        }
        if mode != .voice && pictures.isEmpty {
            self.question = cleaned
            response = ""
            latency = nil
            typedTurn = false
            incomplete = true
            if allowWait && live && localEnd == nil {
                let current = session
                awaitingImage = true
                message = String(iris:"Hold your gaze for a new frame.")
                pendingFrame = Task { [weak self] in
                    for _ in 0..<35 {
                        do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
                        if self?.video.hasView == true { break }
                    }
                    guard let self, self.session == current, !Task.isCancelled, self.live else { return }
                    self.awaitingImage = false
                    self.pendingFrame = nil
                    self.ask(cleaned, onset: onset, typed: typed, interrupted: interrupted, allowWait: false, endOfVoice:endOfVoice)
                }
                return
            }
            message = String(iris:"No new frame. Your question wasn’t sent. Try again when video resumes.")
            if live { audio.say(prefs.english ? "No picture yet. Try again in a moment." : "还没看到画面，请稍后再问。") }
            return
        }
        let captured = Date()
        let quote = selectedQuote
        selectedQuote = nil
        recallJob = look != nil
        var question = Question(text: cleaned, source: mode, pictures: pictures,
                                history: dialogue.turns, now: time, concise: prefs.concise, interrupted: interrupted, english:prefs.english, historical:look != nil, selectedQuote:quote)
        if look != nil, LookBack.comparesNow(cleaned) {
            // Compare the recalled view with what is in front of the wearer now.
            question.currentView = video.pictures(onset:nil,now:time).last
        }
        requests = UUID()
        let id = requests
        sceneBadge = nil
        hasWalkingRoute = false
        firstSentence = nil
        firstAudio = nil
        speechRequestStart = nil
        estimatedSpeechEnd = endOfVoice
        self.question = cleaned
        typedTurn = typed
        incomplete = false
        response = ""
        latency = nil
        message = nil
        waiting = true
        started = started ?? Date()
        chunks = SpokenChunks()
        let readAloud = live && !typed
        let release = readAloud && mode == .glasses && prefs.stopDuringReply
        process = Task { [weak self] in
            guard let self else { return }
            do {
                if release { try await self.video.releaseDuringReply() }
                try Task.checkCancellation()
                let locationMode = self.effectiveLocation
                let scene:SceneAnswer
                if question.historical || question.selectedQuote != nil {
                    scene = SceneAnswer()
                } else {
                    scene = try await self.surroundings.resolve(cleaned,mode:locationMode,at:captured,english:question.english)
                }
                try Task.checkCancellation()
                guard self.requests == id else { return }
                if let local = scene.local {
                    self.response = local
                    self.sceneBadge = scene.badge
                    self.hasWalkingRoute = scene.badge != nil
                    self.waiting = false
                    if readAloud && self.live { self.audio.say(local) }
                    if !self.audio.speaking { self.video.resumeAfterReply() }
                    return
                }
                var enriched = question
                if scene.context?.usedLocation != true ||
                    (locationMode != .off && self.effectiveLocation == locationMode && self.surroundings.mayAttach) {
                    enriched.scene = scene.context
                }
                self.sceneBadge = self.effectiveLocation == locationMode && locationMode != .off &&
                    scene.context?.usedLocation != true ? scene.badge : nil
                if mode != .voice, !question.historical, let latest = question.pictures.last, self.now - latest.time > 7 {
                    throw AppIssue(String(iris:"The image expired while locating you. Look at the subject and ask again."))
                }
                if question.historical && (self.isBackground || !self.inForeground || !self.prefs.recentView) { throw CancellationError() }
                if readAloud { self.speechRequestStart = time }
                let text = try await self.account.answer(enriched, allowPosition: { [weak self] in
                    guard let self, self.requests == id else { return false }
                    let usable = self.effectiveLocation == locationMode && locationMode != .off && self.surroundings.mayAttach
                    self.sceneBadge = usable ? scene.badge : nil
                    return usable
                }) { [weak self] delta in
                    guard let self, self.requests == id else { return }
                    if self.latency == nil && !delta.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { self.latency = self.now - time }
                    self.response += delta
                    if readAloud && self.live {
                        let lines = self.chunks.add(delta)
                        if !lines.isEmpty && self.firstSentence == nil { self.firstSentence = self.now-time }
                        for line in lines where self.requests == id { self.audio.say(line) }
                    }
                }
                try Task.checkCancellation()
                guard self.requests == id else { return }
                self.response = text
                self.dialogue.append(Exchange(question:cleaned,answer:text,snapshot:self.live ? question.reference : nil,
                                              source:mode,typed:typed))
                self.waiting = false
                if readAloud && self.live {
                    if self.firstSentence == nil { self.firstSentence = self.now-time }
                    for line in self.chunks.add("", finish:true) { self.audio.say(line) }
                }
                if !self.audio.speaking { self.video.resumeAfterReply() }
                self.lastActive = self.now
            } catch {
                guard self.requests == id else { return }
                self.incomplete = true
                self.waiting = false
                self.audio.hush()
                defer { if !self.audio.speaking { self.video.resumeAfterReply() } }
                if !(error is CancellationError) {
                    let reason = AppIssue.readable(error)
                    if (error as? AppIssue)?.requiresPause == true || !self.account.plan {
                        self.pause(reason)
                        return
                    }
                    self.message = reason
                    if readAloud && self.live { self.audio.say(reason) }
                }
            }
        }
    }

    func interrupt(resetInput: Bool = true) {
        surroundings.cancel()
        speechRequestStart = nil
        estimatedSpeechEnd = nil
        cancelPendingFrame()
        requests = UUID()
        process?.cancel()
        process = nil
        if waiting { incomplete = true }
        waiting = false
        audio.hush()
        endProtectedAudio()
        recallJob = false
        chunks = SpokenChunks()
        if resetInput {
            resetWords()
            if live { audio.discardUtterance() }
        }
        video.resumeAfterReply()
        lastActive = now
    }

    func pause(_ reason: String? = nil, finishText: Bool = false, keepDevice:Bool = true, cue:String? = nil) {
        reader.stop()
        clearLiveTools()
        rhythm.reset()
        clearPlace()
        if testing { stopTesting(); message = reason; return }
        session = UUID()
        connection?.cancel()
        inactivity?.cancel()
        let rest = keepDevice && reason == nil && !isBackground && prefs.quickReturn &&
            source == .glasses && (live || video.standby)
        paused = live || started != nil
        connecting = false
        live = false
        editingTarget = false
        if cue == nil { audio.stop() }
        if rest { video.restGlasses() } else { video.stop() }
        if finishText && waiting && !recallJob {
            cancelPendingFrame()
            resetWords()
            chunks = SpokenChunks()
        } else { interrupt() }
        if let cue { audio.finishWithCue(cue) }
        dialogue.purgePictures()
        message = reason
    }

    func review() {
        guard account.signed else { return }
        if live || waiting || connecting { pause(finishText:true) }
        sheet = .history
    }

    func requestEnd() {
        pause()
        if dialogue.transcript.isEmpty && parked.isEmpty && !incomplete { end() }
        else { confirmEnd = true }
    }

    func end(keepDevice:Bool = true) {
        browsingAgents = false
        parked.removeAll()
        restoredTopic = false
        selectedQuote = nil
        wantsDotReplies = false
        wantsDotShare = false
        prefillDotTurn = false
        stopDotCamera()
        pause(keepDevice:keepDevice)
        resetWords()
        started = nil
        question = ""
        response = ""
        typedTurn = false
        incomplete = false
        confirmEnd = false
        latency = nil
        firstSentence = nil
        firstAudio = nil
        paused = false
        demoStep = nil
        savedSession = nil
        handoffImage = nil
        unsentHandoff = nil
        dotTask = ""
        dialogue.clear()
        message = nil
        source = video.standby ? .glasses : .voice
    }

    func saveSession(title:String) throws {
        guard !waiting else { throw AppIssue(String(iris:"Wait for this reply to finish.")) }
        let saved = Checkpoint(id:savedSession?.id ?? UUID(),title:title,dialogue:dialogue)
        try account.archive().save(saved)
        savedSession = saved
    }

    func restoreSession(_ id: UUID) throws {
        let item = try account.archive().load(id)
        end(keepDevice:false)
        apply(item,saved:item)
    }
    private func apply(_ item: Checkpoint,saved:Checkpoint?) {
        browsingAgents = false
        savedSession = saved
        dialogue = item.restore()
        question = dialogue.turns.last?.question ?? ""
        response = dialogue.turns.last?.answer ?? ""
        typedTurn = dialogue.turns.last?.typed == true
        paused = true
        sheet = nil
    }

    func deleteSession(_ id: UUID) throws {
        try account.archive().delete(id)
        if savedSession?.id == id { savedSession = nil }
        for i in parked.indices where parked[i].saved?.id == id { parked[i].saved = nil }
    }

    /// Calling never constructs a handoff, grabs a still or sends the preceding turn.
    /// An accepted URL only tells us that Shortcuts opened.
    func requestDotCall() {
        guard !openingDot, !testing, !isDemo, !isBackground, !video.link.withheld, dotCamera == nil else { return }
        reader.stop()
        if live || connecting || waiting || audio.speaking { pause(keepDevice:false) }
        video.disconnectStandby()
        discardHandoff()
        guard prefs.dotConfigured, let url = DotLink.run(prefs.dotShortcut) else {
            sheet = .dot
            return
        }
        openingDot = true
        let token = UUID()
        dotLaunchID = token
        Task { [weak self] in
            guard let self, self.dotLaunchID == token, !self.isBackground else {
                self?.openingDot = false
                return
            }
            let accepted = await self.dotLauncher(url)
            guard self.dotLaunchID == token else { return }
            if !accepted {
                self.openingDot = false
                self.dotError = String(iris:"Couldn’t open Shortcuts. Check the app and shortcut name.")
                if self.sheet == nil { self.sheet = .dot }
                return
            }
            try? await Task.sleep(for:.seconds(1))
            if self.dotLaunchID == token { self.openingDot = false }
        }
    }
    func dotSetupSaved() { dotError = nil }
    /// Starting from the directory never implies permission to reuse the
    /// paused GPT turn. Only an explicit chat handoff pre-fills that text.
    func newDotTask() {
        guard !live, !waiting, !connecting, !isBackground, !testing, !isDemo, !openingDot,
              !video.link.withheld, sheet == nil else { return }
        reader.stop()
        video.disconnectStandby()
        discardHandoff()
        wantsDotShare = true
        sheet = .dot
    }
    func openDot(task:String = "", fromVoice:Bool = false) {
        guard !isBackground, !testing, !isDemo, !openingDot, !video.link.withheld else { return }
        reader.stop()
        wantsDotReplies = false
        prefillDotTurn = true
        dotTask = account.signed ? task : ""
        let image = account.signed && live && source != .voice && video.hasView ? video.currentStill() : nil
        unsentHandoff = !account.signed ? nil : !partial.isEmpty ? partial : awaitingImage ? question : nil
        let cue = prefs.english ? "Draft ready. Review it on your phone before sending." : "草稿已备好，请在手机上确认发送。"
        if live || connecting || waiting { pause(keepDevice:false, cue:fromVoice ? cue : nil) }
        video.disconnectStandby()
        handoffImage = image
        wantsDotShare = true
        dotError = nil
        sheet = .dot
    }

    // Single local still for iOS sharing. It never creates a GPT request,
    // opens a microphone or writes to the photo library.
    func beginDotCamera(_ mode: VisionSource) {
        guard !isBackground, sheet == .dot || sheet == .settings, mode != .voice,
              dotCamera == nil, !connecting, !testing, !live, !waiting, !isDemo else { return }
        video.disconnectStandby()
        dotError = nil
        handoffImage = nil
        dotCamera = mode
        dotID = UUID()
        let ticket = dotID
        dotJob = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.video.requestAccess(mode)
                try Task.checkCancellation()
                guard ticket == self.dotID, !self.isBackground else { return }
                try self.video.start(mode)
                if mode == .glasses { try await self.video.awaitGlassesFrame() }
                try await Task.sleep(for:.seconds(45))
                guard ticket == self.dotID else { return }
                self.stopDotCamera(error:String(iris:"Preview timed out. No image selected."))
            } catch {
                guard ticket == self.dotID, !Task.isCancelled else { return }
                self.stopDotCamera(error:AppIssue.readable(error))
            }
        }
    }
    @discardableResult func takeDotPicture() -> Bool {
        guard let dotCamera, dotCamera == video.running, !isBackground, video.hasView,
              let image = video.currentStill() else { return false }
        handoffImage = image
        stopDotCamera()
        return true
    }
    func stopDotCamera(error:String? = nil) {
        guard dotCamera != nil else { return }
        dotID = UUID()
        dotJob?.cancel()
        dotJob = nil
        dotCamera = nil
        video.stop()
        dotError = error
    }
    func removeHandoffImage() { handoffImage = nil }
    func discardHandoff() {
        audio.cancelCue()
        stopDotCamera()
        wantsDotShare = false
        prefillDotTurn = false
        wantsDotReplies = false
        handoffImage = nil
        unsentHandoff = nil
        dotTask = ""
        dotError = nil
    }

    /// A Live call takes the microphone, speaker and camera. Park the
    /// ordinary chat first; its saved conversation stays intact.
    func yieldToLive() {
        if live || connecting || waiting || testing { pause(keepDevice:false) }
        reader.stop()
        audio.stop()
        video.disconnectStandby()
    }

    /// A Dot request heard during Live. Reviewed on the phone, never sent by voice.
    func queueDotFromLive(_ task:String) {
        if isBackground || !inForeground { lockedDotTask = task }
        else if sheet == nil || sheet == .liveCall { sheet = nil; openDot(task:task) }
        else { lockedDotTask = task }
    }

    func background(_ background: Bool) {
        isBackground = background
        foregroundChanged(!background)
        if background { audio.cancelCue(); selectedQuote = nil }
        guard background else {
            refreshLocation(active:true)
            if let task = lockedDotTask, sheet == nil {
                lockedDotTask = nil
                openDot(task:task, fromVoice:true)
            }
            return
        }
        video.disconnectStandby()
        clearPlace()
        stopDotCamera(error:String(iris:"Camera stopped when you left Iris. Open it again to retake the photo."))
        if video.link.withheld || (connecting && video.running == .glasses) {
            pause(String(iris:"Glasses disconnected. Reconnect when Iris is in the foreground."))
        }
        if audio.inputChoice != .system && (live || connecting || testing) {
            pause(String(iris:"The downloaded recognizer paused when you left Iris."))
        }
        if prefs.usesSerena && (live || audio.preparingSerena || (testing && !connecting)) {
            pause(String(iris:"Serena needs the GPU. Speech paused when you left Iris."))
        }
        if prefs.usesSerena { SerenaWorker.shared.unload() }
        if testing && !connecting { stopTesting() }
        if live && (!prefs.pocket || source == .phone) {
            pause(source == .phone ? String(iris:"Phone camera paused in the background.") : String(iris:"Paused when you left Iris. Turn on Continue when locked to stay connected."))
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func showFramingFixture(_ mode:VisionSource) {
        guard account.chosen?.slug == "gpt-sim" else { return }
        source = mode
        video.fixtureFrame(mode)
        live = true
        question = String(iris:"Can this fly?")
        response = String(iris:"It looks like a bee garden ornament on a stake.")
        dialogue.append(Exchange(question:question,answer:response,source:mode))
    }
    #endif
    func demo() {
        end()
        demoStep = 0
    }

    func advanceDemo() {
        guard let step = demoStep else { return }
        let items = [
            (String(iris:"What do you see?"), String(iris:"Two intersecting circles. A rust-coloured dot sits at the centre of the left one.")),
            (String(iris:"What changed?"), String(iris:"The circles stayed put. The dot moved from the left centre to the right.")),
            (String(iris:"Just the direction."), String(iris:"Right."))
        ]
        guard items.indices.contains(step) else { end(); return }
        let item = items[step]
        demoStep = step + 1
        question = item.0
        response = item.1
        dialogue.append(Exchange(question: question, answer: response, source: .glasses))
    }
}

struct ParkedTopic:Identifiable {
    let id = UUID()
    let record:Checkpoint
    var saved:Checkpoint?
    var unsaved:Bool { record.lines != saved?.lines }
}

// Topic and capture lifetimes are independent. Keep the current audio device,
// DAT stream and foreground connection; carry only completed, text-only turns.
extension ConversationSession {
    var canChangeTopic:Bool { !connecting && !testing && !isDemo && account.signed && !video.link.withheld }
    var lastReply:String? { dialogue.turns.last?.answer }
    var suitableForCue:Bool {
        live && !busy && !editingTarget && !connecting && !testing && inForeground && !isBackground &&
        sheet == nil && partial.isEmpty && !video.link.withheld && !awaitingImage &&
        (rhythm.lastSpeech.map { now-$0 > 0.45 } ?? true)
    }
    func perform(_ command:WearCommand) {
        guard canChangeTopic, !isBackground, inForeground else { return }
        rhythm.reset()
        switch command {
        case .newTopic: switchTopic()
        case .previousTopic:
            if let old = parked.last { switchTopic(to:old.id) }
            else { localNotice(String(iris:"No earlier topic in this chat."),speech:prefs.english ? "No previous topic." : "还没有上一个话题。") }
        case .replay: replay()
        case .readReply:
            if inbox.hasTask && inbox.reply.isEmpty {
                if inbox.knownRequest && !inbox.running && !inbox.isFinal { inbox.refresh() }
                localNotice(inbox.status ?? "",speech:prefs.english ? "No reply yet." : "还没有收到回复。")
            } else if live && !inbox.reply.isEmpty && audio.isHeadset {
                readDotWhileLive(inbox.reply)
            } else { openReplies() }
        case .recall(let on):
            guard source != .voice else { message = String(iris:"Select the phone or glasses camera first."); return }
            prefs.recentView = on
            sight.resetMemory()
            if !on && recallJob && waiting { interrupt() }
            localNotice(on ? String(iris:"Recall on · Up to 30 seconds on this iPhone.") :
                String(iris:"Recall off. Older views cleared."),speech:prefs.english ? (on ? "Recall on." : "Recall off.") :
                            (on ? "已开启回看。" : "已关闭回看。"))
        case .find(let target):
            guard live,source != .voice,video.hasView else {
                localNotice(String(iris:"Start a camera view before looking for text."),speech:prefs.english ? "Start a camera view first." : "请先打开取景。")
                return
            }
            message = nil
            sight.begin(target:target,source:source)
            if !busy { protectedCue(prefs.english ? "I’ll watch for "+target+"." : "好，我来找"+target+"。") }
        case .stopFinding:
            sight.cancel()
            cancelHints()
            localNotice(String(iris:"Search stopped."),speech:prefs.english ? "Search stopped." : "不找了。")
        }
    }

    func switchTopic(to id:UUID? = nil) {
        guard canChangeTopic, inForeground else { return }
        if id == nil && dialogue.transcript.isEmpty && !incomplete && !waiting && question.isEmpty &&
            !live && selectedQuote == nil { return }
        let selected = id.flatMap { key in parked.first { $0.id == key } }
        if id != nil && selected == nil { return }
        if selected == nil, !dialogue.transcript.isEmpty, parked.count >= 12 {
            message = String(iris:"Twelve temporary topics are open. Save what you need before ending this chat.")
            return
        }
        reader.stop()
        browsingAgents = false
        interrupt()
        clearLiveTools()
        clearPlace()
        rhythm.reset()
        discardHandoff()
        selectedQuote = nil
        if live && source != .voice { video.clearTopicFrames() }
        if let id { parked.removeAll { $0.id == id } }
        if !dialogue.transcript.isEmpty {
            let record = Checkpoint(id:savedSession?.id ?? UUID(),title:savedSession?.title ?? "",dialogue:dialogue)
            parked.append(ParkedTopic(record:record,saved:savedSession))
        }
        dialogue = selected?.record.restore() ?? Dialogue()
        savedSession = selected?.saved
        question = dialogue.turns.last?.question ?? ""
        response = dialogue.turns.last?.answer ?? ""
        typedTurn = dialogue.turns.last?.typed == true
        incomplete = false
        confirmEnd = false
        latency = nil
        firstSentence = nil
        firstAudio = nil
        if sheet == .history { sheet = nil }
        restoredTopic = selected != nil
        message = selected == nil ? String(iris:"New topic · Say “previous topic” to go back.") : nil
        if live {
            refreshLocation(active:true)
            // This acknowledgement can itself be interrupted. Do not close
            // the mic just as the wearer starts asking the next question.
            if audio.active {
                audio.say(selected == nil ? (prefs.english ? "Go ahead." : "好，你说。") :
                    (prefs.english ? "We’re back." : "回来了。"))
            }
        }
    }

    /// This is only called by the explicit Save all action when leaving an account.
    func saveBeforeLeaving() throws {
        guard !waiting else { throw AppIssue(String(iris:"Wait for this reply to finish.")) }
        if unsavedCurrent { try saveSession(title:savedSession?.title ?? "") }
        for index in parked.indices where parked[index].unsaved {
            let snapshot = parked[index].record
            try account.archive().save(snapshot)
            parked[index].saved = snapshot
        }
    }

    func replay(allowSpeaker:Bool = false) {
        guard let text = lastReply, !text.isEmpty else {
            localNotice(String(iris:"No complete answer in this topic."),speech:prefs.english ? "No answer to replay." : "这个话题还没有完整回答。")
            return
        }
        if live {
            interrupt()
            speakParts(text)
        } else if !busy && !testing && !connecting {
            reader.read(text,prefs:prefs,allowSpeaker:allowSpeaker)
        }
    }
    func importFromShortcut(_ text:String) {
        guard inForeground,!isBackground,!isDemo,!testing,!account.welcome,
              !live,!waiting,!connecting,!video.link.withheld,sheet == nil,
              !inbox.hasTask, inbox.reply.isEmpty, !inbox.running else {
            message = String(iris:"Finish the current activity before importing more text.")
            return
        }
        inbox.importText(text)
        if !inbox.reply.isEmpty { openReplies() }
    }

    func openReplies() {
        guard !isBackground, !testing, !isDemo, !video.link.withheld else { return }
        reader.stop()
        if live || connecting || waiting { pause(keepDevice:false) }
        video.disconnectStandby()
        discardHandoff()
        wantsDotReplies = true
        inbox.acknowledge()
        sheet = .dot
    }
    func attachReply() {
        guard account.ready, !inbox.reply.isEmpty, inbox.reply.count <= 8000 else { return }
        reader.stop()
        selectedQuote = inbox.reply
        inbox.acknowledge()
        sheet = nil
    }
    func removeQuote() { selectedQuote = nil }
    func readDotWhileLive(_ text:String) {
        guard live, audio.isHeadset, !text.isEmpty, inForeground, !isBackground, !video.link.withheld else { return }
        interrupt()
        inbox.acknowledge()
        quotePlayback = true
        resetWords()
        speakParts(text)
    }
    private func speakParts(_ text:String) {
        var segmenter = SpokenChunks()
        let parts = segmenter.add(text,finish:true)
        if parts.isEmpty { endProtectedAudio(); return }
        for line in parts.prefix(40) { audio.say(line) }
        if parts.count>40 { message = String(iris:"Long reply. Read the rest on your phone.") }
    }

    private func endProtectedAudio() {
        guard quotePlayback || cueInProgress else { return }
        quotePlayback = false
        cueInProgress = false
        if live && !video.link.withheld && !editingTarget {
            if audio.canInterrupt { audio.discardUtterance() }
            audio.holdDictation(false)
        }
    }
    private func protectedCue(_ text:String) {
        guard live, !editingTarget, audio.active, !busy, partial.isEmpty, !video.link.withheld, inForeground else { return }
        cueInProgress = true
        audio.holdDictation(true)
        audio.say(text)
    }
    private func queueHint(_ line:String) {
        cancelHints()
        let tag = hintID
        playingHint = Task { [weak self] in
            for _ in 0..<12 {
                guard let self, self.hintID == tag, self.live, self.inForeground, self.source != .voice else { return }
                if self.suitableForCue { self.protectedCue(line); return }
                do { try await Task.sleep(for:.milliseconds(210)) } catch { return }
            }
        }
    }
    private func localNotice(_ label:String, speech:String) {
        message = label
        protectedCue(speech)
    }
    private func cancelHints() {
        hintID = UUID()
        playingHint?.cancel()
        playingHint = nil
    }
    private func clearLiveTools() {
        cancelHints()
        sight.clear()
    }
    func foregroundChanged(_ active:Bool) {
        inForeground = active
        inbox.setForeground(active)
        if !active {
            reader.stop()
            if waiting && recallJob { interrupt() }
            if quotePlayback || cueInProgress { interrupt() }
            clearLiveTools()
            if live && source != .voice { video.clearTopicFrames() }
            dialogue.purgePictures()
        }
    }
}
