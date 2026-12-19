import Foundation

/// Meter samples contain no audio. Transcript-only timing remains the fallback
/// when the headset applies heavy noise suppression or no activity was measured.
struct TurnTiming {
    private var energy:[Float] = []
    private var rising = 0
    private(set) var lastSpeech:TimeInterval?
    private var lastMeter:TimeInterval?
    mutating func reset() { self = Self() }
    mutating func observe(_ level:Float, at time:TimeInterval) {
        guard level.isFinite, time.isFinite, (0...1).contains(level) else { return }
        if let lastMeter, time-lastMeter > 0.45 { rising = 0 }
        lastMeter = time
        energy.append(level)
        if energy.count > 40 { energy.removeFirst() }
        let baseline = energy.count >= 8 ? energy.sorted()[energy.count/6] : 0.06
        if level >= max(0.18,baseline+0.11) {
            rising += 1
            if rising >= 2 { lastSpeech = time }
        } else { rising = 0 }
    }

    static func shortQuestion(_ text:String) -> Bool {
        let value = SpeechGate.normalized(text)
        guard (2...48).contains(value.count), !SpokenText.hasContinuation(text),
              !["交给","呼叫","askmydot","callmydot","提醒","whenyousee","watchfor"].contains(where:value.contains)
        else { return false }
        if let last = text.last, "?？".contains(last) { return true }
        return ["多少钱","什么","什么东西","在哪","在哪儿","几号","几点","几点了","对吗","多少","哪个","多远","可以吗",
                "whatsthis","whatisthis","howmuchisit","whattimeisit","whichone","whereami","whatdoesthatsay"]
            .contains(where:value.hasSuffix)
    }

    /// Seconds to the next check. Re-evaluate after each short silence so
    /// continued speech can veto a stale partial without restarting capture.
    func wait(text:String, since changed:TimeInterval, now:TimeInterval, delay:Double) -> Double {
        let elapsed = max(0,now-changed)
        let continuation = SpokenText.hasContinuation(text)
        let nominal = delay + (continuation ? 0.6 : 0)
        guard let lastSpeech, let lastMeter, now-lastMeter < 0.4, lastSpeech >= changed-0.65 else {
            return max(0, nominal-elapsed)
        }
        let quiet = now-lastSpeech
        if quiet < 0.26 && elapsed < nominal+1.6 { return 0.12 }
        if abs(delay-0.95)<0.001, !continuation, Self.shortQuestion(text) {
            let settle = max(0.30-elapsed,0.44-quiet)
            if settle <= 0 { return 0 }
            return min(settle,0.16)
        }
        return max(0,nominal-elapsed)
    }
}

struct SpeechStats {
    private(set) var starts:[Double] = []
    mutating func record(_ seconds:Double) {
        guard seconds.isFinite, (0...90).contains(seconds) else { return }
        starts.append(seconds)
        if starts.count > 20 { starts.removeFirst() }
    }
    func percentile(_ fraction:Double) -> Double? {
        guard !starts.isEmpty, (0...1).contains(fraction) else { return nil }
        return starts.sorted()[max(0,Int((Double(starts.count)*fraction).rounded(.up))-1)]
    }
}
