import Foundation
import FluidAudio

/// Inference-only adapter. Iris owns audio capture, endpointing, user consent,
/// pinning and storage. No library download or network APIs are called here.
public enum IrisSpeech: Sendable {
    case senseVoice(SenseVoiceManager)
    case paraformer(ParaformerManager)
    case parakeet(AsrManager)

    public enum Engine: String, Sendable { case senseVoice, paraformer, parakeet }

    public init(engine:Engine,folder:URL) throws {
        switch engine {
        case .senseVoice:
            self = .senseVoice(SenseVoiceManager(models:try SenseVoiceModels.load(from:folder,precision:.int8)))
        case .paraformer:
            self = .paraformer(ParaformerManager(models:try ParaformerModels.load(from:folder,precision:.int8)))
        case .parakeet:
            self = .parakeet(AsrManager(models:try AsrModels.loadLocal(from:folder,version:.v3)))
        }
    }

    public func recognize(_ samples:[Float]) async throws -> String {
        try Task.checkCancellation()
        switch self {
        case .senseVoice(let recognizer):
            return try await recognizer.transcribe(audio:samples)
        case .paraformer(let recognizer):
            return try await recognizer.transcribe(audio:samples)
        case .parakeet(let recognizer):
            var state = try TdtDecoderState(decoderLayers:await recognizer.decoderLayerCount)
            return try await recognizer.transcribe(samples,decoderState:&state).text
        }
    }
}
