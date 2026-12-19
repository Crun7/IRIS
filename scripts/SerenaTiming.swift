import Foundation
import VocelloMetal4Core

/// Local, non-playing benchmark. Uses the same weights, voice, prompt, sampling
/// and streaming engine for each pass. Tracks when a faster player could run dry.
@main struct SerenaTiming {
    static func main() throws {
        guard CommandLine.arguments.count == 4 else {
            print("Usage: SerenaTiming model-directory default.metallib cache-directory")
            exit(2)
        }
        let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath:$0) }
        let tokenizer = try SerenaTokenizer(url:paths[0].appendingPathComponent("vocab.bin"))
        let runtime = try Metal4Runtime(precompiledLibraryURL:paths[1])
        let engine = try Metal4Qwen3Synthesizer(modelDirectory:paths[0],tokenizer:tokenizer,runtime:runtime,
            options:.init(mimiDecoderWeightPrecision:.derivedFP16Cache(directoryURL:paths[2]),maxPrimedDecoderCacheEntries:0))
        let lines = ["好，继续。","看到七号出口了。","这瓶三百五十毫升，比刚才那瓶少了一百五十毫升。","先到前面的车站，还要再拐两个弯。","需要我帮你核对一下这笔费用吗？"]
        for (row,text) in lines.enumerated() {
            var reference = [Float]()
            let settings = [(6,8),(6,6),(4,6),(4,4),(3,4)]
            let plans = row == 0 ? [(6,8)] : (row.isMultiple(of:2) ? settings : Array(settings.reversed()))
            for (frames,later) in plans {
                let request = Metal4Qwen3Synthesizer.SynthesisRequest(
                    text:text,language:"chinese",mode:.customVoice(speaker:"serena",instruct:NativeSerena.style),
                    talkerSampling:.init(temperature:0.50,repetitionPenalty:1.05,seed:36),
                    subtalkerSampling:.init(temperature:0.80,seed:47),
                    maxNewTokens:min(600,max(76,text.count*10+32)),streaming:true,firstChunkFrames:frames,laterChunkFrames:later)
                let now = ProcessInfo.processInfo.systemUptime
                var first = 0.0, gap = 0.0, fastGap = 0.0, count = 0
                let output = try engine.synthesize(request,onAudioChunk:{ samples in
                    let time = ProcessInfo.processInfo.systemUptime - now
                    if count == 0 { first = time }
                    gap = max(gap,time-first-Double(count)/24000/1.25)
                    fastGap = max(fastGap,time-first-Double(count)/24000/2.0)
                    count += samples.count
                })
                precondition(output.finishReason == .endOfSequence && count > 0)
                if reference.isEmpty { reference = output.audio }
                let rms = sqrt(zip(reference,output.audio).reduce(0.0){ $0 + pow(Double($1.0-$1.1),2) } / Double(reference.count))
                print(row,frames,later,Int(first*1000),Int(gap*1000),Int(fastGap*1000),count,rms,Int((ProcessInfo.processInfo.systemUptime-now)*1000))
            }
        }
    }
}
