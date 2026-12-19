import Foundation

/// Commands are recognized only on the complete local transcript. Never feed
/// OCR, model output, pasted material or a Dot response to this parser.
enum WearCommand: Equatable {
    case newTopic, previousTopic, replay, readReply
    case recall(Bool), find(String), stopFinding

    static func parse(_ words:String,name:String = "Dot") -> Self? {
        var value = SpeechGate.normalized(words)
        if value.hasPrefix("iris") { value.removeFirst(4) }
        let nickname = SpeechGate.normalized(name)
        if !nickname.isEmpty,
           ["读一下"+nickname+"的回复","读一下"+nickname+"回复","读"+nickname+"的回复",nickname+"回复了吗",
            nickname+"怎么说",nickname+"回了什么"].contains(value) { return .readReply }
        switch value {
        case "换个话题","换话题","开个新话题","新话题","开始新话题","newtopic","changetopic","switchtopics","startanewtopic","letswitchtopics","letschangethetopic": return .newTopic
        case "上个话题","回到上一话题","回到上个话题","回到刚才的话题","previoustopic","gobackatopic","backtothelasttopic","gobacktotheprevioustopic": return .previousTopic
        case "再说一遍","重说一遍","再读一遍","重复刚才的回答","重复一遍","repeatthat","saythatagain","repeatyouranswer","pleaserepeatthat","readthatagain": return .replay
        case "读一下dot回复","读dot的回复","读一下dot的回复","读回复","readdotsreply","readmydotsreply","readthedotreply","didmydotreply","whatdidmydotsay": return .readReply
        case "打开回看","开启回看","打开短时回看","开始回看","startrecall","turnonrecall","enablerecall": return .recall(true)
        case "关掉回看","关闭回看","停止回看","关闭短时回看","stoprecall","turnoffrecall","disablerecall": return .recall(false)
        case "不用找了","别找了","停止找字","取消找字","取消提醒","停止提醒","stoplooking","stopwatching","cancelthewatch","cancelthealert": return .stopFinding
        default: break
        }
        let raw = words.trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        let forms = [
            #"^(?:Iris[，,\s]*)?(?:请|帮我)?(?:留意|看到|看见|如果看到|等看到|如果看见|见到|当看到)\s*(.{1,48}?)(?:的时候|以后|时|了|后)?[，,\s]*(?:就)?(?:请)?(?:提醒我|告诉我|叫我|跟我说)(?:一下|一声)?$"#,
            #"^(?:Iris[，,\s]*)?(?:请)?(?:帮我找一下|帮我留意|帮我找找|开始找字|寻找标牌)[：:\s]*(.{1,48})$"#,
            #"^(?:Iris[,\s]+)?(?:please )?(?:watch for|look out for|let me know (?:when|if) you see|(?:alert|tell|notify) me (?:when|if) you (?:see|spot))\s+(.{1,48})$"#
        ]
        for form in forms {
            guard let pattern = try? NSRegularExpression(pattern:form,options:.caseInsensitive),
                  let result = pattern.firstMatch(in:raw,range:NSRange(raw.startIndex...,in:raw)),
                  let range = Range(result.range(at:1),in:raw) else { continue }
            let target = raw[range].trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
            if !SpeechGate.normalized(target).isEmpty { return .find(target) }
        }
        return nil
    }
}

