import Foundation
import WebRTC

/// One WebRTC connection to GPT-Live: two-way audio, send-only H.264 video
/// and the "oai-events" data channel, negotiated in the first offer.
/// Only the Live call owns this peer. Its media never enters the text chat.
final class LivePeer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    enum Signal: Sendable { case event(Data), channelOpen, channelClosed, connected, disconnected, failed }

    static let encoders = SoftwareH264Factory()
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: encoders, decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    private let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    let connection: RTCPeerConnection
    private var channel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private var videoSender: RTCRtpSender?
    private var videoTrack: RTCVideoTrack?
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private let signal: @Sendable (Signal) -> Void
    private let lock = NSLock()
    private var sending = false
    private var lastFrame = -Double.infinity
    private var submitted = 0
    private var interval = 1.0 / 6
    private var closed = false

    var framesSubmitted: Int { lock.withLock { submitted } }

    init(video: Bool, fps: Double = 6, factory: RTCPeerConnectionFactory = LivePeer.factory,
         signal: @escaping @Sendable (Signal) -> Void) throws {
        self.signal = signal
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = []
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherContinually
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            throw LiveFailure.negotiation
        }
        connection = pc
        super.init()
        pc.delegate = self
        interval = 1 / max(1, min(15, fps))
        let mic = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "iris-audio")
        microphone = mic
        guard pc.add(mic, streamIds: ["iris"]) != nil else { pc.close(); throw LiveFailure.negotiation }
        if video {
            let input = factory.videoSource()
            source = input
            capturer = RTCVideoCapturer(delegate: input)
            let track = factory.videoTrack(with: input, trackId: "iris-video")
            videoTrack = track
            let options = RTCRtpTransceiverInit()
            options.direction = .sendOnly
            options.streamIds = ["iris"]
            guard let transceiver = pc.addTransceiver(with: track, init: options) else { pc.close(); throw LiveFailure.negotiation }
            videoSender = transceiver.sender
            // Video is for understanding, not cinema: favor resolution over frame rate.
            let parameters = transceiver.sender.parameters
            for encoding in parameters.encodings {
                encoding.maxBitrateBps = 1_200_000
                encoding.minBitrateBps = 150_000
                encoding.maxFramerate = NSNumber(value: Int(1 / interval))
            }
            parameters.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
            transceiver.sender.parameters = parameters
        }
        guard let events = pc.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration()) else {
            pc.close(); throw LiveFailure.negotiation
        }
        channel = events
        events.delegate = self
    }

    func offer() async throws -> String {
        let offer = try await connection.offer(for: constraints)
        try Task.checkCancellation()
        try await connection.setLocalDescription(offer)
        // Non-trickle: OpenAI takes one complete offer. Host candidates are
        // enough for a client behind NAT talking to a public server.
        for _ in 0..<60 {
            try Task.checkCancellation()
            if connection.iceGatheringState == .complete { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let sdp = connection.localDescription?.sdp else { throw LiveFailure.negotiation }
        return sdp
    }

    func accept(_ sdp: String) async throws {
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
    }

    /// Frames are dropped, never queued, when they arrive faster than the target.
    func submit(_ pixels: CVPixelBuffer, time: TimeInterval) {
        lock.lock()
        guard sending, !closed, let source, let capturer, time - lastFrame >= interval * 0.92 else { lock.unlock(); return }
        lastFrame = time
        submitted += 1
        lock.unlock()
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixels)
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: Int64(time * 1_000_000_000))
        source.capturer(capturer, didCapture: frame)
    }

    func setVideo(_ on: Bool) {
        lock.withLock { sending = on && !closed }
        videoTrack?.isEnabled = on
    }
    func setMicrophone(_ on: Bool) { microphone?.isEnabled = on }

    @discardableResult
    func send(_ data: Data) -> Bool {
        guard let channel, channel.readyState == .open, !data.isEmpty else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    /// Stops media first, asks the server to close, then releases the
    /// connection after a short grace period even if no reply arrives.
    func close(grace: Duration = .milliseconds(600)) async {
        let first = lock.withLock { () -> Bool in
            defer { closed = true; sending = false }
            return !closed
        }
        guard first else { return }
        videoTrack?.isEnabled = false
        microphone?.isEnabled = false
        if send(LiveCommand.close()) { try? await Task.sleep(for: grace) }
        channel?.delegate = nil
        connection.delegate = nil
        connection.close()
    }

    struct Traffic: Sendable { var audioOut = 0, videoOut = 0, audioIn = 0, framesSent = 0, framesEncoded = 0, rtt: Double? = nil }
    func traffic() async -> Traffic {
        let report = await connection.statistics()
        var t = Traffic()
        for stat in report.statistics.values {
            let v = stat.values
            switch stat.type {
            case "outbound-rtp":
                let bytes = (v["bytesSent"] as? NSNumber)?.intValue ?? 0
                if (v["kind"] as? String) == "video" {
                    t.videoOut += bytes
                    t.framesSent += (v["framesSent"] as? NSNumber)?.intValue ?? 0
                    t.framesEncoded += (v["framesEncoded"] as? NSNumber)?.intValue ?? 0
                } else { t.audioOut += bytes }
            case "inbound-rtp":
                if (v["kind"] as? String) == "audio" { t.audioIn += (v["bytesReceived"] as? NSNumber)?.intValue ?? 0 }
            case "candidate-pair":
                if (v["nominated"] as? NSNumber)?.boolValue == true, let rtt = v["currentRoundTripTime"] as? NSNumber { t.rtt = rtt.doubleValue }
            default: break
            }
        }
        return t
    }

    // MARK: delegates
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open: signal(.channelOpen)
        case .closed: signal(.channelClosed)
        default: break
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary else { return }
        signal(.event(buffer.data))
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        switch newState {
        case .connected: signal(.connected)
        case .disconnected: signal(.disconnected)
        case .failed, .closed: signal(.failed)
        default: break
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
