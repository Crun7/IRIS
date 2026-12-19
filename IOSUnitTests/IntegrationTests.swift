@testable import Iris
import XCTest
import MWDATCore
import MWDATMockDevice
import UIKit

@MainActor
final class IntegrationTests: XCTestCase {
    func testGlassesHintsDistinguishUpdatesAndWearState() {
        XCTAssertTrue(VisualInput.issue(.insufficientSDKVersion).contains("更新 Iris"))
        XCTAssertTrue(VisualInput.issue(.notRegistered).contains("授权"))
        XCTAssertTrue(VisualInput.issue(.datAppOnTheGlassesUpdateRequired).contains("更新眼镜上的应用"))
        XCTAssertTrue(VisualInput.advice(.sdkUpdateRequired,.connected,.open,.donned)?.contains("更新 Iris") == true)
        XCTAssertTrue(VisualInput.advice(.compatible,.connected,.closed,.doffed)?.contains("展开") == true)
        XCTAssertTrue(VisualInput.advice(.compatible,.connected,.open,.doffed)?.contains("佩戴") == true)
        XCTAssertTrue(VisualInput.advice(.undefined,.disconnected,.unknown,.unknown)?.contains("蓝牙") == true)
        XCTAssertNil(VisualInput.advice(.compatible,.connected,.open,.donned))
        XCTAssertNil(VisualInput.advice(.compatible,.connected,.unknown,.unknown))
    }
    func testFirmwareRequirementVisibleWithoutStartingCamera() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        do {
            let mock = try kit.pairGlasses(model:.rayBanMeta)
            mock.services.setFirmwareUpdateRequirementEnabled(true)
            mock.powerOn()
            mock.don()
            // Let the mock transport finish switching from the prior device
            // before creating the selector, as in the streaming tests.
            try await Task.sleep(for:.seconds(1))
            let video = VisualInput()
            video.prepare(Wearables.shared)
            for _ in 0..<55 where video.deviceHint?.contains("固件") != true {
                try await Task.sleep(for:.milliseconds(100))
            }
            XCTAssertTrue(video.registered)
            XCTAssertTrue(video.deviceHint?.contains("检查固件更新") == true, video.deviceHint ?? "nil")
            do {
                try await video.requestAccess(.glasses)
                XCTFail("Expected a firmware prompt")
            } catch {
                XCTAssertTrue(AppIssue.readable(error).contains("固件"),AppIssue.readable(error))
            }
            XCTAssertEqual(video.running,.voice)
            XCTAssertNil(video.image)
        } catch {
            await kit.disable()
            throw error
        }
        await kit.disable()
    }
    func testGlassesAppUpdateDuringSessionStart() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        do {
            let mock = try kit.pairGlasses(model:.rayBanMeta)
            kit.permissions.set(.camera,.granted)
            mock.services.setDATAppUpdateRequirementEnabled(true)
            mock.powerOn()
            mock.don()
            try await Task.sleep(for:.seconds(1))
            let video = VisualInput()
            defer { video.stop() }
            var reason: String?
            video.onFailure = { reason = $0 }
            video.prepare(Wearables.shared)
            for _ in 0..<55 where !video.available || !video.registered {
                try await Task.sleep(for:.milliseconds(100))
            }
            try await video.requestAccess(.glasses)
            do { try video.start(.glasses) }
            catch { reason = AppIssue.readable(error) }
            for _ in 0..<55 where reason == nil { try await Task.sleep(for:.milliseconds(100)) }
            XCTAssertTrue(reason?.contains("更新眼镜上的应用") == true,reason ?? video.status)
            XCTAssertEqual(video.running,.voice)
            XCTAssertNil(video.image)
        } catch {
            await kit.disable()
            throw error
        }
        await kit.disable()
    }
    func testNoMetaCallbackPermitsManualRetryAndIgnoresOldAttempt() throws {
        var flow = GlassesRegistration()
        flow.observe(.available)
        let first = try XCTUnwrap(flow.begin())
        XCTAssertNil(flow.begin())
        flow.returned(.available, for:first)
        XCTAssertFalse(flow.granted)
        XCTAssertFalse(flow.pending)
        XCTAssertTrue(flow.problem?.contains("无法连接到你的眼镜") == true)
        let retry = try XCTUnwrap(flow.begin())
        flow.returned(.available,for:first)
        flow.failed(.unauthorized,for:first)
        flow.observe(.available) // Unmatched callback gives no grant.
        XCTAssertEqual(flow.attempt,retry)
        XCTAssertNil(flow.problem)
        flow.observe(.registered)
        flow.returned(.available,for:retry)
        flow.failed(.networkUnavailable,for:retry)
        flow.observe(.registered)
        XCTAssertTrue(flow.granted)
        XCTAssertNil(flow.problem)
        XCTAssertNil(flow.begin())
    }
    func testCheckingAgainNeverLeavesOldWaitingText() throws {
        for state in [RegistrationState.available,.unavailable] {
            for manual in [false,true] {
                var flow = GlassesRegistration()
                flow.observe(.available)
                let id = try XCTUnwrap(flow.begin())
                flow.returned(.registering,for:id)
                XCTAssertTrue(flow.problem?.contains("仍在等待授权") == true)
                if manual { flow.returned(state,for:nil) } else { flow.observe(state) }
                XCTAssertNil(flow.attempt)
                XCTAssertFalse(flow.checkOnly)
                XCTAssertTrue(flow.problem?.contains("没有收到") == true)
                XCTAssertNotNil(flow.begin())
            }
        }
    }
    func testPendingMetaRequestNeverStartsTwice() throws {
        var flow = GlassesRegistration()
        flow.observe(.available)
        let request = try XCTUnwrap(flow.begin())
        flow.observe(.registering)
        flow.returned(.registering,for:request)
        XCTAssertTrue(flow.checkOnly)
        XCTAssertFalse(flow.granted)
        XCTAssertNil(flow.begin())
        XCTAssertNotNil(flow.problem)
        flow.returned(.registered,for:nil)
        XCTAssertTrue(flow.granted)
        XCTAssertNil(flow.problem)
        flow.observe(.available)
        XCTAssertFalse(flow.granted)
        XCTAssertNotNil(flow.begin())
    }
    func testMetaFailuresHaveSpecificActionableText() throws {
        var flow = GlassesRegistration()
        flow.observe(.available)
        let cases: [(RegistrationError,String)] = [(.configurationInvalid,"配置"),(.unauthorized,"账号关联"),
            (.metaAINotInstalled,"安装 Meta AI"),(.networkUnavailable,"网络"),(.unknown,"连接"),(.alreadyRegistered,"确认")]
        for (error,text) in cases {
            let request = try XCTUnwrap(flow.begin())
            flow.failed(error,for:request)
            XCTAssertTrue(flow.problem?.contains(text) == true)
            XCTAssertFalse(flow.granted)
            XCTAssertFalse(flow.pending)
        }
    }
    func testBundledTextAndArtwork() throws {
        let font = try XCTUnwrap(UIFont(name:"NotoSerifSC-ExtraLight",size:30))
        let face = font as CTFont
        var chars = Array("Iris 边看边聊一点之差说话与聆听连续问答".utf16)
        var glyphs = [CGGlyph](repeating:0,count:chars.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(face,&chars,&glyphs,chars.count))
        XCTAssertTrue(glyphs.allSatisfy { $0 != 0 })
        for name in ["Optics","Porcelain","Celadon","Voice","Camera"] { XCTAssertNil(UIImage(named:name)) }
    }
    func testKeychainRoundTrip() throws {
        let stored = try Vault.load()
        XCTAssertTrue(stored.host.hasPrefix("urn:uuid:"))
        XCTAssertEqual(try Vault.load().host, stored.host)
        XCTAssertTrue(Vault.problem(errSecMissingEntitlement).message.contains("签名"))
    }

    func testActualLoopbackRejectThenAccept() async throws {
        let login = BrowserLogin()
        let job = Task { @MainActor in
            try await login.start(host:"urn:uuid:" + UUID().uuidString, client:nil, consent:false) { attempt in
                Task { @MainActor in
                    do {
                        let wrong = try XCTUnwrap(URL(string:attempt.redirect + "?state=notmine&code=no&client_id=invalid"))
                        let status = try await URLSession.shared.data(from:wrong).1 as? HTTPURLResponse
                        XCTAssertEqual(status?.statusCode,400)
                        let right = try XCTUnwrap(URL(string:attempt.redirect + "?state=" + attempt.state + "&code=TESTCODE&client_id=TEST"))
                        let response = try await URLSession.shared.data(from:right).1 as? HTTPURLResponse
                        XCTAssertEqual(response?.statusCode,200)
                    } catch { XCTFail("Test callback did not complete"); login.stop() }
                }
            }
        }
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for:.seconds(9)) } catch { return }
            login.stop()
        }
        defer { timeout.cancel() }
        let (attempt, code) = try await job.value
        XCTAssertEqual(code,CodeGrant(client:"TEST",code:"TESTCODE"))
        XCTAssertTrue(attempt.redirect.hasPrefix("http://127.0.0.1:"))
    }

    func testCancelLoginReleasesListener() async {
        let login = BrowserLogin()
        do {
            _ = try await login.start(host:"test",client:nil,consent:false) { _ in login.stop() }
            XCTFail("Canceled login should fail")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testDemoIsLocalAndClears() {
        let session = ConversationSession()
        session.demo()
        for _ in 0..<3 { session.advanceDemo() }
        XCTAssertEqual(session.dialogue.turns.count,3)
        XCTAssertFalse(session.audio.active)
        XCTAssertFalse(session.live)
        XCTAssertTrue(session.isDemo)
        XCTAssertEqual(session.video.running,.voice)
        session.end()
        XCTAssertFalse(session.hasSession)
        XCTAssertEqual(session.response,"")
    }

    func testDATCameraPipeline() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        let video = VisualInput()
        var failure: String?
        video.onFailure = { failure = $0 }
        let mock = try kit.pairGlasses(model:.rayBanMeta)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource:"Calibration",withExtension:"mp4"))
        kit.permissions.set(.camera,.granted)
        mock.powerOn()
        mock.don()
        try await Task.sleep(for:.seconds(1))
        mock.services.camera.setCameraFeed(fileURL:url)
        video.prepare(Wearables.shared)
        for _ in 0..<40 {
            if video.available && video.registered { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertTrue(video.registered)
        XCTAssertTrue(video.available)
        try await video.requestAccess(.glasses)
        try video.start(.glasses)
        for _ in 0..<110 {
            if video.hasView || failure != nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertNil(failure)
        XCTAssertNotNil(video.image,video.status)
        let pictures = video.pictures(onset:nil,now:video.now)
        XCTAssertEqual(pictures.count,1)
        if let picture = pictures.last {
            XCTAssertNotNil(UIImage(data:picture.jpeg))
            XCTAssertEqual(picture.source,.glasses)
            let time = picture.time
            try await Task.sleep(for:.milliseconds(900))
            XCTAssertGreaterThan(video.lastFrame ?? 0, time)
            for cycle in 1...6 {
                let start = video.now
                try await video.releaseDuringReply()
                XCTAssertTrue(video.released)
                XCTAssertNil(video.image)
                XCTAssertTrue(video.pictures(onset:nil,now:video.now).isEmpty)
                video.resumeAfterReply()
                for _ in 0..<100 {
                    if video.hasView || failure != nil { break }
                    try await Task.sleep(for:.milliseconds(100))
                }
                XCTAssertTrue(video.hasView, "恢复第 \(cycle) 次，\(failure ?? video.status)")
                guard video.hasView else { break }
                XCTAssertGreaterThan(video.lastFrame ?? 0,start)
                try await Task.sleep(for:.milliseconds(130))
            }
        }
        video.stop()
        try await Task.sleep(for:.milliseconds(480))
        XCTAssertNil(video.image)
        XCTAssertNil(video.lastFrame)
        XCTAssertTrue(video.pictures(onset:nil,now:video.now).isEmpty)
        let call = ConversationSession(video:video)
        call.openDot()
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertFalse(call.account.signed)
        XCTAssertFalse(call.takeDotPicture())
        call.beginDotCamera(.glasses)
        for _ in 0..<115 {
            if video.hasView || call.dotError != nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertTrue(video.hasView,call.dotError ?? video.status)
        XCTAssertFalse(call.audio.active || call.live || call.waiting)
        XCTAssertTrue(call.takeDotPicture())
        XCTAssertNotNil(call.handoffImage)
        XCTAssertEqual(video.running,.voice)
        XCTAssertNil(video.image)
        XCTAssertNil(call.dotCamera)
        XCTAssertTrue(call.dialogue.transcript.isEmpty)
        call.discardHandoff()
        XCTAssertNil(call.handoffImage)
        try await Task.sleep(for:.milliseconds(550))
        call.beginDotCamera(.glasses)
        for _ in 0..<100 {
            if video.hasView || call.dotError != nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        XCTAssertTrue(video.hasView,call.dotError ?? video.status)
        call.background(true)
        XCTAssertFalse(call.takeDotPicture())
        XCTAssertNil(call.dotCamera)
        XCTAssertNil(call.handoffImage)
        XCTAssertNil(video.image)
        XCTAssertEqual(video.running,.voice)
        XCTAssertFalse(call.audio.active || call.live || call.waiting)
        try await Task.sleep(for:.milliseconds(250))
        XCTAssertNil(video.image)
        await kit.disable()
    }
}
