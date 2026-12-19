import AVFAudio
import Combine
import Foundation

/// Output only. In particular, reading a returned Dot message must never
/// activate the conversation engine, record speech, or execute voice commands.
@MainActor final class LocalReader:NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var reading = false
    @Published private(set) var issue:String?
    @Published private(set) var needsSpeakerConsent = false
    private let audio = AVAudioSession.sharedInstance()
    private let system = AVSpeechSynthesizer()
    private var engine:AVAudioEngine?
    private var voice:SerenaPlayback?
    private var token = UUID()
    private var ticket:SpeechTicket?
    private var preparing:Task<Void,Never>?
    private var observers:[NSObjectProtocol] = []
    private var activeRoute:String?
    private var lastUtterance:ObjectIdentifier?
    private var configured = false
    private(set) var playingText = ""
    override init() {
        super.init()
        system.delegate = self
        system.usesApplicationAudioSession = true
    }
    static func allowed(_ route:AVAudioSession.Port, allowSpeaker:Bool) -> Bool {
        [.bluetoothA2DP,.bluetoothLE,.bluetoothHFP,.headphones].contains(route) ||
            (allowSpeaker && [.builtInSpeaker,.builtInReceiver].contains(route))
    }

    func read(_ text:String, prefs:Preferences, allowSpeaker:Bool = false) {
        stop()
        let plain = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !plain.isEmpty else { return }
        let key = token
        do {
            try audio.setCategory(.playback,mode:.spokenAudio)
            try audio.setActive(true)
            configured = true
            guard let output = audio.currentRoute.outputs.first,
                  Self.allowed(output.portType,allowSpeaker:allowSpeaker) else {
                stop()
                needsSpeakerConsent = true
                return
            }
            activeRoute = output.uid
            reading = true
            playingText = plain
            for name in [AVAudioSession.routeChangeNotification,AVAudioSession.interruptionNotification] {
                let observer = NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
                    let routeChanged = note.name == AVAudioSession.routeChangeNotification
                    Task { @MainActor in
                        guard let self, self.token == key, self.reading else { return }
                        if !routeChanged || !self.sameOutput { self.stop() }
                    }
                }
                observers.append(observer)
            }
            var splitter = SpokenChunks()
            let parts = splitter.add(plain,finish:true)
            guard !parts.isEmpty else { stop(); return }
            if prefs.usesSerena {
                let order = SpeechTicket()
                ticket = order
                let speed = prefs.speed
                preparing = Task { [weak self] in
                    do {
                        try await SerenaWorker.shared.prepare(ticket:order)
                        guard let self, self.token == key, !Task.isCancelled else { return }
                        guard self.sameOutput else { self.stop(); return }
                        let engine = AVAudioEngine()
                        let output = try SerenaOutput(engine:engine,speed:speed)
                        self.engine = engine
                        engine.prepare()
                        try engine.start()
                        let player = SerenaPlayback(play:{ [weak self] buffer,finish in
                            guard let self, self.token == key, self.sameOutput else { return false }
                            return output.schedule(buffer,completion:finish)
                        },reset:{output.reset()})
                        player.onEnd = { [weak self] in
                            guard let self,self.token == key else { return }
                            self.stop()
                        }
                        player.onError = { [weak self] text in
                            guard let self,self.token == key else { return }
                            self.stop()
                            self.issue = text
                        }
                        self.voice = player
                        for line in parts where self.token == key { player.speak(line) }
                    } catch {
                        guard let self, self.token == key else { return }
                        self.stop()
                        self.issue = (error as? SerenaFailure)?.explanation ?? String(iris:"Playback unavailable.")
                    }
                }
            } else {
                for part in parts {
                    let unit = AVSpeechUtterance(string:part)
                    let picked = prefs.voice.isEmpty ? nil : AVSpeechSynthesisVoice(identifier:prefs.voice)
                    unit.voice = picked?.language == prefs.language ? picked : AVSpeechSynthesisVoice(language:prefs.language)
                    unit.rate = prefs.speed.systemRate
                    lastUtterance = ObjectIdentifier(unit)
                    system.speak(unit)
                }
            }
        } catch {
            stop()
            issue = String(iris:"Playback unavailable.")
        }
    }

    private var sameOutput:Bool {
        activeRoute != nil && activeRoute == audio.currentRoute.outputs.first?.uid
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        token = UUID()
        preparing?.cancel()
        preparing = nil
        ticket?.cancel()
        ticket = nil
        lastUtterance = nil
        if system.isSpeaking { system.stopSpeaking(at:.immediate) }
        voice?.stop()
        voice = nil
        engine?.stop()
        engine = nil
        reading = false
        playingText = ""
        issue = nil
        needsSpeakerConsent = false
        activeRoute = nil
        if configured { try? audio.setActive(false,options:.notifyOthersOnDeactivation) }
        configured = false
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in if self.lastUtterance == id { self.stop() } }
    }
}
