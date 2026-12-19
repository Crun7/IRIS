import Foundation

/// Recall is an explicit visual question. Ordinary follow-ups and comparisons
/// still use the live window; a missed historical view cannot become a live one.
enum LookBack: Equatable {
    case seconds(Int), previousScene
    static func parse(_ words:String) -> LookBack? {
        let value = words.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let normalized = SpeechGate.normalized(value)
        if ["和刚才比","跟刚才比","刚才你说","刚才说的","刚才问","你刚才","比刚才","刚才相比","刚才的回答","刚才的话题","秒前说","秒前问","秒前的回答","秒前你说","秒前我说","secondsagoyousaid","whatdidyousay","whatdidweask",
            "comparedto","comparedwith","whatyousaid","whatdidisay","whatdidyoujustsay"].contains(where:normalized.contains) { return nil }
        if ["别回看","不要回看","不用回看","dontlookback","withoutrecall"].contains(where:normalized.contains) { return nil }
        let pattern = #"(?:([0-9]{1,5}|[一二两三四五六七八九十]{1,3})\s*秒钟?前|\b([0-9]{1,5}|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty)\s+seconds?\s+ago\b)"#
        if let regex = try? NSRegularExpression(pattern:pattern),
           let result = regex.firstMatch(in:value,range:NSRange(value.startIndex...,in:value)),
           let selection = Range(result.range(at:1),in:value) ?? Range(result.range(at:2),in:value) {
            let amount = String(value[selection])
            let numbers = ["one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"fifteen":15,"twenty":20,"thirty":30]
            return .seconds(Int(amount) ?? numbers[amount] ?? chineseNumber(amount) ?? 31)
        }
        let explicit = ["刚才那","刚刚那","刚才路过","刚刚路过","刚路过","刚才经过","刚才看到","刚看到的","刚才那个","刚才的画面",
                        "刚才的店","刚才的牌","刚才的招牌","刚才看见","回看刚才","刚才我看到","刚走过","刚才那个是什么",
                        "lookbackat","whatdidijustsee","whatwasthat","wejustpassed","ijustpassed","justwalkedpast","fromafewsecondsago"]
        return explicit.contains(where:normalized.contains) ? .previousScene : nil
    }

    /// "刚才那块牌子跟眼前这个有什么区别" needs the earlier view and the current one.
    static func comparesNow(_ words:String) -> Bool {
        let value = SpeechGate.normalized(words)
        if ["区别","不同","不一样","一样吗","一样不","差别","差异","对比","比较","相比","比一下","哪个更","哪家更","变了","有变化"].contains(where:value.contains) { return true }
        if value.range(of:#"(?:跟|和|与|比)(?:眼前|现在|这个|这家|这块|这边|这里|这张|这条|这座)"#,options:.regularExpression) != nil { return true }
        let english = words.lowercased()
        return english.range(of:#"\b(?:differen(?:t|ce)|compare[ds]?|comparison|same as|changed|versus|vs\.?)\b"#,options:.regularExpression) != nil
    }

    private static func chineseNumber(_ value:String) -> Int? {
        let digits = ["零","一","二","三","四","五","六","七","八","九"]
        let word = value.replacingOccurrences(of:"两",with:"二")
        if let n = digits.firstIndex(of:word) { return n }
        let parts = word.components(separatedBy:"十")
        guard parts.count == 2, let tens = parts[0].isEmpty ? 1 : digits.firstIndex(of:parts[0]),
              let ones = parts[1].isEmpty ? 0 : digits.firstIndex(of:parts[1]) else { return nil }
        return tens*10+ones
    }
}

/// A small luminance map is used only to rank already time-sampled frames.
/// It never decides whether to keep or discard a user's new visual question.
struct ViewSignature: Sendable {
    let luma:[UInt8]
    func distance(to other:Self) -> Double {
        guard !luma.isEmpty, luma.count == other.luma.count else { return 0 }
        let total = zip(luma,other.luma).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }
        return Double(total) / Double(luma.count*255)
    }
}

struct RecentView {
    private struct Candidate {
        let frame:Snapshot
        let signature:ViewSignature
    }
    private var items:[Candidate] = []
    private(set) var bytes = 0
    static let byteLimit = 12 * 1024 * 1024
    var count:Int { items.count }
    mutating func clear() { items.removeAll(); bytes = 0 }
    mutating func trim(at time:TimeInterval) {
        while let first = items.first, time-first.frame.time > 30 || items.count>40 || bytes>Self.byteLimit {
            bytes -= first.frame.jpeg.count
            items.removeFirst()
        }
    }
    mutating func insert(_ frame:Snapshot, signature:ViewSignature) {
        guard frame.time.isFinite, frame.source != .voice, (1...1_500_000).contains(frame.jpeg.count) else { return }
        if items.last?.frame.source != frame.source { clear() }
        if let last = items.last, frame.time-last.frame.time < 0.76 { return }
        items.append(Candidate(frame:frame,signature:signature))
        bytes += frame.jpeg.count
        trim(at:frame.time)
    }
    func select(_ query:LookBack, source:VisionSource, onset:TimeInterval, now:TimeInterval) -> [Snapshot] {
        guard source != .voice, onset <= now, now-onset < 30 else { return [] }
        let eligible = items.filter { $0.frame.source == source && (0...30).contains(now-$0.frame.time) }
        switch query {
        case .seconds(let n):
            guard (1...30).contains(n) else { return [] }
            let time = onset-Double(n)
            let near = eligible.filter { $0.frame.time <= onset-0.5 && abs($0.frame.time-time)<=1.1 }
            return near.min { abs($0.frame.time-time)<abs($1.frame.time-time) }.map { [$0.frame] } ?? []
        case .previousScene:
            let pool = eligible.reversed().filter { (1.45...23).contains(onset-$0.frame.time) }
            guard !pool.isEmpty, let latest=eligible.last else { return [] }
            // Prefer the last visibly different scene. A second, time-based
            // sample covers a small moving subject on an unchanged background.
            let first = pool.first { $0.signature.distance(to:latest.signature) >= 0.115 } ?? pool[0]
            var result = [first.frame]
            if let other = pool.first(where:{ $0.frame.time <= first.frame.time-2.2 &&
                                             $0.frame.jpeg != first.frame.jpeg &&
                                             first.frame.time-$0.frame.time<6 }) {
                result.insert(other.frame,at:0)
            }
            return result
        }
    }
}
