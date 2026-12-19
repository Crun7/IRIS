@testable import Iris
import XCTest
import AVFoundation

private final class VoiceStub: SpeechProducer, @unchecked Sendable {
    struct Job {
        let ticket:SpeechTicket
        let deliver:@MainActor @Sendable (SpeechEvent)->Void
    }
    private let lock = NSLock()
    private var requests:[Job] = []
    var jobs:[Job] { lock.withLock { requests } }
    func enqueue(_ text:String,ticket:SpeechTicket,deliver:@escaping @MainActor @Sendable (SpeechEvent)->Void) {
        lock.withLock { requests.append(Job(ticket:ticket,deliver:deliver)) }
    }
}

@MainActor final class SerenaTests: XCTestCase {
    func testSelectedDefaultsAndStoredChoice() throws {
        let name = "serena.test."+UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { store.removePersistentDomain(forName:name) }
        store.set(0.5,forKey:"speed")
        XCTAssertEqual(SpeechPace.read(store,serena:true),.brisk)
        XCTAssertEqual(SpeechPace.read(store,serena:true).rawValue,1.25)
        store.set(2.0,forKey:"playbackMultiplier")
        XCTAssertEqual(SpeechPace.read(store,serena:true),.double)
    }
    func testCancellationBeforeFirstBlockAndLateErrorsAreIsolated() async {
        let provider = VoiceStub()
        var audible = [String](), failures = [String](), ended = 0
        var callbacks = [@Sendable ()->Void]()
        let playback = SerenaPlayback(producer:provider,play:{ _,end in callbacks.append(end); return true },reset:{})
        playback.onStart = { audible.append($0) }
        playback.onError = { failures.append($0) }
        playback.onEnd = { ended += 1 }
        playback.speak("上一个问题")
        XCTAssertTrue(playback.busy)
        playback.stop()
        playback.speak("最新的一句")
        let old = provider.jobs[0], new = provider.jobs[1]
        XCTAssertTrue(old.ticket.cancelled)
        old.deliver(.audio([0.1]))
        old.deliver(.failure(.stopped))
        old.deliver(.finished)
        XCTAssertTrue(callbacks.isEmpty && failures.isEmpty && audible.isEmpty)
        XCTAssertTrue(playback.busy)
        new.deliver(.audio([0.2]))
        new.deliver(.finished)
        XCTAssertEqual(audible,["最新的一句"])
        XCTAssertTrue(playback.busy)
        XCTAssertEqual(ended,0)
        callbacks.first?()
        await Task.yield()
        XCTAssertFalse(playback.busy)
        XCTAssertEqual(ended,1)
    }
    func testTwoUtterancesAndOutOfOrderCompletion() async {
        let provider = VoiceStub()
        var audible = [String](), ended = 0
        var callbacks = [@Sendable ()->Void]()
        let playback = SerenaPlayback(producer:provider,play:{ _,end in callbacks.append(end); return true },reset:{})
        playback.onStart = { audible.append($0) }
        playback.onEnd = { ended += 1 }
        playback.speak("第一句")
        playback.speak("第二句")
        let a = provider.jobs[0], b = provider.jobs[1]
        a.deliver(.audio([0.2]))
        a.deliver(.audio([0.3]))
        a.deliver(.finished)
        b.deliver(.audio([0.1]))
        XCTAssertEqual(audible,["第一句"])
        callbacks[1]()
        await Task.yield()
        XCTAssertEqual(audible,["第一句"])
        callbacks[0]()
        await Task.yield()
        XCTAssertEqual(audible,["第一句","第二句"])
        callbacks[2]()
        await Task.yield()
        XCTAssertTrue(playback.busy)
        b.deliver(.finished)
        b.deliver(.finished)
        XCTAssertFalse(playback.busy)
        XCTAssertEqual(ended,1)
    }
    func testStoppedTailDoesNotEndNextReply() async {
        let provider = VoiceStub()
        var ended = 0, resets = 0
        var callbacks = [@Sendable ()->Void]()
        let playback = SerenaPlayback(producer:provider,play:{ _,end in callbacks.append(end); return true },reset:{resets += 1})
        playback.onEnd = { ended += 1 }
        playback.speak("前一段")
        provider.jobs[0].deliver(.audio([0.3]))
        playback.stop()
        playback.speak("插话后")
        provider.jobs[1].deliver(.audio([0.1]))
        provider.jobs[1].deliver(.finished)
        callbacks[0]()
        await Task.yield()
        XCTAssertTrue(playback.busy)
        XCTAssertEqual(resets,1)
        XCTAssertEqual(ended,0)
        callbacks[1]()
        await Task.yield()
        XCTAssertEqual(ended,1)
    }
    func testLostRouteNeverSchedulesLaterAudio() {
        let provider = VoiceStub()
        var failures = 0, calls = 0
        let playback = SerenaPlayback(producer:provider,play:{ _,_ in calls += 1; return false },reset:{})
        playback.onError = { _ in failures += 1 }
        playback.speak("设备已断线")
        let job = provider.jobs[0]
        job.deliver(.audio([0.3]))
        job.deliver(.audio([0.4]))
        job.deliver(.finished)
        XCTAssertTrue(job.ticket.cancelled)
        XCTAssertFalse(playback.busy)
        XCTAssertEqual(calls,1)
        XCTAssertEqual(failures,1)
    }
    func testHungGenerationFailsOnce() async throws {
        let provider = VoiceStub()
        var failures = 0
        let playback = SerenaPlayback(producer:provider,timeout:.milliseconds(45),play:{ _,_ in true },reset:{})
        playback.onError = { _ in failures += 1 }
        playback.speak("超时")
        try await Task.sleep(for:.milliseconds(170))
        XCTAssertTrue(provider.jobs[0].ticket.cancelled)
        provider.jobs[0].deliver(.failure(.empty))
        XCTAssertEqual(failures,1)
        XCTAssertFalse(playback.busy)
    }
    func testCancellationWakesBlockedProducer() async throws {
        let ticket = SpeechTicket(capacity:4)
        try ticket.reserve(4)
        let worker = Task.detached { () -> Bool in
            do { try ticket.reserve(1); return false } catch is CancellationError { return true } catch { return false }
        }
        try await Task.sleep(for:.milliseconds(25))
        ticket.cancel()
        let cancelled = await worker.value
        XCTAssertTrue(cancelled)
        XCTAssertThrowsError(try ticket.reserve(5))
    }
    func testRejectsPartialVoicePackage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try SerenaFiles.verify(root,cancelled:{false}))
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        try Data(repeating:1,count:6058).write(to:root.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try SerenaFiles.verify(root,cancelled:{false})) { e in
            XCTAssertEqual(e as? SerenaFailure,.invalid)
        }
        XCTAssertThrowsError(try SerenaTokenizer(url:root.appendingPathComponent("config.json")))
    }
    func testOfflineTimePitchDurationAndReset() throws {
        for speed in SpeechPace.allCases {
            let engine = AVAudioEngine()
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:24000,channels:1))
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:480)
            let output = try SerenaOutput(engine:engine,speed:speed)
            engine.prepare()
            try engine.start()
            defer { engine.stop() }
            var seed:UInt32 = 42
            let noise = (0..<48000).map { _ -> Float in
                seed = 1664525 &* seed &+ 1013904223
                return Float(seed >> 16)/327680 - 0.1
            }
            XCTAssertTrue(output.schedule(noise,completion:{}))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:480))
            var audible = 0
            for _ in 0..<135 {
                let status = try engine.renderOffline(480,to:buffer)
                if status == .success,let samples = buffer.floatChannelData?[0] {
                    if (0..<Int(buffer.frameLength)).contains(where:{abs(samples[$0]) > 0.001}) { audible += 1 }
                }
            }
            let seconds = Double(audible)*0.02
            print("PACE",speed.label,seconds)
            XCTAssertEqual(seconds,2/speed.rawValue,accuracy:0.16)
            output.reset()
        }
    }
}