/// User-specified targets are literals, not regex or additional instructions.
/// For exit / gate / platform numbers, keep the type and whole identifier.
enum SignText {
    private static let qualifiers = [
        ["出口","exit","way out"],["登机口","gate"],["站台","platform"]
    ]
    private static func simplify(_ source:String) -> String {
        source.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func unit(_ source:String) -> (Int,String)? {
        var value = simplify(source)
        if value.hasPrefix("the ") { value = String(value.dropFirst(4)) }
        for (index,names) in qualifiers.enumerated() {
            for name in names where value.hasPrefix(name) || value.hasSuffix(name) {
                var id = value.hasPrefix(name) ? String(value.dropFirst(name.count)) : String(value.dropLast(name.count))
                id = id.replacingOccurrences(of:"号",with:"").replacingOccurrences(of:" ",with:"")
                let numerals = ["零","一","二","三","四","五","六","七","八","九","十","十一","十二","十三","十四","十五","十六","十七","十八","十九","二十"]
                if let n = numerals.firstIndex(of:id) { id = String(n) }
                let names = ["zero","one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve"]
                if let n = names.firstIndex(of:id) { id = String(n) }
                if id.range(of:#"^[a-z]{0,2}[0-9]{1,4}[a-z]?$|^[a-z]$"#,options:.regularExpression) != nil {
                    return (index,id)
                }
            }
        }
        return nil
    }
    static func crossLanguage(_ target:String) -> Bool {
        unit(target) != nil || qualifiers.contains(where:{$0.contains(simplify(target))})
    }
    /// "七号出口" on a sign is the same exit as "7号出口". Only numerals
    /// directly before 号 or a qualifier are rewritten.
    static func arabic(_ line:String) -> String {
        let digits:[Character:Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        guard let regex = try? NSRegularExpression(pattern:#"[零〇一二两三四五六七八九十]{1,4}(?=\s*(?:号|出口|站台|登机口))"#) else { return line }
        var result = line
        for match in regex.matches(in:line,range:NSRange(line.startIndex...,in:line)).reversed() {
            guard let range = Range(match.range,in:result) else { continue }
            let word = Array(result[range])
            var value = 0
            if let ten = word.firstIndex(of:"十") {
                let tens = ten == 0 ? 1 : (word.count > 0 ? digits[word[ten-1]] ?? -100 : -100)
                let ones = ten == word.count-1 ? 0 : digits[word[ten+1]] ?? -100
                value = tens*10+ones
                if ten > 1 || word.count-ten > 2 { value = -1 }
            } else {
                value = word.reduce(0) { $0*10 + (digits[$1] ?? -100) }
            }
            if value >= 0 { result.replaceSubrange(range,with:String(value)) }
        }
        return result
    }
    static func matches(_ target:String, line:String) -> Bool {
        let input = String(arabic(simplify(line)).prefix(250))
        let value = simplify(target)
        guard !value.isEmpty, !input.isEmpty else { return false }
        let begin = #"(?<![a-z0-9])"#
        // "Exit 7 0" or "Exit 7 A" is another exit, but "Exit 7 closed" is exit 7.
        let end = #"(?![a-z0-9])"#
        let idEnd = end + #"(?!\s*[0-9])(?!\s+[a-z](?![a-z]))"#
        let gap = #"[\s\-:·]*"#
        let pattern:String
        if let generic = qualifiers.first(where:{$0.contains(value)}) {
            pattern = begin+"(?:"+generic.joined(separator:"|")+")"+end
        } else if let (type,id) = unit(value) {
            let title = "(?:" + qualifiers[type].joined(separator:"|") + ")"
            let digits = id.map(String.init).joined(separator:#"\s*"#)
            pattern = begin + "(?:" + title + gap + digits + idEnd + "|" + digits + gap + "号?" + gap + title + end + ")"
        } else {
            let token = value.split(whereSeparator:\.isWhitespace).map { NSRegularExpression.escapedPattern(for:String($0)) }.joined(separator:#"\s+"#)
            guard !token.isEmpty else { return false }
            pattern = begin+token+end
        }
        return input.range(of:pattern,options:.regularExpression) != nil
    }
}

struct SignWatch: Equatable {
    let target:String
    let source:VisionSource
    let started:TimeInterval
    let id = UUID()
    var deadline:TimeInterval { started + 120 }
    private(set) var lastSample:TimeInterval?
    private var firstHit:TimeInterval?
    private(set) var found = false

    init(target:String, source:VisionSource, started:TimeInterval) {
        self.target = target
        self.source = source
        self.started = started
    }
    /// Never double-count the same exposure, even if OCR returns many lines.
    mutating func see(_ lines:[String], frame:TimeInterval, now:TimeInterval) -> Bool {
        guard !found, now < deadline, frame >= started, (0...2.5).contains(now-frame),
              lastSample.map({frame > $0}) ?? true else { return false }
        lastSample = frame
        guard lines.contains(where:{SignText.matches(target,line:$0)}) else {
            firstHit = nil
            return false
        }
        if let firstHit, (0.4...4).contains(frame-firstHit) { found = true }
        else if firstHit == nil || frame-(firstHit ?? frame) > 4 { firstHit = frame }
        return found
    }
}

/// Allow a narrow set of text-only follow-ups while the wearer keeps the
/// camera open. A different wording, visual subject or comparison keeps vision.
enum FollowUp {
    /// An explicit refusal of the camera always wins, with or without
    /// history and whatever follows it ("别发图，简单说").
    static func declinesImage(_ phrase:String) -> Bool {
        let value = SpeechGate.normalized(phrase.replacingOccurrences(of:"’",with:"'"))
        let negation = #"(?:不要|别|不用|不需要|无需|不必|请勿|勿|不许|禁止|不准|不想|不发|不附|不带|不传|不拍|不看|关掉|停止)"#
        let action = #"(?:再|帮我|给我|你)?(?:发送|发|附上|附|上传|传|拍|带上|带|用|看|共享|分享|截)?"#
        let object = #"(?:图|照片|相片|画面|截图|拍照|照相|镜头|摄像头|相机|视频|视野)"#
        if value.range(of:negation+action+#"(?:任何|这张|一张|新的?)?"#+object,options:.regularExpression) != nil { return true }
        if ["只说文字","只用文字","纯语音","只要语音","只听语音","光说话"].contains(where:value.contains) { return true }
        // English keeps word boundaries so "piano images" is not "no images".
        let words = phrase.lowercased().replacingOccurrences(of:"’",with:"'").replacingOccurrences(of:"'",with:"")
        let english = #"\b(?:dont|do not|no|without|never|skip|stop)\s+(?:(?:send|sending|attach|attaching|use|using|share|sharing|upload|uploading|take|taking|include|including|look|looking)\s+)?(?:at\s+)?(?:(?:a|an|any|the|this|my)\s+)?(?:new\s+)?(?:photos?|images?|pictures?|pics?|frames?|snapshots?|camera|video)\b"#
        return words.range(of:english,options:.regularExpression) != nil ||
            words.range(of:#"\b(?:voice|audio|text) only\b"#,options:.regularExpression) != nil
    }

    static func textOnly(_ phrase:String, hasHistory:Bool) -> Bool {
        let value = SpeechGate.normalized(phrase)
        if declinesImage(phrase) { return true }
        guard hasHistory else { return false }
        return ["再短一点","再简短一点","只用一句话","总结一下刚才的回答","说得简单一点","把上一句翻成英文","用英文再说一遍",
                "用中文再说一遍","用中文说","用英文说","用英语说","翻译成英文","翻译成中文","用英语再说一遍",
                "inenglishplease","saythatinenglish","saythatinchinese","translatethatintoenglish",
                "translatethatintochinese","makeitshorter","shorterplease","inoneline","inonesentence"].contains(value)
    }
}
