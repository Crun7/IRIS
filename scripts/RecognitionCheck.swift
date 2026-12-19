import Foundation

/// One local smoke check per downloaded pack. The scratch directory is never
/// exported. Supply 16 kHz mono f32le Mandarin and English speech, not user audio.
@main struct RecognitionCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let files = RecognitionFiles(directory:root)
        var checks = 0
        for choice in RecognitionChoice.allCases where choice != .system && files.installed(choice) {
            try files.verify(choice,cancelled:{false})
            let en = choice == .parakeet
            let input = try LocalSpeechStream(choice:choice,files:files,language:en ? "en-GB":"zh-CN",delay:0.95)
            for silent in [true,false] {
                input.reset()
                var audio = [Float](repeating:0,count:6400)
                if !silent {
                    let bytes = try Data(contentsOf:root.appendingPathComponent(en ? "english.raw":"mandarin.raw"))
                    audio += bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
                }
                audio += [Float](repeating:0,count:32000)
                let ticket = RecognitionTicket()
                var texts = [String]()
                for p in stride(from:0,to:audio.count,by:1024) {
                    let end = min(p+1024,audio.count)
                    try await input.accept(Array(audio[p..<end]),rate:16000,
                        at:Double(end)/16000,ticket:ticket) { event in
                        if case .result(let result,_,_) = event { texts.append(result.text) }
                    }
                }
                guard texts.isEmpty == silent else { print("Unexpected output",choice.rawValue,silent); exit(1) }
                if !silent { print(choice.rawValue,texts.joined(separator:" ")); checks += 1 }
            }
        }
        guard checks > 0 else { exit(2) }
        print("Speech and silence passed for \(checks) models")
    }
}
