import Foundation
import CryptoKit
#if canImport(VocelloMetal4Core) && !targetEnvironment(simulator)
import VocelloMetal4Core
#endif

enum SerenaFailure: Error, Sendable {
    case missing, invalid, unavailable, empty, stopped, stalled
    var explanation: String {
        switch self {
        case .missing: return String(iris:"Serena’s voice pack is missing. Transfer it or select System voice in Settings.")
        case .invalid: return String(iris:"Serena’s voice pack failed verification. Transfer it again.")
        case .unavailable: return String(iris:"Serena couldn’t start. Select System voice in Settings.")
        case .empty: return String(iris:"Serena returned no audio. The text is still here.")
        case .stopped: return String(iris:"Serena stopped speaking. Read the text or start again.")
        case .stalled: return String(iris:"Voice timed out. The microphone is off. Try again later.")
        }
    }
}

enum SerenaFiles {
    static let name = "Iris-Serena02-v1"
    static let assets: [(String,Int,String)] = [
        ("config.json",6058,"43f29f9ab55cf387bd2ce1d07e9d95a5ca8974fa2fda4e2b45c13ae64aad3bfa"),
        ("vocab.bin",1817672,"522a0405f02e899523c91f104d6bf6a1d07cb18cf5bca31ba198be295aef39cb"),
        ("model.safetensors",2393313792,"17eef5dfd4195b8cc9d5c9771c43b9177102ff656bdb471a943c1a52d06f0063"),
        ("speech_tokenizer/model.safetensors",457325316,"be28962df3d8baecdfccb7ed0f5b272cab87306f378a6e03533b2ec7800052a1")
    ]
    static var cache: URL { URL.cachesDirectory.appendingPathComponent(name,isDirectory:true) }
    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent(name,isDirectory:true) }
    static func verify(_ root:URL, cancelled:()->Bool) throws {
        for (file,size,expected) in assets {
            let location = root.appendingPathComponent(file)
            guard let values = try? location.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { throw SerenaFailure.missing }
            guard values.fileSize == size else { throw SerenaFailure.invalid }
            let handle = try FileHandle(forReadingFrom:location)
            defer { try? handle.close() }
            var sha = SHA256()
            while true {
                if cancelled() { throw CancellationError() }
                guard let buffer = try autoreleasepool(invoking:{ try handle.read(upToCount:4<<20) }), !buffer.isEmpty else { break }
                sha.update(data:buffer)
            }
            guard sha.finalize().map({String(format:"%02x",$0)}).joined() == expected else { throw SerenaFailure.invalid }
        }
    }
    // The installer stages only app-owned model files in Library/Caches.
    // Verify them before adoption, then keep the model outside iCloud backup.
    static func installed(cancelled:()->Bool) throws -> URL {
        let fm = FileManager.default
        var source = cache
        let target = directory
        if fm.fileExists(atPath:source.path), !fm.fileExists(atPath:target.path) {
            try verify(source,cancelled:cancelled)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try source.setResourceValues(flags)
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.moveItem(at:source,to:target)
        } else {
            try verify(target,cancelled:cancelled)
        }
        return target
    }
}

/// Owned by one serial worker. Neither the assistant's text nor generated audio
/// is written to disk. Only the model's derived decoder weights are cached.
final class NativeSerena {
    static var showChoice: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return CommandLine.arguments.contains("--serena-settings")
        #else
        return supported
        #endif
    }
    static let rate = 24000
    static let style = "像在和身边的朋友自然说话，用放松的普通话。一个意思一口气说完，逗号轻轻带过，陈述句自然收尾，问句才轻轻上扬。"
    #if canImport(VocelloMetal4Core) && !targetEnvironment(simulator)
    static let supported = true
    private let engine: Metal4Qwen3Synthesizer
    init(directory: URL, library: URL, cache: URL) throws {
        let tokenizer = try SerenaTokenizer(url:directory.appendingPathComponent("vocab.bin"))
        let runtime = try Metal4Runtime(precompiledLibraryURL:library)
        engine = try Metal4Qwen3Synthesizer(modelDirectory:directory,tokenizer:tokenizer,runtime:runtime,
            options:.init(mimiDecoderWeightPrecision:.derivedFP16Cache(directoryURL:cache),maxPrimedDecoderCacheEntries:0))
        guard engine.config.ttsModelType == "custom_voice", engine.config.sampleRate == Self.rate,
              try engine.promptAssembler.speakerTokenIDs(for:"serena") == [3066] else { throw SerenaFailure.invalid }
    }

    func produce(_ text:String, cancelled:@escaping ()->Bool, emit:@escaping ([Float]) throws -> Void) throws {
        guard !cancelled() else { throw CancellationError() }
        let text = SpokenText.mandarin(text)
        var silence = SpeechSilence()
        let limit = min(600,max(76,text.count*10 + 32))
        // Matched chunks reduce time to the first block without doubling
        // the wait for its successor. See scripts/SerenaTiming.swift.
        let request = Metal4Qwen3Synthesizer.SynthesisRequest(
            text:text,language:"chinese",mode:.customVoice(speaker:"serena",instruct:Self.style),
            talkerSampling:.init(temperature:0.50,repetitionPenalty:1.05,seed:36),
            subtalkerSampling:.init(temperature:0.80,seed:47),
            maxNewTokens:limit,streaming:true,firstChunkFrames:4,laterChunkFrames:4)
        var audible = false
        let result = try engine.synthesize(request,onAudioChunk:{ samples in
            if cancelled() { throw CancellationError() }
            guard !samples.isEmpty else { return }
            guard samples.allSatisfy({ $0.isFinite }) else { throw SerenaFailure.empty }
            if !audible { audible = samples.contains { abs($0) > 0.001 } }
            let rendered = silence.process(samples)
            if !rendered.isEmpty { try emit(rendered.map { max(-0.97,min(0.97,$0)) }) }
        },retainAudio:false,isCancelled:cancelled)
        guard !cancelled(), result.finishReason != .cancelled else { throw CancellationError() }
        guard audible, result.decodedSampleCount>0 else { throw SerenaFailure.empty }
        guard result.finishReason == .endOfSequence else { throw SerenaFailure.stopped }
    }
    #else
    static let supported = false
    init(directory: URL, library: URL, cache: URL) throws { throw SerenaFailure.unavailable }
    func produce(_ text:String, cancelled:@escaping ()->Bool, emit:@escaping ([Float]) throws -> Void) throws {
        throw SerenaFailure.unavailable
    }
    #endif
}
