import Foundation

enum ReplyEvent: Equatable {
    case text(String), complete, skip
}
struct ReplyStream {
    private(set) var complete = false
    private(set) var text = ""
    private let limit = 24_000
    mutating func line(_ raw: String) throws -> ReplyEvent {
        guard raw.hasPrefix("data:"), !complete else { return .skip }
        let value = raw.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != "[DONE]" else { return .skip }
        guard let body = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              let type = body["type"] as? String else { throw AppIssue(String(iris:"Unexpected reply format. Try again.")) }
        switch type {
        case "response.output_text.delta", "response.refusal.delta":
            guard let delta = body["delta"] as? String, !delta.isEmpty else { return .skip }
            guard text.utf8.count + delta.utf8.count <= limit else { throw AppIssue(String(iris:"Reply too long. Ask for a shorter answer.")) }
            text += delta
            return .text(delta)
        case "response.output_text.done", "response.refusal.done":
            guard let final = body[type == "response.refusal.done" ? "refusal" : "text"] as? String else { return .skip }
            return try appendFinal(final)
        case "response.completed":
            let response = body["response"] as? [String:Any]
            if let status = response?["status"] as? String, status != "completed" {
                throw AppIssue(String(iris:"Incomplete reply. Please try again."))
            }
            let extra = try appendFinal(Self.completedText(response))
            complete = true
            return extra == .skip ? .complete : extra
        case "response.failed", "response.incomplete", "error":
            let response = body["response"] as? [String: Any]
            let issue = (response?["error"] ?? body["error"]) as? [String: Any]
            if let code = (issue?["code"] ?? body["code"]) as? String { throw AppIssue.http(0, code: code) }
            throw AppIssue(String(iris:"Incomplete reply. Please try again."))
        default: return .skip
        }
    }
    // Adapted from OpenPlanCore PlanSSE.swift, eb714c3b, lines 177–211.
    // Copyright (c) 2026 OpenPlanCore contributors. MIT notice in Resources/OpenPlanCore-LICENSE.txt.
    // Only emit a suffix. Replaying an authoritative final response would repeat speech.
    private mutating func appendFinal(_ final:String) throws -> ReplyEvent {
        guard !final.isEmpty else { return .skip }
        guard final.utf8.count <= limit else { throw AppIssue(String(iris:"Reply too long. Ask for a shorter answer.")) }
        guard final.hasPrefix(text), final != text else { return .skip }
        let extra = String(final.dropFirst(text.count))
        text = final
        return .text(extra)
    }
    private static func completedText(_ response:[String:Any]?) -> String {
        guard let outputs = response?["output"] as? [[String:Any]] else { return "" }
        let texts = outputs.flatMap { output -> [String] in
            guard output["type"] as? String == "message",
                  (output["role"] as? String ?? "assistant") == "assistant",
                  let parts = output["content"] as? [[String: Any]] else { return [] }
            return parts.compactMap { part in
                if part["type"] as? String == "refusal" { return part["refusal"] as? String }
                guard part["type"] as? String == "output_text" else { return nil }
                return part["text"] as? String
            }
        }
        return texts.joined(separator:"\n")
    }
    func result() throws -> String {
        guard complete else { throw AppIssue(String(iris:"Reply interrupted. Try again.")) }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw AppIssue(String(iris:"No text received. Try asking another way.")) }
        return answer
    }
}

struct SpokenChunks {
    private var pending = ""
    private var emitted = false
    private var closingQuote:Character?
    private var endInQuote = false

