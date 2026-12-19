import Foundation
import WebRTC

/// A silent audio device: the loopback "server" never opens a microphone.
final class LiveSilentAudio: NSObject, RTCAudioDevice {
    var deviceInputSampleRate: Double { 48000 }
    var inputIOBufferDuration: TimeInterval { 0.01 }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { 0 }
    var deviceOutputSampleRate: Double { 48000 }
    var outputIOBufferDuration: TimeInterval { 0.01 }
    var outputNumberOfChannels: Int { 1 }
    var outputLatency: TimeInterval { 0 }
    private(set) var isInitialized = false
    private(set) var isPlayoutInitialized = false
    private(set) var isPlaying = false
    private(set) var isRecordingInitialized = false
    private(set) var isRecording = false
    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool { isInitialized = true; return true }
    func terminateDevice() -> Bool { isInitialized = false; return true }
    func initializePlayout() -> Bool { isPlayoutInitialized = true; return true }
    func startPlayout() -> Bool { isPlaying = true; return true }
    func stopPlayout() -> Bool { isPlaying = false; return true }
    func initializeRecording() -> Bool { isRecordingInitialized = true; return true }
    func startRecording() -> Bool { isRecording = true; return true }
    func stopRecording() -> Bool { isRecording = false; return true }
}

extension LivePeer {
    /// Software video encoder, no microphone or speaker: for tests and demos.
    static let silent: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: LivePeer.encoders, decoderFactory: RTCDefaultVideoDecoderFactory(),
                                        audioDevice: LiveSilentAudio())
    }()
}

/// An in-process stand-in for GPT-Live: answers the offer, receives and
/// decodes the video and speaks the "oai-events" protocol. Used by the
/// offline self-test and the unit tests. Never touches the network.
final class LiveLoopbackServer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(),
                                        audioDevice: LiveSilentAudio())
    }()
    private(set) var connection: RTCPeerConnection?
    private let lock = NSLock()
    private var channel: RTCDataChannel?
    private var received: [String] = []
    private(set) var offers: [Data] = []

    var events: [String] { lock.withLock { received } }

    func exchange(_ body: Data, video: Bool) async throws -> LiveAnswer {
        lock.withLock { offers.append(body) }
        guard let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let offer = (json["transport"] as? [String: Any])?["sdp"] as? String else { throw LiveFailure.negotiation }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else { throw LiveFailure.negotiation }
        connection = pc
        try await pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer))
        let voice = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "server-voice")
        for transceiver in pc.transceivers where transceiver.mediaType == .audio {
            transceiver.sender.track = voice
            var error: NSError?
            transceiver.setDirection(.sendRecv, error: &error)
        }
        let answer = try await pc.answer(for: constraints)
        try await pc.setLocalDescription(answer)
        for _ in 0..<60 where pc.iceGatheringState != .complete { try await Task.sleep(for: .milliseconds(50)) }
        let reply = try JSONSerialization.data(withJSONObject: [
            "session": ["id": "live_loopback"], "transport": ["type": "webrtc", "sdp": pc.localDescription?.sdp ?? ""]
        ])
        return try LiveAnswer.parse(reply, status: 201, video: video)
    }

    func send(_ json: String) {
        lock.withLock { channel }?.sendData(RTCDataBuffer(data: Data(json.utf8), isBinary: false))
    }

    struct Received: Sendable { var frames = 0, decoded = 0, keys = 0, bytes = 0, width = 0, height = 0, decoder = "" }
    func received() async -> Received {
        guard let connection else { return Received() }
        let report = await connection.statistics()
        var r = Received()
        for stat in report.statistics.values where stat.type == "inbound-rtp" && (stat.values["kind"] as? String) == "video" {
            let v = stat.values
            r.frames = (v["framesReceived"] as? NSNumber)?.intValue ?? 0
            r.decoded = (v["framesDecoded"] as? NSNumber)?.intValue ?? 0
            r.keys = (v["keyFramesDecoded"] as? NSNumber)?.intValue ?? 0
            r.bytes = (v["bytesReceived"] as? NSNumber)?.intValue ?? 0
            r.width = (v["frameWidth"] as? NSNumber)?.intValue ?? 0
            r.height = (v["frameHeight"] as? NSNumber)?.intValue ?? 0
            r.decoder = v["decoderImplementation"] as? String ?? ""
        }
        return r
    }

    func close() { connection?.close(); connection = nil }

    func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        lock.withLock { channel = dataChannel }
        dataChannel.delegate = self
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .open { send(#"{"type":"session.started","session":{"id":"live_loopback"}}"#) }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let type = (try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any])?["type"] as? String ?? "?"
        lock.withLock { received.append(type) }
    }
    func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}

#if DEBUG && targetEnvironment(simulator)
/// Simulator-only: a voice Live call against the loopback server with a short
/// scripted exchange, for screenshots and UI tests. No network, no key.
@MainActor
enum LiveDemo {
    static func run(_ call: ConversationSession) async {
        let live = call.liveCall
        let server = LiveLoopbackServer()
        live.usesSystemAudio = false
        live.factory = LivePeer.silent
        live.exchange = { body, video in try await server.exchange(body, video: video) }
        call.sheet = .liveCall
        let english = call.prefs.english
        var plan = call.liveSettings.plan(english: english)
        plan.video = false
        live.start(plan, source: .voice, video: call.video, connector: nil)
        for _ in 0..<80 where live.phase != .active { try? await Task.sleep(for: .milliseconds(100)) }
        let lines = english ?
            [("in", "Which of these two is the decaf?"), ("out", "The one on the left. Its lid says decaf in small letters."),
             ("in", "And the price?"), ("out", "I can't read a price from here. Hold the cup a little closer.")] :
            [("in", "这两杯哪杯是低因的？"), ("out", "左边那杯，杯盖上用小字写着低因。"),
             ("in", "多少钱？"), ("out", "这个角度看不到价格，把杯子再拿近一点。")]
        var ms = 0
        for (who, text) in lines {
            try? await Task.sleep(for: .milliseconds(500))
            let type = who == "in" ? "session.input_transcript.delta" : "session.output_transcript.delta"
            let json = try? JSONSerialization.data(withJSONObject: ["type": type, "event_id": "demo", "delta": text, "start_ms": ms, "end_ms": ms + 900])
            server.send(String(decoding: json ?? Data(), as: UTF8.self))
            ms += 2500
        }
        server.send(#"{"type":"session.resumed"}"#)
    }
}
#endif
