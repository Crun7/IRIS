#if targetEnvironment(simulator)
@testable import Iris
import XCTest
import AVFoundation
import MWDATCore
import MWDATMockDevice
import UIKit
import SwiftUI

private final class SampleCount: @unchecked Sendable {
    private let lock = NSLock()
    private var times = [Double]()
    func add(_ picture: Picture) { lock.withLock { times.append(picture.sample.time) } }
    var values: [Double] { lock.withLock { times } }
}

@MainActor
final class PreviewTests: XCTestCase {
    private func frame(_ value: UInt8, width: Int = 320, height: Int = 480) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,attributes,&output),kCVReturnSuccess)
        let buffer = try XCTUnwrap(output)
        CVPixelBufferLockBaseAddress(buffer,[])
        memset(CVPixelBufferGetBaseAddress(buffer)!,Int32(value),CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer,[])
        return buffer
    }
    private func surface(_ feed: PreviewFeed) throws -> PreviewSurface {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = try XCTUnwrap(scene.windows.first { $0.isKeyWindow })
        let view = PreviewSurface(frame:CGRect(x:0,y:40,width:198,height:282))
        root.addSubview(view)
        view.bind(feed)
        return view
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    func testSlotKeepsOnlyLatestAndRejectsExpiredAndDetachedFrames() throws {
        let feed = PreviewFeed()
        let white = try frame(255), grey = try frame(120)
        feed.offer(.init(pixels:white,time:2))
        feed.offer(.init(pixels:grey,time:2.01))
        XCTAssertTrue(feed.consume(at:2.02)?.pixels === grey)
        XCTAssertNil(feed.consume(at:2.03))
        feed.offer(.init(pixels:white,time:3))
        XCTAssertNil(feed.consume(at:3.9))
        feed.offer(.init(pixels:grey,time:4))
        feed.clear(close:true)
        feed.offer(.init(pixels:white,time:4.1))
        XCTAssertNil(feed.consume(at:4.11))
    }
    func testPhonePreviewKeepsUpWithoutEncodingEveryFrame() async throws {
        let count = SampleCount()
        let sampler = FrameSampler(source:.phone) { count.add($0) }
        let feed = sampler.preview
        let screen = try surface(feed)
        defer { screen.removeFromSuperview() }
        let pixels = try [frame(255,width:720,height:1280),frame(100,width:720,height:1280)]
        let display = try XCTUnwrap(screen.layer as? AVSampleBufferDisplayLayer)
        var observed = Set<UInt8>()
        let start = now
        for i in 0..<90 {
            let delay = start + Double(i)/30 - now
            if delay > 0 { try await Task.sleep(for:.seconds(delay)) }
            let p = pixels[i%2]
            let format = try CMVideoFormatDescription(imageBuffer:p)
            let timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),
                presentationTimeStamp:CMTime(value:CMTimeValue(i),timescale:30),decodeTimeStamp:.invalid)
            sampler.accept(try CMSampleBuffer(imageBuffer:p,formatDescription:format,sampleTiming:timing))
            if let current = display.sampleBufferRenderer.displayedPixelBuffer() {
                CVPixelBufferLockBaseAddress(current,.readOnly)
                if let address = CVPixelBufferGetBaseAddress(current) {
                    observed.insert(address.load(as:UInt8.self))
                }
                CVPixelBufferUnlockBaseAddress(current,.readOnly)
            }
        }
        try await Task.sleep(for:.milliseconds(90))
        let duration = now - start
        let times = count.values
        print("PREVIEW PHONE · inputs 90 · submitted",screen.submitted,"· seconds",duration,"· JPEG",times.count)
        XCTAssertGreaterThanOrEqual(screen.submitted,70)
        XCTAssertLessThanOrEqual(screen.submitted,90)
        XCTAssertTrue((4...9).contains(times.count))
        XCTAssertTrue(zip(times,times.dropFirst()).allSatisfy { $1 - $0 >= 0.42 })
        XCTAssertFalse(screen.isHidden)
        XCTAssertGreaterThanOrEqual(observed.count,2,"The displayed image must change, not just the frame counter")
        XCTAssertNotNil(display.sampleBufferRenderer.displayedPixelBuffer(),"Renderer should have an actual picture")
        XCTAssertEqual(feed.still()?.size.width,720)
        feed.clear(close:true)
        XCTAssertTrue(screen.isHidden)
        XCTAssertNil(feed.still())
    }

    func testPhotoPreviewWithRecallAndLiveText() async throws {
        let file = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"metro",withExtension:"jpg"))
        let sign = try XCTUnwrap(UIImage(contentsOfFile:file.path)?.cgImage)
        let pixels = try frame(0,width:sign.width,height:sign.height)
        CIContext().render(CIImage(cgImage:sign),to:pixels)
        let format = try CMVideoFormatDescription(imageBuffer:pixels)
        let sight = LiveTools()
        var signalled = false
        sight.onMatch = { _ in signalled = true }
        let count = SampleCount()
        let sampler = FrameSampler(source:.phone) { input in
            count.add(input)
            Task { @MainActor in
                if sight.watch != nil { sight.offer(input,remember:true) }
            }
        }
        let screen = try surface(sampler.preview)
        defer { sight.clear(); screen.removeFromSuperview() }
        var results = [Int]()
        for active in [false,true] {
            if active { sight.begin(target:"Exit 7",source:.phone) }
            let initial = screen.submitted
            let start = now
            for i in 0..<120 {
                let delay = start + Double(i)/30 - now
                if delay > 0 { try await Task.sleep(for:.seconds(delay)) }
                let timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),
                    presentationTimeStamp:CMTime(value:CMTimeValue(i+(active ? 120 : 0)),timescale:30),decodeTimeStamp:.invalid)
                sampler.accept(try CMSampleBuffer(imageBuffer:pixels,formatDescription:format,sampleTiming:timing))
            }
            try await Task.sleep(for:.milliseconds(75))
            let delivered = screen.submitted-initial
            print("PREVIEW SIGN · OCR and recall",active,"frames",delivered,"seconds",now-start,
                  "samples",sight.frameCount)
            results.append(delivered)
            XCTAssertGreaterThanOrEqual(delivered,92)
            XCTAssertNotNil(sampler.preview.still())
        }
        XCTAssertNotNil(sight.watch?.lastSample)
        XCTAssertGreaterThanOrEqual(sight.frameCount,2)
        XCTAssertFalse(signalled,"Way out alone does not establish the exit number")
        XCTAssertGreaterThanOrEqual(results[1],results[0]-18)
        XCTAssertLessThanOrEqual(count.values.count,21)
    }

    func testGlassesHEVCWithRecallAndLiveText() async throws {
        try await glassesPreview(withSearch:true)
    }

    func testGlassesHEVCPreviewAndDetach() async throws {
        try await glassesPreview(withSearch:false)
    }

    private func glassesPreview(withSearch:Bool) async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        do {
            let mock = try kit.pairGlasses(model:.rayBanMeta)
            let url = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"Calibration",withExtension:"mp4"))
            kit.permissions.set(.camera,.granted)
            mock.powerOn()
            mock.don()
            try await Task.sleep(for:.seconds(1))
            mock.services.camera.setCameraFeed(fileURL:url)
            let video = VisualInput()
            defer { video.stop() }
            video.prepare(Wearables.shared)
            for _ in 0..<60 where !video.registered || !video.available { try await Task.sleep(for:.milliseconds(100)) }
            try await video.requestAccess(.glasses)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene:scene)
            let host = UIHostingController(rootView:LiveLens().environmentObject(video).environment(\.scenePhase,.active))
            window.rootViewController = host
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let tools = LiveTools()
            defer { tools.clear() }
            if withSearch {
                tools.begin(target:"Exit 7",source:.glasses)
                video.onSceneSample = { [weak tools] frame in tools?.offer(frame,remember:true) }
            }
            try video.start(.glasses)
            for _ in 0..<100 where !video.hasView || video.preview?.surface == nil { try await Task.sleep(for:.milliseconds(80)) }
            XCTAssertTrue(video.hasView,video.status)
            let feed = try XCTUnwrap(video.preview)
            let screen = try XCTUnwrap(feed.surface)
            XCTAssertGreaterThan(screen.bounds.width,0)
            let initial = screen.submitted
            let start = now
            try await Task.sleep(for:.seconds(3))
            let frames = screen.submitted - initial
            print("PREVIEW GLASSES · submitted",frames,"· seconds",now-start,"· last second",screen.recentCount,
                  "OCR and recall",withSearch,"samples",tools.frameCount)
            if withSearch {
                // A brand-new simulator loads the text recognizer slowly the first time.
                for _ in 0..<100 where tools.frameCount < 1 { try await Task.sleep(for:.milliseconds(100)) }
                XCTAssertGreaterThanOrEqual(tools.frameCount,1)
                XCTAssertNotNil(tools.watch?.lastSample)
                tools.clear()
            }
            XCTAssertGreaterThanOrEqual(frames,48)
            XCTAssertNotNil(video.currentStill())
            let display = try XCTUnwrap(screen.layer as? AVSampleBufferDisplayLayer)
            XCTAssertNotNil(display.sampleBufferRenderer.displayedPixelBuffer())
            try await video.releaseDuringReply()
            XCTAssertNil(video.preview)
            XCTAssertNil(feed.still())
            XCTAssertTrue(screen.isHidden)
            video.resumeAfterReply()
            for _ in 0..<100 where !video.hasView { try await Task.sleep(for:.milliseconds(80)) }
            XCTAssertTrue(video.hasView)
            let next = try XCTUnwrap(video.preview)
            XCTAssertFalse(next === feed)
            try await Task.sleep(for:.milliseconds(440))
            let resumed = try XCTUnwrap(next.surface)
            XCTAssertGreaterThan(resumed.submitted,0)
            XCTAssertNotNil(video.currentStill())
            host.rootView = LiveLens().environmentObject(video).environment(\.scenePhase,.inactive)
            try await Task.sleep(for:.milliseconds(180))
            XCTAssertTrue(resumed.isHidden)
            XCTAssertNil(next.still())
            host.rootView = LiveLens().environmentObject(video).environment(\.scenePhase,.active)
            try await Task.sleep(for:.milliseconds(350))
            let active = try XCTUnwrap(next.surface)
            XCTAssertFalse(active.isHidden)
            video.stop()
            let end = active.submitted
            try await Task.sleep(for:.milliseconds(160))
            XCTAssertEqual(active.submitted,end)
            XCTAssertNil(video.currentStill())
            XCTAssertTrue(active.isHidden)
        } catch {
            await kit.disable()
            throw error
        }
        await kit.disable()
    }
}
#endif
