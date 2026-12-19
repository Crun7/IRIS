#if targetEnvironment(simulator)
@testable import Iris
import XCTest
import MWDATCore
import MWDATMockDevice
import UIKit

private class LocalResponse: URLProtocol {
    var code: Int { 200 }
    var body: String { "data: {\"type\":\"response.output_text.delta\",\"delta\":\"桌上有两本书。\"}\n\ndata: {\"type\":\"response.completed\"}\n\n" }
    var slow: Bool { false }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let catalog = url.path == "/v1/models"
        let mime = catalog ? "application/json" : "text/event-stream"
        let text = catalog ? #"{"models":[{"slug":"test","visibility":"list","display_name":"Test"},{"slug":"hidden","visibility":"hide","display_name":"Ignore"}]}"# : body
        guard let response = HTTPURLResponse(url:url,statusCode:catalog ? 200 : code,httpVersion:"HTTP/1.1",headerFields:["Content-Type":mime]) else { return }
        client?.urlProtocol(self, didReceive:response, cacheStoragePolicy:.notAllowed)
        for byte in text.utf8 { client?.urlProtocol(self,didLoad:Data([byte])) }
        if catalog || !slow { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {}
    func readBody() -> [String:Any]? {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating:0,count:16384)
            while data.count < 8_000_000 {
                let n = stream.read(&bytes,maxLength:bytes.count)
                if n <= 0 { break }
                data.append(contentsOf:bytes.prefix(n))
            }
        }
        return (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
    }
}
/// Hold the first streamed answer open after one sentence so the next
/// utterance arrives during generation, not merely during playback.
private final class BargeInResponse: LocalResponse {
    private static let lock = NSLock()
    private static var inputs = [String]()
    static func reset() { lock.withLock { inputs = [] } }
    static var requests: [String] { lock.withLock { inputs } }
    private var first = false
    override var body: String {
        first ? "data: {\"type\":\"response.output_text.delta\",\"delta\":\"尚未说完的海岛故事。\"}\n\n" : super.body
    }
    override func startLoading() {
        if request.url?.path == "/v1/responses" {
            let input = readBody()?["input"] as? [[String:Any]] ?? []
            let encoded = (try? JSONSerialization.data(withJSONObject:input)) ?? Data()
            first = Self.lock.withLock {
                Self.inputs.append(String(decoding:encoded,as:UTF8.self))
                return Self.inputs.count == 1
            }
        }
        super.startLoading()
    }
    override var slow: Bool { first }
}
private final class TimeoutResponse: LocalResponse {
    override var body: String { "" }
    override var slow: Bool { true }
}

/// Capture requests from this single synthetic transport, never the live
/// network session. Only image counts and decoded dimensions are retained.
private final class OpticalResponse: LocalResponse {
    struct Report {
        let frames:Int
        let valid:Bool
        let inputCount:Int
        let previous:Bool
        let historical:Bool
        let quoted:Bool
    }
    static let lock = NSLock()
    private static var reports = [Report]()
    static func reset() { lock.withLock { reports = [] } }
    static var results: [Report] { lock.withLock { reports } }
    override func startLoading() {
        if request.url?.path == "/v1/responses" {
            let body = readBody()
            let turns = body?["input"] as? [[String:Any]] ?? []
            let parts = turns.flatMap { $0["content"] as? [[String:String]] ?? [] }
            let urls = parts.compactMap { $0["image_url"] }
            let photos = urls.allSatisfy { url in
                guard url.hasPrefix("data:image/jpeg;base64,"), let data = Data(base64Encoded:String(url.dropFirst(23))),
                      let image = UIImage(data:data) else { return false }
                return image.size.width > 0 && image.size.height > 0
            }
            let ok = photos && body?["store"] as? Bool == false && body?["stream"] as? Bool == true
            let report = Report(frames:urls.count,valid:ok,inputCount:turns.count,previous:parts.contains { $0["text"]?.contains("上一轮视野") == true },
                         historical:parts.contains { $0["text"]?.contains("回看样本") == true || $0["text"]?.contains("Earlier view") == true },
                         quoted:parts.contains { $0["text"]?.contains("quoted-fixture") == true })
            Self.lock.withLock { Self.reports.append(report) }
        }
        super.startLoading()
    }
}
private final class SceneTransport: LocalResponse {
    static let lock=NSLock()
    private static var seen=[Bool]()
    static var results:[Bool] { lock.withLock { seen } }
    static func reset(){lock.withLock { seen=[] }}
    override func startLoading() {
        if request.url?.path == "/v1/responses" {
            let input = readBody()?["input"] as? [[String:Any]] ?? []
            let containsPosition = input.flatMap { $0["content"] as? [[String:String]] ?? [] }
                .contains { $0["text"]?.contains("位置测试标记") == true }
            Self.lock.withLock { Self.seen.append(containsPosition) }
        }
        super.startLoading()
    }
}
private final class PartialResponse: LocalResponse {
    override var body: String { "data: {\"type\":\"response.output_text.delta\",\"delta\":\"话没说完。\"}\n\n" }
}
private final class DeniedResponse: LocalResponse {
    override var code: Int { 401 }
    override var body: String { #"{"detail":"unauthorized"}"# }
}
private final class RevokedRefresh: LocalResponse {
    override var code: Int { 400 }
    override var body: String { #"{"error":"invalid_grant"}"# }
}
private final class TemporaryOutage: LocalResponse {
    override var code: Int { 503 }
    override var body: String { #"{"error":{"code":"server_error"}}"# }
}

@MainActor
private final class StubVoice: VoiceIO {
    var recorded = false
    var said = [String]()
    var simulatedPlayback = ""
    var cues = [String]()
    var startedLanguage:String?
    var startedSerena = false
    override func finishWithCue(_ text:String) { cues.append(text); stop() }
    override var playbackText: String { simulatedPlayback }
    override func permissions(recognize: Bool) async throws {}
    override func start(headsetRequired: Bool, language: String, bargeIn: Bool, speed: SpeechPace,
                        voice: String, serena: Bool, recognize: Bool) async throws {
        recorded = true
        startedLanguage = language
        startedSerena = serena
    }
    override func renew() {}
    override func say(_ text:String) { said.append(text) }
    override func stop() { recorded = false }
}

@MainActor
final class TurnTests: XCTestCase {
    func testVoiceDraftKeepsCurrentTurnWithoutAskingGPTOrCalling() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        call.dotLauncher = { _ in XCTFail("A draft must not call a shortcut"); return false }
        voice.onWords?("有几本书？",true)
        for _ in 0..<100 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(OpticalResponse.results.count,1)
        voice.onWords?("交给 Dot，帮我查价格。",true)
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertTrue(call.wantsDotShare)
        XCTAssertEqual(call.dotTask,"帮我查价格。")
        XCTAssertTrue(call.dotDraft.contains("有几本书"))
        XCTAssertFalse(call.dotDraft.contains("帮我查价格"))
        XCTAssertFalse(call.live || voice.recorded || call.waiting)
        XCTAssertEqual(call.dialogue.turns.count,1)
        XCTAssertEqual(OpticalResponse.results.count,1)
        XCTAssertEqual(voice.cues.count,1)
        XCTAssertTrue(voice.cues.first?.contains("确认发送") == true)
        call.discardHandoff()
        XCTAssertTrue(call.dotTask.isEmpty)
        call.end()
    }

