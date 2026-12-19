import Foundation
import AVFoundation
import VideoToolbox
import UIKit
import WebRTC

/// Offline check of the whole Live media path on a real iPhone, for the case
/// that matters: app in the background and the phone locked. No glasses, no
/// network, no API key and no cost.
///
/// HEVC like the glasses send is made once in the foreground, then fed in a
/// loop through the same software decoder, software H.264 encoder and WebRTC
/// peer a call uses, to an in-process loopback "server". Every two seconds a
/// line goes to Documents/live-selftest.jsonl, including whether iOS reports
/// protected data as unavailable (the phone is locked).
///
/// Start: launch with `--live-selftest` (optionally `--live-selftest-seconds=180`).
@MainActor
final class LiveSelfTest {
    static let shared = LiveSelfTest()
    private var running = false
    private let decoded = Counter()
    private let fed = Counter()
    private var observers: [NSObjectProtocol] = []
    private let watcher = AudioWatcher()

    static var requested: Int? {
        let args = CommandLine.arguments
        guard args.contains("--live-selftest") else { return nil }
        let value = args.first { $0.hasPrefix("--live-selftest-seconds=") }?.split(separator: "=").last.flatMap { Int($0) }
        return min(900, max(20, value ?? 150))
    }

    static var log: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("live-selftest.jsonl")
    }

    func run(seconds: Int) async {
        guard !running else { return }
        running = true
        defer { running = false }
        try? FileManager.default.removeItem(at: Self.log)
        FileManager.default.createFile(atPath: Self.log.path, contents: nil,
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        write(["event": "start", "seconds": seconds, "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""])
        guard await AVAudioApplication.requestRecordPermission() else { write(["event": "fail", "reason": "microphone permission"]); return }
        let samples = Self.makeHEVC(count: 45)
        guard samples.count >= 15 else { write(["event": "fail", "reason": "could not make HEVC samples"]); return }

        // Same audio set-up as a call; the recording microphone keeps iOS from
        // suspending the app once it is in the background.
        let rtc = RTCAudioSession.sharedInstance()
        rtc.useManualAudio = true
        rtc.isAudioEnabled = false
        rtc.lockForConfiguration()
        try? rtc.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try? rtc.setActive(true)
        rtc.unlockForConfiguration()

        watch()
        let server = LiveLoopbackServer()
        let peer: LivePeer
        do {
            peer = try LivePeer(video: true, fps: 6) { _ in }
            let offer = try await peer.offer()
            let plan = LivePlan(english: false, video: true, voice: "bailin")
            let answer = try await server.exchange(try plan.body(sdp: offer), video: true)
            try await peer.accept(answer.sdp)
        } catch {
            write(["event": "fail", "reason": "\(error)"])
            return
        }
        for _ in 0..<50 where peer.connection.connectionState != .connected { try? await Task.sleep(for: .milliseconds(100)) }
        rtc.isAudioEnabled = true
        peer.setMicrophone(true)
        peer.setVideo(true)

        let decoded = self.decoded, fed = self.fed
        decoded.reset(); fed.reset()
        let sampler = FrameSampler(source: .glasses, live: { frame in
            decoded.add()
            peer.submit(frame.pixels, time: frame.time)
        }, send: { _ in })
        // Feed at the glasses' Live rate (15 fps) from a background queue.
        let queue = DispatchQueue(label: "iris.selftest.feed", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let feed = SampleLoop(samples)
        timer.schedule(deadline: .now(), repeating: .milliseconds(66))
        timer.setEventHandler { sampler.accept(feed.next()); fed.add() }
        timer.resume()

        let start = ProcessInfo.processInfo.systemUptime
        let cpuStart = Self.cpuSeconds()
        var lockedSeen = 0, backgroundSeen = 0
        while ProcessInfo.processInfo.systemUptime - start < Double(seconds) {
            try? await Task.sleep(for: .seconds(2))
            let traffic = await peer.traffic()
            let got = await server.received()
            let state = UIApplication.shared.applicationState
            let locked = !UIApplication.shared.isProtectedDataAvailable
            if locked { lockedSeen += 1 }
            if state == .background { backgroundSeen += 1 }
            let stats = LivePeer.encoders.stats
            write([
                "t": Int(ProcessInfo.processInfo.systemUptime - start),
                "app": state == .active ? "active" : state == .inactive ? "inactive" : "background",
                "locked": locked,
                "thermal": ProcessInfo.processInfo.thermalState.rawValue,
                "cpu": (Self.cpuSeconds() - cpuStart) * 1000 / max(1, (ProcessInfo.processInfo.systemUptime - start) * 1000),
                "fedHEVC": fed.value, "decodedHEVC": decoded.value, "submitted": peer.framesSubmitted,
                "encoded": stats.frames, "encodeMS": (stats.encodeMS * 10).rounded() / 10, "encoderFailures": stats.failures,
                "videoBytesSent": traffic.videoOut, "audioBytesSent": traffic.audioOut,
                "serverFramesReceived": got.frames, "serverFramesDecoded": got.decoded, "size": "\(got.width)x\(got.height)",
                "route": AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "",
                "rtcActive": rtc.isActive, "rtcEnabled": rtc.isAudioEnabled,
                "otherAudio": AVAudioSession.sharedInstance().isOtherAudioPlaying
            ])
        }
        timer.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        RTCAudioSession.sharedInstance().remove(watcher)
        await peer.close(grace: .milliseconds(300))
        server.close()
        rtc.isAudioEnabled = false
        rtc.lockForConfiguration()
        try? rtc.setActive(false)
        rtc.unlockForConfiguration()
        write(["event": "done", "lockedSamples": lockedSeen, "backgroundSamples": backgroundSeen,
               "decodedHEVC": decoded.value, "encoded": LivePeer.encoders.stats.frames, "closeSent": server.events.contains("session.close")])
    }

    /// Every app-state and audio-session event, written the moment it happens.
    private func watch() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification,
            UIApplication.protectedDataWillBecomeUnavailableNotification, UIApplication.protectedDataDidBecomeAvailableNotification,
            AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
            AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification,
            AVAudioSession.silenceSecondaryAudioHintNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let info = (note.userInfo ?? [:]).reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
                Task { @MainActor in self?.write(["event": note.name.rawValue, "info": info]) }
            })
        }
        watcher.log = { [weak self] text in Task { @MainActor in self?.write(["event": "rtc." + text]) } }
        RTCAudioSession.sharedInstance().add(watcher)
    }

    private func write(_ line: [String: Any]) {
        var body = line
        body["at"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let handle = try? FileHandle(forWritingTo: Self.log) else { return }
        handle.seekToEndOfFile()
        handle.write(data + Data("\n".utf8))
        try? handle.close()
    }

    /// Process CPU time in seconds, user plus system, all threads.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// A short HEVC clip shaped like the glasses' Live stream (540×960, one
    /// key frame a second), encoded once while the app is in the foreground.
    static func makeHEVC(count: Int, width: Int = 540, height: Int = 960) -> [CMSampleBuffer] {
        var session: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
                                         encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &session) == noErr,
              let session else { return [] }
        defer { VTCompressionSessionInvalidate(session) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 15 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: 900_000 as CFNumber)
        let out = SampleBox()
        for index in 0..<count {
            var buffer: CVPixelBuffer?
            let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &buffer) == kCVReturnSuccess,
                  let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for row in 0..<height { for col in 0..<width {
                y[row * stride + col] = UInt8(truncatingIfNeeded: (col / 3 + row / 4 + index * 7) % 200 + 30)
            }}
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(index), timescale: 15)
            VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
                                            frameProperties: index == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil,
                                            infoFlagsOut: nil) { status, _, sample in
                if status == noErr, let sample { out.append(sample) }
            }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        return out.values
    }
}

