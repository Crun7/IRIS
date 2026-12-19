#if targetEnvironment(simulator)
@testable import Iris
import UIKit
import XCTest
import AVFAudio

@MainActor final class SightTests:XCTestCase {
    func photo(_ name:String) throws -> CGImage {
        let file = try XCTUnwrap(Bundle(for:Self.self).url(forResource:name,withExtension:"jpg"))
        return try XCTUnwrap(UIImage(contentsOfFile:file.path)?.cgImage)
    }
    func testRealAngledSignAndUnrelatedClock() async throws {
        let sign = try photo("metro")
        let clock = try photo("clock")
        let start = ProcessInfo.processInfo.systemUptime
        let readings = await Task.detached(priority:.utility) {
            (SceneSamples.readText(sign,target:"Way out"),SceneSamples.readText(clock,target:"Way out"),
             SceneSamples.readText(sign,target:"出口"))
        }.value
        let street = try XCTUnwrap(readings.0)
        let other = try XCTUnwrap(readings.1)
        print("Vision local sample",street.map{String($0.prefix(16))},other.count,"lines. Seconds for both",
              ProcessInfo.processInfo.systemUptime-start)
        XCTAssertTrue(street.contains{SignText.matches("Way out",line:$0)},street.description)
        let bilingual = try XCTUnwrap(readings.2)
        XCTAssertTrue(bilingual.contains{SignText.matches("出口",line:$0)})
        XCTAssertFalse(other.contains{SignText.matches("Way out",line:$0)})
        let signMap = SceneSamples.summarize(sign)
        XCTAssertEqual(signMap.distance(to:SceneSamples.summarize(sign)),0)
        XCTAssertGreaterThan(signMap.distance(to:SceneSamples.summarize(clock)),0.05)
    }
    func testDelayedFrameAndTimeoutCannotSignalANewWatch() throws {
        var time = 10.0
        let tools = LiveTools(clock:{time})
        var signals = [String]()
        var expires = 0
        tools.onMatch = { signals.append($0) }
        tools.onExpiry = { expires += 1 }
        tools.begin(target:"B12",source:.glasses)
        let first = try XCTUnwrap(tools.watch)
        tools.observe(["B12"],frame:10,source:.glasses,id:first.id)
        time = 11
        tools.begin(target:"A1",source:.phone)
        let second = try XCTUnwrap(tools.watch)
        tools.observe(["B12"],frame:11,source:.glasses,id:first.id)
        tools.observe(["A1"],frame:11,source:.glasses,id:second.id)
        time = 12
        tools.observe(["A1"],frame:12,source:.phone,id:second.id)
        XCTAssertTrue(signals.isEmpty)
        time = 13
        tools.observe(["A1"],frame:13,source:.phone,id:second.id)
        XCTAssertEqual(signals,["A1"])
        XCTAssertNil(tools.watch)
        tools.begin(target:"7号出口",source:.phone)
        let third = try XCTUnwrap(tools.watch)
        time += 120
        tools.observe(["7号出口"],frame:time,source:.phone,id:third.id)
        XCTAssertNil(tools.watch)
        XCTAssertEqual(expires,1)
        XCTAssertEqual(signals,["A1"])
        tools.clear()
        XCTAssertNil(tools.notice)
    }
    func testPendingCameraWorkIsIsolatedByClear() async throws {
        var time = 5.0
        let tools = LiveTools(clock:{time})
        let image = UIImage(cgImage:try photo("metro"))
        let frame = Snapshot(jpeg:Data([1]),time:time,source:.glasses)
        let picture = Picture(sample:frame,preview:image,size:image.size)
        tools.offer(picture,remember:true)
        time += 1
        tools.clear()
        try await Task.sleep(for:.milliseconds(110))
        tools.offer(picture,remember:true)
        try await Task.sleep(for:.milliseconds(90))
        XCTAssertEqual(tools.frameCount,0)
        let next = Picture(sample:Snapshot(jpeg:Data([2]),time:6,source:.glasses),preview:image,size:image.size)
        tools.offer(next,remember:true)
        for _ in 0..<25 where tools.frameCount == 0 { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(tools.frameCount,1)
        tools.clear()
        XCTAssertEqual(tools.frameCount,0)
    }
    func testPlaybackPrivacyByOutput() {
        XCTAssertTrue(LocalReader.allowed(.bluetoothA2DP,allowSpeaker:false))
        XCTAssertTrue(LocalReader.allowed(.bluetoothHFP,allowSpeaker:false))
        XCTAssertFalse(LocalReader.allowed(.builtInSpeaker,allowSpeaker:false))
        XCTAssertTrue(LocalReader.allowed(.builtInSpeaker,allowSpeaker:true))
        XCTAssertFalse(LocalReader.allowed(.airPlay,allowSpeaker:true))
    }
}
#endif
