import Foundation

/// A request to draft never opens a URL. Only the separate, opt-in call
/// command is eligible to run a shortcut, and the shortcut receives no input.
enum DotLink {
    static func isCall(_ text:String, name:String = "Dot") -> Bool {
        let input = SpeechGate.normalized(text)
        if ["callmydot","iriscallmydot","iriscalldot"].contains(input) { return true }
        let target = SpeechGate.normalized(name)
        return ["dot",target].contains { alias in
            !alias.isEmpty && ["呼叫","iris呼叫","帮我呼叫"].contains { input == $0 + alias }
        }
    }

    /// An empty task opens a draft for the current turn. A longer command
    /// carries the speaker's own instructions into the editor, verbatim.
    static func task(in text:String, name:String = "Dot") -> String? {
        let raw = text.trimmingCharacters(in:.whitespacesAndNewlines)
        let normalized = SpeechGate.normalized(raw)
        let target = SpeechGate.normalized(name)
        if ["交给dot","iris交给dot","handthistomydot","irishandthistomydot",
            "askmydot","irisaskmydot"].contains(normalized) { return "" }
        if !target.isEmpty && ["交给"+target,"iris交给"+target].contains(normalized) { return "" }
        let names = target.isEmpty || target == "dot" ? "dot" :
            NSRegularExpression.escapedPattern(for:name) + "|dot"
        // A Dot request must start with a handoff verb and name the Dot. A
        // sentence that merely mentions the Dot later stays an ordinary question.
        let verbs = #"(?:交给|转给|发给|让|叫|请|麻烦|拜托|帮我问问|帮我问一下|帮我问|问问|问一下|告诉|(?:跟|和)(?=\s*(?:我的\s*)?(?:"# + names + #")\s*(?:说|讲)))"#
        let english = #"(?:my\s+)?(?:"# + (target.isEmpty || target == "dot" ? "dot" :
            NSRegularExpression.escapedPattern(for:name) + "|dot") + ")"
        let patterns = [
            #"^(?:iris[\s,，:：]*)?(?:请|麻烦你?)?"# + verbs + #"\s*(?:我的\s*)?(?:"# + names +
                #")(?:[，,：:\s]+|(?=[\p{Han}]))(?:说一下|说|讲|去|来|，|,|\s)*(.+)$"#,
            #"^(?:iris[,\s]+)?(?:please\s+)?(?:ask|have|tell|get|let)\s+(?:"# + english + #")\s+(?:to\s+)?(.+)$"#,
            #"^(?:iris[,\s]+)?(?:hand|send|pass)\s+(?:this|it)\s+(?:over\s+)?to\s+(?:"# + english + #")[\s,:]+(?:to\s+)?(.+)$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
                  let match = regex.firstMatch(in:raw,range:NSRange(raw.startIndex...,in:raw)),
                  let range = Range(match.range(at:1),in:raw) else { continue }
            let rest = raw[range].trimmingCharacters(in:.whitespacesAndNewlines)
            // "交给小光是什么意思" asks about the command; it is not one.
            let about = #"^(?:是|的|吗|呢|么|嘛|这个|那个|什么|怎么|是不是|能不能|可不可以|好不好|会不会|有没有|(?:mean|means|is|does|do you|can you)\b)"#
            if rest.range(of:about,options:[.regularExpression,.caseInsensitive]) != nil { return nil }
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    static func run(_ name: String) -> URL? {
        let label = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 100,
              label.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
        // The shortcut is intentionally given no message, photo or clipboard input.
        return URL(string:"shortcuts://run-shortcut?" + PlanConfig.form(["name":label]))
    }

    static func draft(for item: Exchange?, english:Bool = false) -> String {
        guard let item else { return "" }
        return english ? "I asked “\(item.question)”\nIris replied “\(item.answer)”" :
            "我问「\(item.question)」\nIris 答「\(item.answer)」"
    }

    static func interrupted(_ question:String,reply:String,english:Bool = false) -> String {
        if english {
            let partial = reply.isEmpty ? "" : "\nIris started to say “\(reply)”"
            return "I asked “\(question)” (interrupted)."+partial
        }
        let partial = reply.isEmpty ? "" : "\nIris 未说完的回答「\(reply)」"
        return "我问「\(question)」（已中断）"+partial
    }

    static func message(task:String, context:String, english:Bool) -> String {
        let task = task.trimmingCharacters(in:.whitespacesAndNewlines)
        let context = context.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !context.isEmpty else { return task }
        let request = task.isEmpty ? (english ? "Can we pick this up here?" : "我想接着聊这件事。") : task
        let label = english ? "From Iris, for context only" : "以下是 Iris 的对话摘录，仅供参考"
        return [request, label+"\n"+context].joined(separator:"\n\n")
    }
}
