import Foundation
import whisper

enum WhisperProblem: Error {
    case model, detector, inference, conversion
}

/// Each model context is confined to one serial worker. Cancellation can be
/// signalled from another thread without calling into the decoder concurrently.
final class RecognitionTicket:@unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled:Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
}

private enum SpeechLibrary {
    static let quiet:Void = whisper_log_set({ _,_,_ in },nil)
}

final class SpeechDetector16k {
    static let window = 512
    private let context:OpaquePointer
    init(model:URL) throws {
        _ = SpeechLibrary.quiet
        var params = whisper_vad_default_context_params()
        params.use_gpu = false
        params.n_threads = 1
        guard let pointer = model.path.withCString({whisper_vad_init_from_file_with_params($0,params)}) else {
            throw WhisperProblem.detector
        }
        context = pointer
    }
    deinit { whisper_vad_free(context) }
    func reset() { whisper_vad_reset_state(context) }
    func probability(_ samples:[Float]) throws -> Float {
        guard samples.count == Self.window, samples.withUnsafeBufferPointer({
            whisper_vad_detect_speech_no_reset(context,$0.baseAddress,Int32($0.count))
        }),whisper_vad_n_probs(context)>0,let probs = whisper_vad_probs(context),probs[0].isFinite else {
            throw WhisperProblem.detector
        }
        return probs[0]
    }
}

final class WhisperEngine {
    private let context:OpaquePointer
    init(model:URL) throws {
        _ = SpeechLibrary.quiet
        var options = whisper_context_default_params()
        #if targetEnvironment(simulator)
        options.use_gpu = false
        #else
        options.use_gpu = true
        #endif
        guard let pointer = model.path.withCString({whisper_init_from_file_with_params($0,options)}) else {
            throw WhisperProblem.model
        }
        context = pointer
    }

    deinit { whisper_free(context) }

    struct Transcript:Sendable {
        let text:String
        let silence:Float
        let confidence:Float
    }

    func transcribe(_ audio:[Float],locale:String,ticket:RecognitionTicket) throws -> Transcript? {
        guard !ticket.cancelled else { throw CancellationError() }
        guard !audio.isEmpty, audio.count <= 30*16_000 else { return nil }
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(min(4,max(1,ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.no_context = true
        params.single_segment = true
        params.no_timestamps = true
        params.translate = false
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.temperature = 0
        params.temperature_inc = 0
        params.greedy.best_of = 1
        params.abort_callback = { raw in
            guard let raw else { return true }
            return Unmanaged<RecognitionTicket>.fromOpaque(raw).takeUnretainedValue().cancelled
        }
        params.abort_callback_user_data = Unmanaged.passUnretained(ticket).toOpaque()
        let language = locale.hasPrefix("en") ? "en" : "zh"
        // Prompted command lists leaked into unrelated speech. Never seed the
        // audio decoder with action words or user content.
        params.initial_prompt = nil
        let status = language.withCString { name in
            params.language = name
            return audio.withUnsafeBufferPointer { pcm in
                whisper_full(context,params,pcm.baseAddress,Int32(pcm.count))
            }
        }
        guard !ticket.cancelled else { throw CancellationError() }
        guard status == 0 else { throw WhisperProblem.inference }
        guard whisper_full_n_segments(context) > 0,
              let raw = whisper_full_get_segment_text(context,0) else { return nil }
        let text = String(cString:raw).trimmingCharacters(in:.whitespacesAndNewlines)
        let silence = whisper_full_get_segment_no_speech_prob(context,0)
        let tokenCount = whisper_full_n_tokens(context,0)
        var sum:Float = 0
        var count:Float = 0
        for i in 0..<tokenCount where whisper_full_get_token_id(context,0,i) < whisper_token_eot(context) {
            sum += whisper_full_get_token_p(context,0,i)
            count += 1
        }
        guard !text.isEmpty, count > 0 else { return nil }
        let rendered = locale == "zh-CN" ?
            text.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? text : text
        return Transcript(text:rendered,silence:silence,confidence:sum/count)
    }
}
