import Foundation

/// Spoken rendering only. Keep text in the transcript and messages untouched.
enum SpokenText {
    static func hasContinuation(_ text:String) -> Bool {
        let line = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        if let c=line.last, "，、：,:…".contains(c) { return true }
        if let c=line.last, "？?!！".contains(c) { return false }
        let plain = SpeechGate.normalized(line)
        if ["iwaswondering", "canyoutellme", "iwanttoknow", "whatimeantwas", "couldyoucheck",
            "whatimeanis", "iwantedtoask", "canyouhelpmewith", "askmydotto"].contains(plain) { return true }
        return ["我想问","我想问一下","我想知道","能不能帮我","我想确认一下","能帮我看一下",
                "我想说的是","我指的是","我说的是","我的意思是","比如说","比方说",
                "如果说","然后呢我","还有就是","因为","所以说","但是","要不然","还是说"].contains { plain.hasSuffix($0) }
    }

    static func join(_ lead:String, _ transcript:String) -> String {
        guard !lead.isEmpty else { return transcript }
        let prefix = lead.trimmingCharacters(in:.punctuationCharacters.union(.whitespaces))
        if transcript.hasPrefix(prefix) { return transcript }
        let space = prefix.last?.isASCII == true && transcript.first?.isASCII == true ? " " : ""
        return prefix + space + transcript
    }

    /// Only read plain amounts followed by known units. Codes, addresses,
    /// leading zeroes, ranges and mixed identifiers keep their original spelling.
    private static let amount = try! NSRegularExpression(
        pattern:#"(?<![A-Za-z0-9_.,:/+\-])([1-9][0-9]{0,3}|0)(?:\.([0-9]{1,3}))?[ \t]*(号线|号站台|号出口|毫升|升|毫克|千克|公斤|克|公里|千米|厘米|毫米|米|分钟|小时|秒|英镑|元|摄氏度|℃|[mM][lL]\b|kg\b|km\b)"#)
    // Only expand unambiguous amounts and times with an explicit part of day.
    // Keep ticket IDs, ratios, ranges and unqualified times exactly as shown.
    private static let spokenForm = try! NSRegularExpression(
        pattern:#"(?<![A-Za-z0-9_.,:/+\-])£([1-9][0-9]{0,3}|0)(?:\.([0-9]{2}))?(?![A-Za-z0-9_,:/+\-]|\.\d)|(清晨|早上|上午|中午|下午|晚上|凌晨)\s*([01]?[0-9]|2[0-3]):([0-5][0-9])(?![\d:])"#)
    private static func naturalForms(_ text:String) -> String {
        let value = text as NSString
        let matches = spokenForm.matches(in:text,range:NSRange(location:0,length:value.length))
        guard !matches.isEmpty else { return text }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier:"zh_CN")
        func spell(_ n:Int) -> String { formatter.string(from:NSNumber(value:n)) ?? String(n) }
        let out = NSMutableString(string:text)
        for hit in matches.reversed() {
            func field(_ index:Int) -> String {
                let range = hit.range(at:index)
                return range.location == NSNotFound ? "" : value.substring(with:range)
            }
            if let whole = Int(field(1)) {
                let coins = Int(field(2)) ?? 0
                let pounds = (whole>0 || coins==0) ? spell(whole)+"英镑" : ""
                out.replaceCharacters(in:hit.range,with:pounds+(coins>0 ? spell(coins)+"便士" : ""))
            } else if let hour = Int(field(4)), let minute = Int(field(5)) {
                let tail = minute == 0 ? "整" : minute == 30 ? "半" : (minute<10 ? "零" : "")+spell(minute)+"分"
                let hourWord = hour == 2 ? "两" : spell(hour)
                out.replaceCharacters(in:hit.range,with:field(3)+hourWord+"点"+tail)
            }
        }
        return out as String
    }
    static func mandarin(_ raw:String) -> String {
        let text = naturalForms(raw)
        let value = text as NSString
        let matches = amount.matches(in:text,range:NSRange(location:0,length:value.length))
        if matches.isEmpty { return text }
        let numbers = NumberFormatter()
        numbers.locale = Locale(identifier:"zh_CN")
        numbers.numberStyle = .spellOut
        let digits = Array("零一二三四五六七八九")
        let out = NSMutableString(string:text)
        for hit in matches.reversed() {
            guard let number = Int(value.substring(with:hit.range(at:1))),
                  var speech = numbers.string(from:NSNumber(value:number)) else { continue }
            if hit.range(at:2).location != NSNotFound {
                speech += "点" + String(value.substring(with:hit.range(at:2)).compactMap { $0.wholeNumberValue.map { digits[$0] } })
            }
            let unit = value.substring(with:hit.range(at:3))
            speech += ["℃":"摄氏度","ml":"毫升","kg":"公斤","km":"公里"][unit.lowercased()] ?? unit
            out.replaceCharacters(in:hit.range,with:speech)
        }
        return out as String
    }
}

/// Cap protracted near-silence in 10 ms windows. A single audible sample
/// protects its entire window. Never time-stretch or resample speech here.
struct SpeechSilence {
    private var quiet = 0
    private var heardVoice = false
    mutating func process(_ input:[Float]) -> [Float] {
        var output = [Float]()
        output.reserveCapacity(input.count)
        for start in stride(from:0,to:input.count,by:240) {
            let block = input[start..<min(start+240,input.count)]
            if block.contains(where:{ abs($0)>0.004 }) {
                heardVoice = true
                quiet = 0
            } else {
                quiet += block.count
                if quiet > (heardVoice ? 8160 : 2160) { continue }
            }
            output.append(contentsOf:block)
        }
        return output
    }
}