    mutating func add(_ fragment:String, finish:Bool = false) -> [String] {
        var result = [String]()
        for c in fragment {
            // Defer an ASCII period until the next character distinguishes
            // the end of a sentence from a decimal, URL or abbreviation.
            if pending.last == ".", c.isWhitespace, !isAbbreviation, closingQuote == nil {
                if let part = flush() { result.append(part) }
            }
            let previous = pending.last
            pending.append(c)
            let strong = "。！？!?".contains(c)
            var terminal = false
            if let close = closingQuote {
                if c == close {
                    closingQuote = nil
                    terminal = endInQuote
                    endInQuote = false
                } else { endInQuote = strong }
            } else if let close = ["“":"”","‘":"’","「":"」","『":"』"][String(c)] {
                closingQuote = close.first
            } else {
                terminal = strong || c.isNewline
            }
            // A whole clause chain normally fits in one Serena request. Soft
            // breaks are a latency bound for long replies, never a word count.
            let soft = "，；;".contains(c) || (c == "," && previous?.isNumber != true)
            if terminal || (closingQuote == nil && soft && pending.count >= (emitted ? 50 : 38)) {
                if let part = flush() { result.append(part) }
            } else if pending.count >= 98 {
                let points = pending.indices.filter { "，；、：,; \n".contains(pending[$0]) }
                let tail:String
                if let cut = points.last, pending.distance(from:pending.startIndex,to:cut)>32 {
                    let after = pending.index(after:cut)
                    tail = String(pending[after...])
                    pending = String(pending[..<after])
                } else if c.isNumber && pending.count < 110 {
                    continue
                } else { tail = "" }
                if let part = flush() { result.append(part) }
                pending = tail
            }
        }
        if finish, let part = flush() { result.append(part) }
        return result
    }
    private var isAbbreviation:Bool {
        guard let word = pending.lowercased().split(whereSeparator: { $0.isWhitespace }).last else { return false }
        return ["dr.","mr.","ms.","mrs.","e.g.","i.e.","u.k.","u.s."].contains(String(word))
    }
    private mutating func flush() -> String? {
        let plain = pending.replacingOccurrences(of: #"[*_#\x{0060}]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        pending = ""
        closingQuote = nil
        endInQuote = false
        guard plain.rangeOfCharacter(from:.alphanumerics) != nil else { return nil }
        emitted = true
        return plain
    }
}

// SFSpeechRecognizer also hears the speaker on some routes. Ignore likely loopback
// and require actual new speech, but never gate the stop button behind recognition.
enum SpeechGate {
    enum Action: Equatable { case interrupt, pause, end, question }
    static func normalized(_ input: String) -> String {
        input.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }
    static func isPlaybackEcho(_ input:String, spoken:String) -> Bool {
        let value = normalized(input)
        return !value.isEmpty && !spoken.isEmpty && normalized(spoken).contains(value)
    }
    static func accepts(_ text: String, whilePlaying spoken: String) -> Bool {
        let value = normalized(text)
        guard !value.isEmpty else { return false }
        if action(value) != .question { return true }
        if spoken.isEmpty { return true }
        // The recognizer may transcribe the same measurement as digits or in words.
        let output = normalized(SpokenText.mandarin(spoken))
        let heard = normalized(SpokenText.mandarin(text))
        if output.isEmpty { return true }
        if output.contains(heard) || value.count < 2 { return false }
        if heard.count >= 5 {
            let words = Array(heard)
            let hits = (1..<words.count).filter { output.contains(String(words[($0-1)...$0])) }.count
            if Double(hits) / Double(words.count - 1) >= 0.70 {
                return hasCorrection(heard, in:output)
            }
        }
        return true
    }

    /// A repeated sentence may change its meaning in a single word. Only
    /// override a near-echo when a contrast fits the surrounding words.
    private static func hasCorrection(_ heard:String, in output:String) -> Bool {
        for (a,b) in [("左","右"),("东","西"),("南","北"),("上","下"),("前","后"),
                      ("进","出"),("开","关"),("left","right"),("east","west"),("north","south")] {
            for (from,to) in [(a,b),(b,a)] where heard.contains(from) && output.contains(to) {
                if output.contains(heard.replacingOccurrences(of:from,with:to)) { return true }
            }
        }
        for word in ["不","没","别","没有","不要","not"] {
            if heard.contains(word) && output.contains(heard.replacingOccurrences(of:word,with:"")) { return true }
            if output.contains(word) && output.replacingOccurrences(of:word,with:"").contains(heard) { return true }
        }
        let numeral = CharacterSet(charactersIn:"0123456789零〇一二三四五六七八九十百千万两")
        let quantities = heard.components(separatedBy:numeral.inverted).filter { !$0.isEmpty }
        guard !quantities.isEmpty else { return false }
        let original = output.components(separatedBy:numeral.inverted).filter { !$0.isEmpty }
        for number in quantities {
            for other in Set(original) where other != number {
                if output.contains(heard.replacingOccurrences(of:number,with:other)) { return true }
            }
        }
        return false
    }
    static func action(_ text: String) -> Action {
        switch normalized(text) {
        case "停","先停","停一下","停止","等等","等一下","等会儿","stop","irisstop","interrupt","wait","打住","打断","停止回答": return .interrupt
        case "暂停","暂停一下","暂停对话","先暂停","暂停聆听","暂停通话","静音","pause","irispause","pauselistening": return .pause
        case "结束对话","结束通话","iris结束","再见iris","挂断对话","挂断","endcall","endconversation","endtheconversation","goodbyeiris","irisendconversation": return .end
        default: return .question
        }
    }
}
