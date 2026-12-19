import Foundation

/// Models are pinned separately from the runtime. Only exact artifacts can be
/// loaded. Downloading is an explicit Settings action, never a side effect of a call.
struct RecognitionAsset:Equatable, Sendable {
    let file:String
    let bytes:Int64
    let sha256:String
    let url:URL

    static let detector = RecognitionAsset(file:"ggml-silero-v6.2.0.bin",bytes:885098,
        sha256:"2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
        url:URL(string:"https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin?download=true")!)
    static let base = RecognitionAsset(file:"ggml-base-q5_1.bin",bytes:59707625,
        sha256:"422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898",
        url:URL(string:"https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base-q5_1.bin?download=true")!)
    static let small = RecognitionAsset(file:"ggml-small-q5_1.bin",bytes:190085487,
        sha256:"ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",
        url:URL(string:"https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin?download=true")!)
}

enum RecognitionLanguage:String,CaseIterable,Sendable {
    case mandarin, cantonese, english
    init(_ locale:String) {
        if locale.hasPrefix("en") { self = .english }
        else if locale == "zh-HK" || locale.hasPrefix("yue") { self = .cantonese }
        else { self = .mandarin }
    }
    var key:String { "iris.recognition." + rawValue }
    var alternatives:[RecognitionChoice] {
        switch self {
        case .mandarin: [.senseVoice,.paraformer]
        case .cantonese: [.senseVoice]
        case .english: [.parakeet]
        }
    }
    var options:[RecognitionChoice] { [.system] + alternatives + [.base,.small] }
}

enum RecognitionChoice:String, CaseIterable, Sendable {
    case system, senseVoice, paraformer, parakeet, base, small
    var asset:RecognitionAsset? {
        switch self {
        case .base: .base
        case .small: .small
        default: nil
        }
    }
    var label:String {
        switch self {
        case .system: String(iris:"Apple · On device")
        case .senseVoice: "SenseVoice"
        case .paraformer: "Paraformer"
        case .parakeet: "Parakeet TDT v3"
        case .base: "Whisper Base"
        case .small: "Whisper Small"
        }
    }
    var assets:[RecognitionAsset] {
        switch self {
        case .system: []
        case .senseVoice: [.detector] + RecognitionAsset.senseVoice
        case .paraformer: [.detector] + RecognitionAsset.paraformer
        case .parakeet: [.detector] + RecognitionAsset.parakeet
        case .base: [.detector,.base]
        case .small: [.detector,.small]
        }
    }
    static func read(_ defaults:UserDefaults,language:String = "zh-CN") -> Self {
        let group = RecognitionLanguage(language)
        guard let value = defaults.string(forKey:group.key),
              let choice = Self(rawValue:value), group.options.contains(choice) else { return .system }
        return choice
    }
}

/// Streaming endpoint detection uses Silero probabilities for non-overlapping
/// 32 ms windows. All raw PCM belongs to one live utterance and never hits disk.
struct SpeechSegmenter {
    static let frame = 512
    static let hz = 16_000
    static let maxFrames = 750
    static let seconds:Double = Double(frame)/Double(hz)
    struct Clip {
        let samples:[Float]
        let start:TimeInterval
        let end:TimeInterval
    }
    enum Event {
        case started(TimeInterval)
        case clip(Clip)
        case tooLong
        case dropped
    }
    private var lead = [[Float]]()
    private var audio = [Float]()
    private var voiced = 0
    private var silence = 0
    private var streak = 0
    private var start:TimeInterval?
    private var end:TimeInterval = 0
    private var discarding = false
    private let finishFrames:Int

    init(delay:Double) {
        // Use the system's original manual setting when explicitly changed.
        let seconds = abs(delay-0.95)<0.001 ? 0.54 : max(0.45,min(2.05,delay))
        finishFrames = Int(ceil(seconds/Self.seconds))
    }
    mutating func receive(_ buffer:[Float],probability:Float,at time:TimeInterval) -> Event? {
        guard buffer.count == Self.frame, probability.isFinite, time.isFinite else { return nil }
        let speech = probability >= (start == nil ? 0.55:0.34)
        if discarding {
            silence = speech ? 0 : silence+1
            if silence>=finishFrames { discarding = false; silence = 0 }
            return nil
        }
        guard let begin = start else {
            lead.append(buffer)
            if lead.count>11 { lead.removeFirst() }
            streak = speech ? streak+1 : 0
            guard streak>=3 else { return nil }
            start = time - Double(streak)*Self.seconds
            end = time
            voiced = streak
            audio = lead.flatMap { $0 }
            lead.removeAll(keepingCapacity:true)
            return .started(start ?? time)
        }
        audio.append(contentsOf:buffer)
        if speech { end = time; silence = 0; voiced += 1 }
        else { silence += 1 }
        guard audio.count < Self.maxFrames * Self.frame else {
            reset()
            discarding = true
            return .tooLong
        }
        guard silence>=finishFrames else { return nil }
        defer { reset() }
        guard voiced>=5 else { return .dropped }
        return .clip(Clip(samples:audio,start:begin,end:end))
    }

    private mutating func reset() {
        start = nil
        lead.removeAll()
        audio = []
        streak = 0
        silence = 0
        voiced = 0
    }
}