private final class SampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CMSampleBuffer] = []
    func append(_ s: CMSampleBuffer) { lock.withLock { items.append(s) } }
    var values: [CMSampleBuffer] { lock.withLock { items } }
}

private final class SampleLoop: @unchecked Sendable {
    private let samples: [CMSampleBuffer]
    private var index = 0
    init(_ samples: [CMSampleBuffer]) { self.samples = samples }
    func next() -> CMSampleBuffer {
        defer { index = (index + 1) % samples.count }
        return samples[index]
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    func reset() { lock.withLock { count = 0 } }
    var value: Int { lock.withLock { count } }
}

/// WebRTC's own view of the audio session, for the self-test log.
final class AudioWatcher: NSObject, RTCAudioSessionDelegate, @unchecked Sendable {
    var log: ((String) -> Void)?
    func audioSessionDidBeginInterruption(_ session: RTCAudioSession) { log?("interruptionBegan") }
    func audioSessionDidEndInterruption(_ session: RTCAudioSession, shouldResumeSession: Bool) { log?("interruptionEnded resume=\(shouldResumeSession)") }
    func audioSessionDidChangeRoute(_ session: RTCAudioSession, reason: AVAudioSession.RouteChangeReason, previousRoute: AVAudioSessionRouteDescription) {
        log?("route reason=\(reason.rawValue)")
    }
    func audioSessionMediaServerTerminated(_ session: RTCAudioSession) { log?("mediaServerTerminated") }
    func audioSessionMediaServerReset(_ session: RTCAudioSession) { log?("mediaServerReset") }
    func audioSession(_ session: RTCAudioSession, didChangeCanPlayOrRecord canPlayOrRecord: Bool) { log?("canPlayOrRecord=\(canPlayOrRecord)") }
    func audioSessionDidStartPlayOrRecord(_ session: RTCAudioSession) { log?("startPlayOrRecord") }
    func audioSessionDidStopPlayOrRecord(_ session: RTCAudioSession) { log?("stopPlayOrRecord") }
    func audioSession(_ audioSession: RTCAudioSession, didDetectPlayoutGlitch totalNumberOfGlitches: Int64) {}
    func audioSession(_ audioSession: RTCAudioSession, audioUnitStartFailedWithError error: any Error) { log?("audioUnitStartFailed \(error)") }
}