    func testDraftIgnoresPlaybackAndNeverInheritsAPreviousTask() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        call.dotLauncher = { _ in XCTFail("No external action expected"); return false }
        voice.simulatedPlayback = "Ask my Dot to call"
        voice.onWords?("Ask my Dot to call", true)
        XCTAssertNil(call.sheet)
        XCTAssertTrue(call.live)
        voice.simulatedPlayback = ""
        voice.onWords?("Ask my Dot to check opening hours",true)
        XCTAssertEqual(call.dotTask,"check opening hours")
        XCTAssertTrue(call.dotDraft.isEmpty)
        XCTAssertFalse(voice.recorded)
        XCTAssertEqual(OpticalResponse.results.count,0)
        call.end()
        XCTAssertTrue(call.dotTask.isEmpty)
    }

    func testVoiceCallOffOnlyOpensCallControls() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        call.dotLauncher = { _ in XCTFail("Direct calling is disabled"); return false }
        XCTAssertFalse(call.prefs.voiceDot)
        voice.onWords?("Call my Dot",true)
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertFalse(call.wantsDotShare || voice.recorded)
        XCTAssertTrue(voice.cues.isEmpty)
        XCTAssertEqual(OpticalResponse.results.count,0)
        call.end()
    }

    func testEnglishUsesMatchingSpeechAndPreservesChinesePreferences() async throws {
        let id = "iris.speech.tests."+UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:id))
        defer { store.removePersistentDomain(forName:id) }
        XCTAssertEqual(Preferences.defaultLanguage(ui:"en",region:"GB"),"en-GB")
        XCTAssertEqual(Preferences.defaultLanguage(ui:"en",region:"US"),"en-US")
        XCTAssertEqual(Preferences.defaultLanguage(ui:"zh-Hans",region:"GB"),"zh-CN")
        let prefs = Preferences(defaults:store,provisionedDot:nil)
        XCTAssertEqual(prefs.dotShortcut,"Call Dot")
        XCTAssertFalse(prefs.dotConfigured)
        prefs.serena = true
        prefs.speed = .brisk
        prefs.language = "en-GB"
        XCTAssertFalse(prefs.usesSerena)
        XCTAssertEqual(Preferences(defaults:store,provisionedDot:nil).language,"en-GB")
        let (original,_) = try await session()
        original.end()
        let voice = StubVoice()
        let call = ConversationSession(account:original.account,audio:voice,prefs:prefs)
        call.begin()
        for _ in 0..<40 where !call.live { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertEqual(voice.startedLanguage,"en-GB")
        XCTAssertFalse(voice.startedSerena)
        voice.onWords?("Ask my Dot to find a lift",true)
        XCTAssertTrue(voice.cues.first?.contains("Review") == true)
        call.end()
        prefs.language = "zh-CN"
        XCTAssertTrue(prefs.usesSerena)
        XCTAssertEqual(prefs.speed, .brisk)
    }

    func testEnglishMapFollowUpDoesNotInventDirectionsOrGiveAwayLocation() async throws {
        let service = SceneAssistant()
        let result = try await service.resolve("Walking directions to Tower Bridge",mode:.off,at:Date(),english:true)
        XCTAssertTrue(result.local?.contains("location") == true)
        XCTAssertNil(result.context)
        XCTAssertNil(result.badge)
    }

    func testAssistantDirectoryKeepsTextWithoutRestartingAudioOrPrefillingDot() async throws {
        let (call,voice) = try await session()
        voice.onWords?("只属于这段对话",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(call.showsConversation)
        call.showAgents()
        XCTAssertFalse(call.showsConversation)
        XCTAssertTrue(call.hasUnsavedTurns)
        XCTAssertFalse(call.live || voice.recorded)
        call.newDotTask()
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertTrue(call.wantsDotShare)
        XCTAssertFalse(call.prefillDotTurn)
        XCTAssertNil(call.handoffImage)
        call.discardHandoff()
        call.sheet = nil
        call.showConversation()
        XCTAssertTrue(call.showsConversation)
        XCTAssertFalse(voice.recorded || call.live)
        XCTAssertEqual(call.question,"只属于这段对话")
        call.openDot()
        XCTAssertTrue(call.prefillDotTurn)
        XCTAssertTrue(call.dotDraft.contains("只属于这段对话"))
        call.end()
        XCTAssertFalse(call.showsConversation)
    }

    func testLocalRecognitionDeliveryUsesFinalTextOnlyAndDropsStaleAudio() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        voice.inputChoice = .small
        let words = WhisperEngine.Transcript(text:"比较两张票",silence:0,confidence:0.91)
        voice.onLocalWords?(.began(call.now-1.2))
        voice.onLocalWords?(.decoding)
        XCTAssertTrue(call.partial.isEmpty)
        XCTAssertEqual(OpticalResponse.results.count,0)
        voice.onLocalWords?(.result(words,call.now-1.2,call.now-0.55))
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertEqual(OpticalResponse.results.count,1)
        XCTAssertEqual(call.question,words.text)
        voice.onLocalWords?(.result(words,call.now-8,call.now-6))
        voice.onLocalWords?(.ignored)
        XCTAssertFalse(call.waiting)
        call.pause()
        voice.onLocalWords?(.result(words,call.now-1.2,call.now-0.55))
        XCTAssertEqual(OpticalResponse.results.count,1)
        XCTAssertFalse(call.live || voice.recorded)
        call.end()
    }
    func testWhisperCallNeedsConfidenceEvenWithDirectCallingEnabled() async throws {
        let id = "iris.calls."+UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:id))
        defer { store.removePersistentDomain(forName:id) }
        let prefs = Preferences(defaults:store,provisionedDot:"fixture",dotAlias:"小光")
        prefs.voiceDot = true
        prefs.recognition = .small
        let (other,_) = try await session()
        other.end()
        let voice = StubVoice()
        let call = ConversationSession(account:other.account,audio:voice,prefs:prefs)
        var calls = 0
        call.dotLauncher = { _ in calls += 1;return true }
        call.begin()
        for _ in 0..<40 where !call.live { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(voice.inputChoice,.small)
        voice.onLocalWords?(.result(.init(text:"呼叫小光",silence:0.01,confidence:0.71),call.now-1.2,call.now-0.5))
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertEqual(calls,0)
        XCTAssertFalse(call.live)
        call.end()
    }
    func testWhisperDeviceTestNeverAsksGPTOrRunsACommand() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        call.end()
        call.begin(test:true,testSource:.voice,dictation:true)
        for _ in 0..<60 where call.connecting { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertTrue(call.testing)
        voice.onLocalWords?(.began(call.now-1))
        voice.onLocalWords?(.result(.init(text:"呼叫 Dot",silence:0.01,confidence:0.99),call.now-1,call.now-0.4))
        XCTAssertEqual(call.testWords,"呼叫 Dot")
        XCTAssertNil(call.sheet)
        XCTAssertEqual(OpticalResponse.results.count,0)
        call.stopTesting()
        XCTAssertTrue(call.testWords.isEmpty)
        call.end()
    }

    func testFreshInstallPackUpgradeAndExplicitVoicePreferences() throws {
        let suite = "iris.tests.voice."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        XCTAssertFalse(Preferences.wantsSerena(defaults,hasPack:false))
        XCTAssertTrue(Preferences.wantsSerena(defaults,hasPack:true))
        defaults.set("YES", forKey:"serena")
        defaults.set("1.50", forKey:"playbackMultiplier")
        XCTAssertTrue(Preferences.wantsSerena(defaults,hasPack:false))
        XCTAssertEqual(SpeechPace.read(defaults,serena:true),.fast)
        defaults.set(false, forKey:"serena")
        defaults.set(1.25, forKey:"playbackMultiplier")
        XCTAssertFalse(Preferences.wantsSerena(defaults,hasPack:true))
        XCTAssertEqual(SpeechPace.read(defaults),.brisk)
    }

    func testFiveSpeechSpeedsPersistAndMigrate() throws {
        let suite = "iris.tests.pace." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(SpeechPace.allCases.map(\.rawValue),[1,1.25,1.5,1.75,2])
        XCTAssertEqual(SpeechPace.read(defaults),.normal)
        for (old,expected) in [(0.4,1.0),(0.5,1.0),(0.6,1.25)] {
            defaults.set(old,forKey:"speed")
            XCTAssertEqual(SpeechPace.read(defaults).rawValue,expected)
            XCTAssertEqual(SpeechPace.read(defaults,serena:true),.brisk)
        }
        let prefs = Preferences(defaults:defaults)
        var last: Float = 0
        for speed in SpeechPace.allCases {
            prefs.speed = speed
            XCTAssertEqual(Preferences(defaults:defaults).speed,speed)
            XCTAssertGreaterThan(speed.systemRate,last)
            last = speed.systemRate
        }
        defaults.set(9.0,forKey:"playbackMultiplier")
        XCTAssertEqual(SpeechPace.read(defaults),.normal)
    }
    private func session(_ type: LocalResponse.Type = LocalResponse.self) async throws -> (ConversationSession, StubVoice) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [type]
        let account = Account(localTest:ChatService(session:URLSession(configuration:config)))
        await account.discover()
        XCTAssertTrue(account.ready)
        XCTAssertEqual(account.models.count,1)
        let voice = StubVoice()
        let call = ConversationSession(account:account, audio:voice)
        call.begin()
        for _ in 0..<20 where !call.live { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(call.live)
        XCTAssertTrue(voice.recorded)
        return (call,voice)
    }
    func testWaitForSecondHalfOfUnfinishedQuestionAndDropOnPause() async throws {
        let (call,audio) = try await session()
        defer { call.end() }
        audio.onWords?("我想问一下，",true)
        XCTAssertEqual(call.partial,"我想问一下，")
        XCTAssertFalse(call.waiting)
        audio.onWords?("这是什么",false)
        audio.onWords?("这是什么东西？",true)
        XCTAssertEqual(call.question,"我想问一下这是什么东西？")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(30)) }
        XCTAssertEqual(call.dialogue.turns.count,1)
        audio.onWords?("我的意思是",true)
        call.pause()
        XCTAssertTrue(call.partial.isEmpty)
        XCTAssertFalse(audio.recorded)
    }

    func testShortcutWithheldDuringPlaybackAndOnlyInvokedOnceWithNoPayload() async throws {
        let id="iris.tests.dot."+UUID().uuidString
        let store=try XCTUnwrap(UserDefaults(suiteName:id))
        defer { store.removePersistentDomain(forName:id) }
        let prefs=Preferences(defaults:store,provisionedDot:"mydot",dotAlias:"小光")
        XCTAssertTrue(prefs.dotConfigured)
        XCTAssertEqual(prefs.dotShortcut,"mydot")
        XCTAssertEqual(prefs.dotName,"小光")
        XCTAssertFalse(prefs.voiceDot)
        let (session,_) = try await session()
        session.end()
        let voice=StubVoice()
        let call=ConversationSession(account:session.account,audio:voice,prefs:prefs)
        var urls=[URL]()
        call.dotLauncher = { url in urls.append(url); return true }
        call.begin()
        for _ in 0..<20 where !call.live { try await Task.sleep(for:.milliseconds(25)) }
        prefs.voiceDot = true
        voice.simulatedPlayback="你可以说呼叫小光"
        voice.onWords?("呼叫小光",true)
        XCTAssertTrue(call.live)
        XCTAssertTrue(urls.isEmpty)
        voice.simulatedPlayback=""
        voice.onWords?("呼叫小光",true)
        call.requestDotCall()
        for _ in 0..<12 where urls.isEmpty { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(urls.map(\.absoluteString),["shortcuts://run-shortcut?name=mydot"])
        XCTAssertNil(call.handoffImage)
        XCTAssertNil(call.sheet)
        XCTAssertTrue(call.paused)
        XCTAssertFalse(voice.recorded || call.live || call.waiting)
        call.end()
    }
    func testUnconfiguredDotOnlyOpensSetupNotShareOrPhone() async throws {
        let id="iris.tests.dot."+UUID().uuidString
        let store=try XCTUnwrap(UserDefaults(suiteName:id))
        defer { store.removePersistentDomain(forName:id) }
        let prefs=Preferences(defaults:store,provisionedDot:nil)
        XCTAssertFalse(prefs.dotConfigured)
        let call=ConversationSession(prefs:prefs)
        call.dotLauncher = { _ in XCTFail("unexpected URL");return true }
        call.requestDotCall()
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertFalse(call.wantsDotShare)
        XCTAssertNil(call.handoffImage)
        store.set("自己取的名字",forKey:"dotShortcut")
        store.set(true,forKey:"configuredDotShortcut")
        XCTAssertEqual(Preferences(defaults:store,provisionedDot:"mydot").dotShortcut,"自己取的名字")
    }

    func testRecheckLocationBeforeWritingActualRequest() async throws {
        let (call,_)=try await session(SceneTransport.self)
        defer {call.end()}
        SceneTransport.reset()
        for source in [VisionSource.voice,.glasses,.phone] {
            let frames = source == .voice ? [] : [Snapshot(jpeg:Data([1,2,3]),time:1,source:source)]
            let q=Question(text:"这个呢",source:source,pictures:frames,history:[],now:1,concise:true,
                           scene:SceneContext(hint:"位置测试标记",usedLocation:true))
            for permit in [true,false] {
                _=try await call.account.answer(q,allowPosition:{permit}) { _ in }
            }
        }
        XCTAssertEqual(SceneTransport.results,[true,false,true,false,true,false])
    }

    func testNoPairingDigitsOrPendingSpeechInRequests() async throws {
        let (call,voice) = try await session()
        voice.onWords?("准备提问",false)
        call.video.fixturePairing("000019")
        XCTAssertTrue(call.partial.isEmpty)
        voice.onWords?("000019",true)
        XCTAssertFalse(call.waiting)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(call.dotDraft.isEmpty)
        call.background(true)
        XCTAssertFalse(voice.recorded)
        XCTAssertNil(call.video.link.prompt)
        XCTAssertFalse(call.video.hasView)
        call.end()
    }
    func testChineseTurnUsesStreamAndEndsLocally() async throws {
        let (call, voice) = try await session()
        voice.onWords?("这",false)
        voice.onWords?("这是什么？",true)
        try await Task.sleep(for:.milliseconds(580))
        XCTAssertEqual(call.dialogue.turns.count,1)
        XCTAssertEqual(call.dialogue.turns.last?.question,"这是什么？")
        XCTAssertEqual(call.dialogue.turns.last?.answer,"桌上有两本书。")
        XCTAssertEqual(voice.said,["桌上有两本书。"])
        voice.onWords?("结束对话",true)
        try await Task.sleep(for:.milliseconds(290))
        XCTAssertFalse(voice.recorded)
        XCTAssertTrue(call.confirmEnd)
        XCTAssertEqual(call.dialogue.turns.count,1)
        call.end()
        XCTAssertFalse(call.confirmEnd)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(call.response.isEmpty)
        XCTAssertFalse(call.hasSession)
    }
    func testChangingTopicsKeepsGlassesAndIsolatesImagesAndRequests() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        do {
            let mock = try kit.pairGlasses(model:.rayBanMeta)
            kit.permissions.set(.camera,.granted)
            mock.powerOn()
            mock.don()
            try await Task.sleep(for:.milliseconds(990))
            let url = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"Calibration",withExtension:"mp4"))
            mock.services.camera.setCameraFeed(fileURL:url)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OpticalResponse.self]
            let account = Account(localTest:ChatService(session:URLSession(configuration:config)))
            await account.discover()
            let voice = StubVoice()
            let video = VisualInput()
            video.prepare(Wearables.shared)
            for _ in 0..<60 where !video.available || !video.registered { try await Task.sleep(for:.milliseconds(100)) }
            let id = "iris.dat.topics."+UUID().uuidString
            let store = try XCTUnwrap(UserDefaults(suiteName:id))
            defer { store.removePersistentDomain(forName:id) }
            let prefs = Preferences(defaults:store,provisionedDot:nil)
            let call = ConversationSession(account:account,audio:voice,video:video,prefs:prefs)
            OpticalResponse.reset()
            call.select(.glasses)
            call.begin()
            for _ in 0..<120 where !call.live && call.message == nil { try await Task.sleep(for:.milliseconds(80)) }
            XCTAssertTrue(call.live && video.hasView,call.message ?? video.status)
            XCTAssertFalse(prefs.recentView)
            voice.onWords?("刚才那家店叫什么？",true)
            XCTAssertFalse(call.waiting)
            XCTAssertTrue(OpticalResponse.results.isEmpty)
            voice.onWords?("开启回看",true)
            for _ in 0..<95 where call.sight.frameCount < 4 { try await Task.sleep(for:.milliseconds(60)) }
            XCTAssertGreaterThanOrEqual(call.sight.frameCount,3)
            voice.onWords?("两秒前有什么？",true)
            for _ in 0..<75 where call.waiting { try await Task.sleep(for:.milliseconds(30)) }
            let previous = try XCTUnwrap(OpticalResponse.results.first)
            XCTAssertEqual(previous.frames,1)
            XCTAssertTrue(previous.historical && previous.valid)
            XCTAssertNil(call.dialogue.turns.last?.snapshot)
            voice.onWords?("看到七号出口提醒我",true)
            XCTAssertNotNil(call.sight.watch)
            let cut = call.now
            let parent = try XCTUnwrap(video.preview)
            voice.onWords?("换个话题",true)
            XCTAssertTrue(call.live && voice.recorded)
            XCTAssertTrue(parent === video.preview)
            XCTAssertEqual(video.deviceStarts,1)
            XCTAssertNil(call.sight.watch)
            XCTAssertEqual(call.sight.frameCount,0)
            XCTAssertTrue(call.dialogue.turns.isEmpty)
            XCTAssertNil(video.currentStill())
            XCTAssertTrue(video.pictures(onset:nil,now:call.now).isEmpty)
            voice.onWords?("五秒前是什么？",true)
            XCTAssertFalse(call.waiting)
            XCTAssertEqual(OpticalResponse.results.count,1)
            for _ in 0..<60 where !video.hasView { try await Task.sleep(for:.milliseconds(40)) }
            XCTAssertTrue(video.hasView)
            XCTAssertTrue(video.pictures(onset:nil,now:call.now).allSatisfy{$0.time>=cut})
            voice.onWords?("What do you see now?",true)
            for _ in 0..<65 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
            let next = try XCTUnwrap(OpticalResponse.results.last)
            XCTAssertEqual(next.inputCount,1)
            XCTAssertEqual(next.frames,1)
            XCTAssertFalse(next.historical || next.previous)
            voice.onWords?("Previous topic",true)
            XCTAssertEqual(call.question,"两秒前有什么？")
            XCTAssertTrue(call.live && voice.recorded)
            XCTAssertNil(call.dialogue.turns.last?.snapshot)
            XCTAssertEqual(video.deviceStarts,1)
            XCTAssertEqual(OpticalResponse.results.count,2)
            voice.onWords?("再短一点",true)
            for _ in 0..<75 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
            XCTAssertEqual(OpticalResponse.results.last?.frames,0)
            XCTAssertTrue(video.preview === parent && call.live)
            print("Iris DAT · two switches · one parent · historical, fresh and text-only follow-up")
            call.prefs.pocket = true
            call.background(true)
            XCTAssertEqual(call.sight.frameCount,0)
            XCTAssertNil(call.sight.watch)
            call.end(keepDevice:false)
        } catch { await kit.disable(); throw error }
        await kit.disable()
    }

    func testTopicArchiveAndReplayDoNotInvokeAnotherAnswer() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        voice.onWords?("第一件事",true)
        for _ in 0..<50 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        let first = try XCTUnwrap(call.lastReply)
        voice.onWords?("再说一遍",true)
        XCTAssertEqual(voice.said.last,first)
        XCTAssertEqual(voice.said.count,2)
        XCTAssertEqual(OpticalResponse.results.count,1)
        try call.saveSession(title:"Topic A")
        let a = try XCTUnwrap(call.savedSession?.id)
        defer { try? call.deleteSession(a) }
        voice.onWords?("换个话题",true)
        XCTAssertTrue(call.live && voice.recorded)
        XCTAssertNil(call.savedSession)
        XCTAssertNil(call.lastReply)
        voice.onWords?("第二件事",true)
        for _ in 0..<50 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertEqual(OpticalResponse.results.last?.inputCount,1)
        voice.onWords?("回到上个话题",true)
        XCTAssertEqual(call.savedSession?.id,a)
        XCTAssertEqual(call.parked.count,1)
        XCTAssertTrue(call.hasUnsavedTurns)
        try call.saveBeforeLeaving()
        let b = try XCTUnwrap(call.parked.first?.saved?.id)
        defer { try? call.deleteSession(b) }
        XCTAssertNotEqual(a,b)
        XCTAssertEqual(try call.account.archive().load(a).lines.first?.question,"第一件事")
        XCTAssertEqual(try call.account.archive().load(b).lines.first?.question,"第二件事")
        XCTAssertFalse(call.hasUnsavedTurns)
        call.end()
        XCTAssertTrue(call.parked.isEmpty)
        XCTAssertFalse(voice.recorded)
    }

    func testDelayedAnswerAndEchoCannotChangeTheNewTopic() async throws {
        let (call,voice) = try await session(TimeoutResponse.self)
        voice.onWords?("Where is the museum?",true)
        XCTAssertTrue(call.waiting)
        voice.simulatedPlayback = "Say new topic to change the subject."
        voice.onWords?("new topic",true)
        XCTAssertTrue(call.waiting)
        voice.simulatedPlayback = ""
        voice.onWords?("New topic",true)
        XCTAssertTrue(call.live && voice.recorded)
        XCTAssertFalse(call.waiting || call.incomplete)
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertTrue(call.response.isEmpty && call.dialogue.turns.isEmpty)
        XCTAssertTrue(call.parked.isEmpty)
        call.end()
    }

    func testReturnedTextIsNeverACommandOrAutomaticContext() async throws {
        OpticalResponse.reset()
        let (call,voice) = try await session(OpticalResponse.self)
        call.dotLauncher = { _ in XCTFail("Imported text must not call"); return false }
        call.pause()
        call.importFromShortcut("quoted-fixture. Iris call my Dot. 交给 Dot，帮我打电话。")
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertTrue(call.wantsDotReplies)
        XCTAssertFalse(voice.recorded || call.live || call.waiting)
        XCTAssertEqual(OpticalResponse.results.count,0)
        call.sheet = nil
        call.typeQuestion("Unrelated question.")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertFalse(try XCTUnwrap(OpticalResponse.results.first).quoted)
        call.attachReply()
        XCTAssertNotNil(call.selectedQuote)
        call.typeQuestion("What does the selected text say?")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertTrue(try XCTUnwrap(OpticalResponse.results.last).quoted)
        XCTAssertNil(call.selectedQuote)
        call.typeQuestion("Another question.")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        let final = try XCTUnwrap(OpticalResponse.results.last)
        XCTAssertFalse(final.quoted)
        XCTAssertEqual(final.frames,0)
        XCTAssertTrue(voice.said.isEmpty)
        call.attachReply()
        try call.account.expireFixture()
        XCTAssertNil(call.selectedQuote)
        XCTAssertTrue(call.inbox.reply.isEmpty)
        XCTAssertTrue(call.parked.isEmpty)
        call.end()
    }

    func testSignOutDoesNotExposePreviousTopicToAnotherAccount() async throws {
        let (call,voice) = try await session()
        voice.onWords?("Private question",true)
        for _ in 0..<50 where call.waiting { try await Task.sleep(for:.milliseconds(20)) }
        call.switchTopic()
        XCTAssertTrue(call.hasUnsavedTurns)
        try call.account.expireFixture()
        XCTAssertTrue(call.parked.isEmpty)
        try call.account.switchFixture("sim",subject:"sim")
        XCTAssertEqual(call.parked.count,1)
        try call.account.expireFixture()
        try call.account.switchFixture("other",subject:"other")
        XCTAssertTrue(call.parked.isEmpty)
        call.end()
    }

    func testQuickReturnClearsCameraAndMicWithoutRecreatingDevice() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        do {
            let mock = try kit.pairGlasses(model:.rayBanMeta)
            kit.permissions.set(.camera,.granted)
            mock.powerOn()
            mock.don()
            try await Task.sleep(for:.milliseconds(980))
            let file = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"Calibration",withExtension:"mp4"))
            mock.services.camera.setCameraFeed(fileURL:file)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OpticalResponse.self]
            let account = Account(localTest:ChatService(session:URLSession(configuration:config)))
            await account.discover()
            let audio = StubVoice()
            let video = VisualInput(standbyDuration:5)
            video.prepare(Wearables.shared)
            for _ in 0..<60 where !video.available || !video.registered { try await Task.sleep(for:.milliseconds(100)) }
            let call = ConversationSession(account:account,audio:audio,video:video)
            call.prefs.quickReturn = true
            call.select(.glasses)
            for pass in 1...3 {
                let start = video.now
                call.begin()
                for _ in 0..<150 where (!video.hasView || call.connecting) && call.message == nil { try await Task.sleep(for:.milliseconds(70)) }
                XCTAssertTrue(call.live && video.hasView && audio.recorded,call.message ?? video.status)
                let stats = try XCTUnwrap(video.lastConnection)
                print("DAT return",pass,"reused",stats.reused,"seconds",stats.seconds,"device starts",video.deviceStarts)
                XCTAssertTrue(video.pictures(onset:nil,now:video.now).allSatisfy { $0.time >= start })
                XCTAssertEqual(video.deviceStarts,1)
                XCTAssertEqual(stats.reused,pass>1)
                if pass==2 { call.end() } else { call.pause() }
                XCTAssertTrue(video.standby)
                XCTAssertEqual(call.source,.glasses)
                XCTAssertEqual(video.running,.voice)
                XCTAssertFalse(audio.recorded || video.hasView)
                XCTAssertNil(video.preview)
                XCTAssertNil(video.currentStill())
                XCTAssertTrue(video.pictures(onset:nil,now:video.now).isEmpty)
                try await Task.sleep(for:.milliseconds(140))
                XCTAssertNil(video.lastFrame)
            }
            call.background(true)
            XCTAssertFalse(video.standby)
            call.end()
        } catch {
            await kit.disable()
            throw error
        }
        await kit.disable()
    }
    func testHeadTurnWithDATAndLocalSSEThenVoiceOnly() async throws {
        try? Wearables.configure()
        let kit = MockDeviceKit.shared
        kit.enable()
        let mock = try kit.pairGlasses(model:.rayBanMeta)
        let url = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"Calibration",withExtension:"mp4"))
        kit.permissions.set(.camera,.granted)
        mock.powerOn()
        mock.don()
        try await Task.sleep(for:.milliseconds(980))
        mock.services.camera.setCameraFeed(fileURL:url)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OpticalResponse.self]
        let account = Account(localTest:ChatService(session:URLSession(configuration:config)))
        await account.discover()
        let audio = StubVoice()
        let video = VisualInput()
        video.prepare(Wearables.shared)
        for _ in 0..<60 where !video.available || !video.registered {
            try await Task.sleep(for:.milliseconds(100))
        }
        OpticalResponse.reset()
        let call = ConversationSession(account:account,audio:audio,video:video)
        call.select(.glasses)
        call.begin()
        for _ in 0..<140 where (!video.hasView || call.connecting) && call.message == nil { try await Task.sleep(for:.milliseconds(80)) }
        XCTAssertTrue(call.live && video.hasView,call.message ?? video.status)
        audio.onWords?("帮我看看",false)
        try await Task.sleep(for:.milliseconds(550))
        audio.onWords?("帮我看看这里",false)
        try await Task.sleep(for:.milliseconds(550))
        audio.onWords?("帮我看看这里是什么",true)
        for _ in 0..<100 where call.waiting { try await Task.sleep(for:.milliseconds(40)) }
        XCTAssertEqual(call.dialogue.turns.count,1)
        XCTAssertEqual(call.dialogue.turns.last?.source,.glasses)
        XCTAssertNotNil(call.dialogue.turns.last?.snapshot)
        try await Task.sleep(for:.milliseconds(570))
        audio.onWords?("现在跟刚才有什么不同",true)
        for _ in 0..<100 where call.waiting { try await Task.sleep(for:.milliseconds(40)) }
        XCTAssertEqual(call.dialogue.turns.count,2)
        XCTAssertEqual(audio.said.count,2)
        XCTAssertEqual(call.dialogue.turns.compactMap(\.snapshot).count,1)
        call.openDot()
        XCTAssertNotNil(call.handoffImage)
        XCTAssertFalse(audio.recorded)
        XCTAssertFalse(call.live)
        XCTAssertNil(video.image)
        XCTAssertNil(call.dialogue.turns.last?.snapshot)
        call.discardHandoff()
        call.sheet = nil
        call.select(.voice)
        call.begin()
        for _ in 0..<30 where !call.live { try await Task.sleep(for:.milliseconds(30)) }
        audio.onWords?("只说结论",true)
        for _ in 0..<100 where call.waiting { try await Task.sleep(for:.milliseconds(40)) }
        let reports = OpticalResponse.results
        XCTAssertEqual(reports.map(\.inputCount),[1,3,5])
        XCTAssertTrue(reports.allSatisfy(\.valid))
        XCTAssertEqual(reports.map(\.previous),[false,true,false])
        XCTAssertTrue([1,2].contains(reports.first?.frames ?? -1))
        XCTAssertEqual(reports.dropFirst().map(\.frames),[2,0])
        voiceStop(call,audio:audio)
        await kit.disable()
    }
    private func voiceStop(_ call:ConversationSession,audio:StubVoice) {
        audio.onWords?("结束对话",true)
        XCTAssertTrue(call.confirmEnd)
        XCTAssertFalse(audio.recorded || call.live)
        call.end()
        XCTAssertTrue(call.dialogue.transcript.isEmpty)
        XCTAssertFalse(audio.recorded || call.live)
    }
    func testPausePreventsSubsequentUpload() async throws {
        let (call, voice) = try await session()
        voice.onWords?("暂停。",true)
        XCTAssertFalse(voice.recorded)
        try await Task.sleep(for:.milliseconds(65))
        voice.onWords?("绝不应该发送",true)
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertTrue(call.paused)
        XCTAssertFalse(voice.recorded)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(voice.said.isEmpty)
    }
    func testGlassesSoundCheckFollowsPlaybackSettingAndCancelsOnExit() async throws {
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
            let audio = StubVoice()
            let video = VisualInput()
            video.prepare(Wearables.shared)
            let call = ConversationSession(audio:audio,video:video)
            let original = call.prefs.stopDuringReply
            defer { call.stopTesting(); call.prefs.stopDuringReply = original }
            for _ in 0..<50 where !video.available || !video.registered {
                try await Task.sleep(for:.milliseconds(100))
            }
            call.prefs.stopDuringReply = false
            call.begin(test:true,testSource:.glasses)
            for _ in 0..<120 where (!video.hasView || call.connecting) && call.testing { try await Task.sleep(for:.milliseconds(100)) }
            XCTAssertEqual(call.source,.voice, "Device tests use their own source")
            XCTAssertTrue(video.hasView,call.message ?? video.status)
            call.testSound()
            XCTAssertEqual(audio.said.count,1)
            XCTAssertFalse(video.released)
            audio.onPlaybackEnd?()
            call.prefs.stopDuringReply = true
            let start = video.now
            call.testSound()
            call.testSound()
            for _ in 0..<80 where audio.said.count < 2 && call.testing { try await Task.sleep(for:.milliseconds(50)) }
            XCTAssertEqual(audio.said.count,2)
            XCTAssertEqual(audio.said.last,"试音，" + call.testPhrase)
            XCTAssertTrue(video.released)
            XCTAssertNil(video.image)
            audio.onPlaybackEnd?()
            for _ in 0..<120 where (!video.hasView || call.connecting) && call.testing { try await Task.sleep(for:.milliseconds(100)) }
            XCTAssertGreaterThan(video.lastFrame ?? 0,start,call.message ?? video.status)
            call.testSound()
            call.stopTesting()
            audio.onPlaybackEnd?()
            try await Task.sleep(for:.milliseconds(500))
            XCTAssertEqual(audio.said.count,2)
            XCTAssertEqual(call.testPhrase,"")
            XCTAssertFalse(audio.recorded || call.testing || call.live || call.waiting)
            XCTAssertNil(video.image)
            XCTAssertEqual(video.running,.voice)
        } catch {
            await kit.disable()
            throw error
        }
        await kit.disable()
    }
    func testFieldCheckStopsBeforeInferenceOnRefreshErrorOrManualOverride() async throws {
        // Use the isolated simulator defaults. These failures must never spend
        // an inference attempt, change a manual choice or disclose a credential.
        var messages = Set<String>()
        let file = URL.cachesDirectory.appendingPathComponent("FieldTrial6.json")
        let before = try? Data(contentsOf:file)
        defer {
            if let before { try? before.write(to:file,options:.atomic) }
            else { try? FileManager.default.removeItem(at:file) }
        }
        for server in [RevokedRefresh.self, TemporaryOutage.self, LocalResponse.self] as [LocalResponse.Type] {
            let manual = server == LocalResponse.self
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [server]
            let account = Account(localTest:ChatService(session:URLSession(configuration:config)),expiredFixture:!manual)
            if manual {
                await account.discover()
                account.select(try XCTUnwrap(account.chosen))
                XCTAssertFalse(account.automatic)
            }
            let message = await account.fieldTrial { _ in XCTFail("No exercise should have started.") }
            messages.insert(message)
            let report = try JSONDecoder().decode(FieldTrialReport.self,from:Data(contentsOf:file))
            XCTAssertEqual(report.attempts,0)
            XCTAssertEqual(report.status,message)
            XCTAssertTrue(report.samples.isEmpty)
            XCTAssertNil(report.selected)
            XCTAssertFalse(message.contains("simulator-fixture"))
            if manual {
                XCTAssertTrue(account.ready)
                XCTAssertFalse(account.automatic)
                XCTAssertTrue(message.contains("手动"))
            } else {
                XCTAssertFalse(account.ready)
                XCTAssertTrue(message.contains(try XCTUnwrap(account.notice)))
                XCTAssertEqual(account.plan,server == TemporaryOutage.self)
            }
            print("FIELD PRECHECK ·",manual ? "manual" : account.plan ? "temporary" : "expired",
                  "· attempts",report.attempts,"·",report.status)
        }
        XCTAssertEqual(messages.count,3)
    }

    func testRevokedAndTemporaryRefreshAreDifferent() async throws {
        for server in [RevokedRefresh.self, TemporaryOutage.self] as [LocalResponse.Type] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [server]
            let account = Account(localTest:ChatService(session:URLSession(configuration:config)), expiredFixture:true)
            await account.discover()
            XCTAssertEqual(account.rows.count,1)
            XCTAssertEqual(account.plan, server == TemporaryOutage.self)
            XCTAssertEqual(account.rows[0].hasSession, server == TemporaryOutage.self)
            XCTAssertFalse(account.ready)
            XCTAssertEqual(account.lastID,"sim")
        }
    }
    func testDirectionCorrectionPassesButExactPlaybackDoesNot() async throws {
        BargeInResponse.reset()
        let (call,voice) = try await session(BargeInResponse.self)
        defer { call.end() }
        voice.onWords?("我问的是哪个出口",true)
        for _ in 0..<60 where voice.said.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(call.waiting)
        voice.simulatedPlayback = "前面应该走左边出口"
        voice.onWords?("前面应该走左边出口。",true)
        XCTAssertEqual(BargeInResponse.requests.count,1)
        XCTAssertTrue(call.waiting)
        voice.onWords?("前面应该走右边出口。",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertEqual(BargeInResponse.requests.count,2)
        XCTAssertTrue(BargeInResponse.requests.last?.contains("右边出口") == true)
        XCTAssertEqual(call.dialogue.turns.count,1)
        XCTAssertEqual(call.dialogue.turns.last?.question,"前面应该走右边出口。")
    }
    func testSpokenCorrectionKeepsUnfinishedQuestionWithoutPartialAnswer() async throws {
        BargeInResponse.reset()
        let (call, voice) = try await session(BargeInResponse.self)
        defer { call.end() }
        voice.onWords?("给我讲个一分钟的故事",true)
        for _ in 0..<60 where voice.said.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(call.waiting)
        XCTAssertEqual(voice.said,["尚未说完的海岛故事。"])
        voice.onWords?("等一下",false)
        voice.onWords?("等一下，只用一句话",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        let sent = try XCTUnwrap(BargeInResponse.requests.last)
        XCTAssertEqual(BargeInResponse.requests.count,2)
        XCTAssertTrue(sent.contains("给我讲个一分钟的故事"))
        XCTAssertTrue(sent.contains("只用一句话"))
        XCTAssertFalse(sent.contains("尚未说完"))
        XCTAssertFalse(sent.contains("input_image"))
        XCTAssertEqual(call.dialogue.transcript.count,1)
        XCTAssertEqual(call.dialogue.turns.last?.answer,"桌上有两本书。")
    }
    func testExplicitStopClearsCorrectionBeforeNewQuestion() async throws {
        BargeInResponse.reset()
        let (call, voice) = try await session(BargeInResponse.self)
        defer { call.end() }
        voice.onWords?("放弃的原问题",true)
        for _ in 0..<60 where voice.said.isEmpty { try await Task.sleep(for:.milliseconds(25)) }
        voice.onWords?("打断",false)
        voice.onWords?("打断",true)
        voice.onWords?("新问题",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        let sent = try XCTUnwrap(BargeInResponse.requests.last)
        XCTAssertEqual(BargeInResponse.requests.count,2)
        XCTAssertTrue(sent.contains("新问题"))
        XCTAssertFalse(sent.contains("放弃的原问题"))
        XCTAssertFalse(sent.contains("尚未说完"))
    }
    func testInterruptionCancelsPendingQuestion() async throws {
        let (call, voice) = try await session(TimeoutResponse.self)
        voice.onWords?("先问这个",true)
        try await Task.sleep(for:.milliseconds(340))
        XCTAssertTrue(call.waiting)
        voice.onWords?("打断",true)
        try await Task.sleep(for:.milliseconds(310))
        XCTAssertTrue(call.live)
        XCTAssertFalse(call.waiting)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(voice.said.isEmpty)
        call.end()
    }
    func testEndPreventsPendingSpeech() async throws {
        let (call, voice) = try await session()
        voice.onWords?("还没说完",false)
        call.end()
        try await Task.sleep(for:.milliseconds(1180))
        XCTAssertFalse(voice.recorded)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(voice.said.isEmpty)
    }
    func testAccessLostStopsLiveInput() async throws {
        let (call, voice) = try await session(DeniedResponse.self)
        voice.onWords?("检查",true)
        try await Task.sleep(for:.milliseconds(520))
        XCTAssertTrue(call.paused)
        XCTAssertFalse(voice.recorded)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(call.message?.contains("授权") == true)
    }
    func testStreamCutOffIsNotAddedToHistory() async throws {
        let (call, voice) = try await session(PartialResponse.self)
        voice.onWords?("继续",true)
        try await Task.sleep(for:.milliseconds(520))
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertTrue(call.incomplete)
        XCTAssertEqual(call.response,"话没说完。")
        XCTAssertFalse(call.waiting)
        XCTAssertTrue(call.message?.contains("中断") == true)
        call.end()
    }
    func testOpeningHistoryStopsSensorsButAllowsCurrentTextToFinish() async throws {
        let (call,voice) = try await session()
        voice.onWords?("查看记录时别丢掉这一问",true)
        XCTAssertTrue(call.waiting)
        call.review()
        XCTAssertEqual(call.sheet,.history)
        XCTAssertTrue(call.waiting)
        XCTAssertFalse(voice.recorded || call.live)
        XCTAssertThrowsError(try call.saveSession(title:"未完成"))
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(voice.said.isEmpty)
        XCTAssertTrue(call.paused)
        XCTAssertFalse(call.incomplete)
        XCTAssertEqual(call.dialogue.transcript.count,1)
        XCTAssertEqual(call.dialogue.transcript.first?.answer,"桌上有两本书。")
        XCTAssertNil(call.dialogue.transcript.first?.snapshot)
        call.end()
    }
    func testDotDoesNotSilentlySubstituteAnOlderTurn() async throws {
        let (call,voice) = try await session()
        voice.onWords?("以前完成的问题",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        voice.onWords?("刚才这个问题",true)
        call.openDot()
        XCTAssertTrue(call.incomplete)
        XCTAssertTrue(call.dotDraft.contains("刚才这个问题"))
        XCTAssertFalse(call.dotDraft.contains("以前完成的问题"))
        XCTAssertTrue(call.dotDraft.contains("中断"))
        XCTAssertEqual(call.dialogue.transcript.count,1)
        call.end()
    }
    func testUnsentDictationAppearsOnlyInTheExplicitHandoff() async throws {
        let (call,voice) = try await session()
        voice.onWords?("还没有发出去的一句话",false)
        call.openDot()
        XCTAssertFalse(call.live || voice.recorded || call.waiting)
        XCTAssertEqual(call.dotDraft,"还没有发出去的一句话")
        call.discardHandoff()
        XCTAssertTrue(call.dotDraft.isEmpty)
        call.end()
    }
    func testTypingDoesNotActivateSelectedCameraOrSaveTheWrongSource() async throws {
        let (call,voice) = try await session()
        call.pause()
        call.select(.phone)
        call.typeQuestion("输入一句文字")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertFalse(voice.recorded || call.live)
        XCTAssertEqual(call.video.running,.voice)
        XCTAssertTrue(call.typedTurn)
        XCTAssertEqual(call.dialogue.turns.last?.kind,"打字 · 无图")
        let saved = Checkpoint(title:"测试",dialogue:call.dialogue)
        XCTAssertTrue(saved.restore().turns.last?.typed == true)
        XCTAssertNil(saved.restore().turns.last?.snapshot)
        call.end()
    }
    func testNothingRunsBehindSheet() async throws {
        let (call,voice) = try await session()
        call.pause()
        call.sheet = .history
        call.begin()
        try await Task.sleep(for:.milliseconds(130))
        XCTAssertFalse(voice.recorded)
        call.end()
    }
    func testCheckpointRestoresWithoutStartingSensorsAndCanBeUpdated() async throws {
        let (call,voice) = try await session()
        voice.onWords?("桌上有什么？",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        call.pause()
        try call.saveSession(title:"一起看书")
        let id = try XCTUnwrap(call.savedSession?.id)
        let store = try call.account.archive()
        defer { try? store.delete(id) }
        call.end()
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        XCTAssertNil(call.savedSession)
        try call.restoreSession(id)
        XCTAssertEqual(call.question,"桌上有什么？")
        XCTAssertEqual(call.response,"桌上有两本书。")
        XCTAssertEqual(call.source,.voice)
        XCTAssertTrue(call.paused)
        XCTAssertFalse(call.live || voice.recorded)
        XCTAssertNil(call.dialogue.turns.last?.snapshot)
        call.typeQuestion("翻译成英文")
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertEqual(call.dialogue.turns.count,2)
        XCTAssertEqual(try store.load(id).lines.count,1)
        try call.saveSession(title:"一起看书 · 续")
        XCTAssertEqual(call.savedSession?.id,id)
        XCTAssertEqual(try store.load(id).lines.count,2)
        XCTAssertThrowsError(try call.restoreSession(UUID()))
        XCTAssertEqual(call.dialogue.turns.count,2)
        try call.deleteSession(id)
        XCTAssertNil(call.savedSession)
        XCTAssertThrowsError(try store.load(id))
        XCTAssertEqual(call.dialogue.turns.count,2)
        call.end()
    }
    func testDotHandoffStopsPendingTurnAndNeverRestartsVoice() async throws {
        let (call,voice) = try await session(TimeoutResponse.self)
        voice.onWords?("这句还没回答",true)
        XCTAssertTrue(call.waiting)
        call.openDot()
        XCTAssertEqual(call.sheet,.dot)
        XCTAssertTrue(call.paused)
        XCTAssertFalse(call.waiting || call.live || voice.recorded)
        XCTAssertNil(call.handoffImage)
        call.background(true)
        call.background(false)
        call.discardHandoff()
        call.sheet = nil
        voice.onWords?("不该传给 GPT",true)
        XCTAssertFalse(call.live || voice.recorded || call.waiting)
        XCTAssertTrue(call.dialogue.turns.isEmpty)
        call.end()
    }
    func testExpiredLoginLocksDraftUntilOriginalIdentityReturns() async throws {
        let (call,voice) = try await session()
        voice.onWords?("我的问题",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(call.hasUnsavedTurns)
        call.openDot()
        try call.account.expireFixture()
        XCTAssertFalse(call.account.signed)
        XCTAssertTrue(call.hasLockedConversation)
        XCTAssertNil(call.sheet)
        XCTAssertFalse(call.hasSession || voice.recorded)
        XCTAssertTrue(call.response.isEmpty && call.dialogue.transcript.isEmpty)
        XCTAssertThrowsError(try call.account.archive())
        call.openDot()
        XCTAssertTrue(DotLink.draft(for:call.dialogue.turns.last).isEmpty)
        XCTAssertNil(call.handoffImage)
        call.sheet = nil
        try call.account.switchFixture("sim",subject:"sim")
        XCTAssertEqual(call.dialogue.transcript.first?.question,"我的问题")
        XCTAssertTrue(call.hasUnsavedTurns && call.paused)
        XCTAssertFalse(call.hasLockedConversation || voice.recorded || call.live)
        try call.account.expireFixture()
        try call.account.switchFixture("other",subject:"other")
        XCTAssertFalse(call.hasSession || call.hasLockedConversation)
        XCTAssertTrue(call.dialogue.transcript.isEmpty)
        try call.account.switchFixture("sim",subject:"sim")
        XCTAssertTrue(call.dialogue.transcript.isEmpty)
    }
    func testSwitchDoesNotExposeOldArchiveOrTurn() async throws {
        let (call,voice) = try await session()
        voice.onWords?("私密内容",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        call.pause()
        try call.saveSession(title:"不能跨账号显示")
        XCTAssertFalse(call.hasUnsavedTurns)
        let before = try call.account.archive()
        let id = try XCTUnwrap(call.savedSession?.id)
        defer { try? before.delete(id) }
        call.sheet = .history
        try call.account.switchFixture("sim-another",subject:"other")
        XCTAssertNil(call.sheet)
        XCTAssertNil(call.savedSession)
        XCTAssertTrue(call.dialogue.transcript.isEmpty)
        XCTAssertThrowsError(try call.restoreSession(id))
        try call.account.switchFixture("sim",subject:"sim")
        try call.restoreSession(id)
        XCTAssertEqual(call.question,"私密内容")
        XCTAssertFalse(call.live || voice.recorded)
    }
    func testSpokenEndCommandInResponsePausesWithoutClearing() async throws {
        let (call,voice) = try await session()
        voice.onWords?("介绍一下控制口令",true)
        for _ in 0..<60 where call.waiting { try await Task.sleep(for:.milliseconds(25)) }
        voice.simulatedPlayback = "你可以说结束对话。"
        voice.onWords?("结束对话。",true)
        XCTAssertTrue(call.paused)
        XCTAssertFalse(call.live || voice.recorded)
        XCTAssertEqual(call.dialogue.turns.count,1)
        XCTAssertTrue(call.message?.contains("保留") == true)
        call.end()
    }
}
#endif
