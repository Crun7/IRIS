import AVFoundation

/// Attach before starting the microphone engine. Use its HFP route, including
/// voice processing, rather than activating a second audio session.
@MainActor final class SerenaOutput {
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat

    init(engine:AVAudioEngine, speed:SpeechPace) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate:Double(NativeSerena.rate),channels:1) else {
            throw SerenaFailure.unavailable
        }
        self.format = format
        pitch.rate = Float(speed.rawValue)
        pitch.pitch = 0
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player,to:pitch,format:format)
        engine.connect(pitch,to:engine.mainMixerNode,format:format)
    }
    func schedule(_ data:[Float], completion:@escaping @Sendable ()->Void) -> Bool {
        guard !data.isEmpty, data.count <= NativeSerena.rate*3,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(data.count)),
              let dest = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBufferPointer { src in
            if let start = src.baseAddress { dest.update(from:start,count:src.count) }
        }
        Self.submit(player,buffer,completion)
        if !player.isPlaying { player.play() }
        return true
    }
    private nonisolated static func submit(_ player:AVAudioPlayerNode,_ buffer:AVAudioPCMBuffer,
                                            _ completion:@escaping @Sendable ()->Void) {
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { _ in completion() }
    }
    func reset() {
        player.stop()
        player.reset()
        pitch.reset()
    }
}
