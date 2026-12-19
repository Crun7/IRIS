#if targetEnvironment(simulator)
@testable import Iris
import XCTest
import WebRTC
import MWDATCore
import MWDATMockDevice


@MainActor
final class LiveLoopbackTests: XCTestCase {
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Synthetic frames straight into the peer: proves the software encoder
    /// and WebRTC deliver changing pictures at the planned rate.
    func testSoftwareEncoderDeliversFramesOverWebRTC() async throws {
        let server = LiveLoopbackServer()
        let peer = try LivePeer(video: true, fps: 6, factory: LivePeer.silent) { _ in }
        let offer = try await peer.offer()
        XCTAssertTrue(offer.contains("H264/90000"))
        XCTAssertFalse(offer.contains("VP8/90000"), "only the software H.264 encoder is offered")
        let plan = LivePlan(english: false, video: true, voice: "bailin")
        let answer = try await server.exchange(try plan.body(sdp: offer), video: true)
        try await peer.accept(answer.sdp)
        peer.setVideo(true)
        let start = now
        var index = 0
        while now - start < 5 {
            peer.submit(try Self.frame(index), time: now)
            index += 1
            try await Task.sleep(for: .milliseconds(40))
        }
        try await Task.sleep(for: .seconds(1))
        let traffic = await peer.traffic()
        print("LIVE LOOPBACK synthetic · submitted", peer.framesSubmitted, "· video bytes", traffic.videoOut,
              "· encode ms", LivePeer.encoders.stats.encodeMS)
        XCTAssertGreaterThanOrEqual(peer.framesSubmitted, 20, "about 6 fps of 20+ offered per second")
        XCTAssertLessThanOrEqual(peer.framesSubmitted, 36)
        let decoded = await server.received()
        print("LIVE LOOPBACK synthetic decoded", decoded)
        XCTAssertGreaterThanOrEqual(decoded.decoded, 20)
        XCTAssertEqual(decoded.width, 496, "cropped to multiples of 16, not scaled")
        XCTAssertEqual(decoded.height, 896)
        XCTAssertEqual(traffic.framesEncoded, decoded.decoded, "every encoded frame was decoded")
        XCTAssertEqual(decoded.decoder, "VideoToolbox")
        await peer.close()
        XCTAssertTrue(server.events.contains("session.close"))
    }

    /// The whole Live path with simulated glasses streaming real HEVC: DAT →
    /// software decode → software H.264 → WebRTC → decoded by the fake server,
    /// plus transcript, Dot handoff and the local "end call" command.
    func testMockGlassesCallEndsByVoice() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        defer { Task { await kit.disable() } }
        let mock = try kit.pairGlasses(model: .rayBanMeta)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Calibration", withExtension: "mp4"))
        kit.permissions.set(.camera, .granted)
        mock.powerOn()
        mock.don()
        try await Task.sleep(for: .seconds(1))
        mock.services.camera.setCameraFeed(fileURL: url)
        let video = VisualInput()
        defer { video.stop() }
        video.prepare(Wearables.shared)
        for _ in 0..<60 where !video.registered || !video.available { try await Task.sleep(for: .milliseconds(100)) }

        let server = LiveLoopbackServer()
        let call = LiveCall()
        call.usesSystemAudio = false
        call.factory = LivePeer.silent
        call.exchange = { body, wantsVideo in try await server.exchange(body, video: wantsVideo) }
        var dot: [String] = []
        call.onDotTask = { dot.append($0) }
        var plan = LivePlan(english: false, video: true, voice: "bailin")
        plan.minutes = 2
        call.start(plan, source: .glasses, video: video, connector: nil)
        for _ in 0..<200 where call.phase != .active {
            if call.phase == .idle { return XCTFail(call.notice ?? "ended early") }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(call.phase, .active, call.notice ?? video.status)
        XCTAssertEqual(call.activity, .standby, "talk mode starts in standby")
        let body = try XCTUnwrap(server.offers.first)
        let session = try XCTUnwrap((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["session"] as? [String: Any])
        XCTAssertEqual(session["model"] as? String, "gpt-live-1.2")
        try await Task.sleep(for: .seconds(4))
        print("LIVE LOOPBACK glasses · submitted", call.sink.current?.framesSubmitted ?? -1, "· encode ms", LivePeer.encoders.stats.encodeMS)
        let decoded = await server.received()
        print("LIVE LOOPBACK glasses decoded", decoded)
        XCTAssertGreaterThanOrEqual(decoded.decoded, 12, "glasses video reached the server and decoded")
        XCTAssertEqual(decoded.width % 16, 0)
        XCTAssertGreaterThan(decoded.height, decoded.width, "portrait first-person view")

        server.send(#"{"type":"session.resumed"}"#)
        server.send(#"{"type":"session.input_transcript.delta","event_id":"a","delta":"让Dot帮我查一下价格","start_ms":100,"end_ms":900}"#)
        server.send(#"{"type":"session.delegation.created","event_id":"b","offset_ms":1000,"delegation":{"id":"item_7","type":"delegation","target":"client"}}"#)
        server.send(#"{"type":"session.output_transcript.delta","event_id":"c","delta":"好的，已经存成草稿。","start_ms":1200,"end_ms":2000}"#)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(dot, ["帮我查一下价格"])
        XCTAssertTrue(server.events.contains("session.commentary.append"))
        XCTAssertEqual(call.transcript.lines.map(\.text), ["让Dot帮我查一下价格", "好的，已经存成草稿。"])

        server.send(#"{"type":"session.input_transcript.delta","event_id":"d","delta":"结束通话","start_ms":9000,"end_ms":9600}"#)
        for _ in 0..<50 where call.phase != .idle { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(call.phase, .idle)
        XCTAssertTrue(server.events.contains("session.close"))
        XCTAssertFalse(video.hasView, "the camera stops with the call")
        XCTAssertNil(video.liveFrames)
    }

    /// The fake server closing the session ends the call without another POST.
    func testServerCloseEndsWithoutRetry() async throws {
        let server = LiveLoopbackServer()
        let call = LiveCall()
        call.usesSystemAudio = false
        call.factory = LivePeer.silent
        call.exchange = { body, wantsVideo in try await server.exchange(body, video: wantsVideo) }
        let plan = LivePlan(english: true, video: false, voice: "marin")
        call.start(plan, source: .voice, video: VisualInput(), connector: nil)
        for _ in 0..<100 where call.phase != .active { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(call.phase, .active, call.notice ?? "")
        server.send(#"{"type":"session.closed","reason":"expired","usage":{"seconds":30}}"#)
        for _ in 0..<30 where call.phase != .idle { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(call.phase, .idle)
        XCTAssertEqual(server.offers.count, 1, "an ended session is never re-created")
        XCTAssertEqual(call.notice, String(iris: "Live reached its time limit."))
    }

    static func frame(_ index: Int, width: Int = 504, height: Int = 896) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &output) == kCVReturnSuccess,
              let buffer = output else { throw CocoaError(.featureUnsupported) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for row in 0..<height { for col in 0..<width { y[row * stride + col] = UInt8(truncatingIfNeeded: (col + row + index * 9) / 3 + 30) } }
        let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
#endif
