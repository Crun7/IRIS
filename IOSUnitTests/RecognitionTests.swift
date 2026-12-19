#if targetEnvironment(simulator)
@testable import Iris
import XCTest
import CryptoKit

@MainActor final class RecognitionTests:XCTestCase {
    func testLanguageDoesNotChangeRecordingOrVoicePreferences() throws {
        let suite = "iris.preferences."+UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { store.removePersistentDomain(forName:suite) }
        let prefs = Preferences(defaults:store,provisionedDot:nil)
        prefs.language = "zh-CN"
        prefs.speed = .brisk
        prefs.voice = "fixture"
        prefs.recognition = .small
        prefs.interfaceLanguage = .english
        let restored = Preferences(defaults:store,provisionedDot:nil)
        XCTAssertEqual(restored.language,"zh-CN")
        XCTAssertEqual(restored.interfaceLanguage,.english)
        XCTAssertEqual(restored.speed,.brisk)
        XCTAssertEqual(restored.voice,"fixture")
        XCTAssertEqual(restored.recognition,.small)
        XCTAssertTrue(restored.foregroundSpeech)
        restored.interfaceLanguage = .system
        XCTAssertNil(store.object(forKey:InterfaceLanguage.key))
        XCTAssertEqual(InterfaceLanguage.english.text("Device test"),"Device test")
        XCTAssertEqual(InterfaceLanguage.chinese.text("Device test"),"设备测试")
        XCTAssertEqual(InterfaceLanguage.chinese.text("Follow system"),"跟随系统")
        XCTAssertEqual(InterfaceLanguage.english.text("New topic"),"New topic")
    }

    func testPerLanguageSelectionIncludingDelayedInstallAndRemoval() throws {
        let suite = "iris.language-group."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let prefs = Preferences(defaults:defaults,provisionedDot:nil)
        prefs.language = "zh-CN"
        XCTAssertEqual(prefs.recognition,.system)
        prefs.recognition = .paraformer
        prefs.language = "en-GB"
        XCTAssertEqual(prefs.recognition,.system)
        prefs.selectRecognizer(.senseVoice,for:.cantonese)
        XCTAssertEqual(prefs.recognition,.system)
        prefs.selectRecognizer(.paraformer,for:.english)
        XCTAssertEqual(prefs.recognition,.system)
        prefs.recognition = .parakeet
        prefs.language = "en-US"
        XCTAssertEqual(prefs.recognition,.parakeet)
        prefs.language = "zh-CN"
        XCTAssertEqual(prefs.recognition,.paraformer)
        prefs.language = "zh-HK"
        XCTAssertEqual(prefs.recognition,.senseVoice)
        prefs.selectRecognizer(.senseVoice,for:.mandarin)
        prefs.forgetRecognizer(.senseVoice)
        XCTAssertEqual(prefs.recognition,.system)
        prefs.language = "zh-CN"
        XCTAssertEqual(prefs.recognition,.system)
        prefs.language = "en-US"
        XCTAssertEqual(prefs.recognition,.parakeet)
        defaults.set("paraformer",forKey:RecognitionLanguage.english.key)
        XCTAssertEqual(RecognitionChoice.read(defaults,language:"en-US"),.system)
    }

    func testAppleRuntimeDoesNotConfuseAvailabilityWithReadinessOrLanguage() {
        let mandarin = Locale(identifier:"zh-Hans-CN")
        let cantonese = Locale(identifier:"zh-Hant-HK")
        XCTAssertTrue(AppleSpeechPlan.matches("zh-HK",cantonese))
        XCTAssertTrue(AppleSpeechPlan.matches("zh-HK",Locale(identifier:"yue-HK")))
        XCTAssertFalse(AppleSpeechPlan.matches("zh-CN",cantonese))
        XCTAssertFalse(AppleSpeechPlan.matches("zh-HK",mandarin))
        XCTAssertTrue(AppleSpeechPlan.matches("zh-CN",mandarin))
        let unavailable = AppleSpeechPlan.Resource(engine:.transcriber,locale:mandarin,installed:false)
        let dictation = AppleSpeechPlan.Resource(engine:.dictation,locale:mandarin,installed:true)
        let upgraded = AppleSpeechPlan.Resource(engine:.transcriber,locale:mandarin,installed:true)
        let plan = AppleSpeechPlan(resources:[unavailable,dictation])
        XCTAssertEqual(plan.ready?.engine,.dictation)
        XCTAssertEqual(plan.upgrade?.engine,.transcriber)
        XCTAssertNil(AppleSpeechPlan(resources:[unavailable]).ready)
        XCTAssertEqual(AppleSpeechPlan(resources:[upgraded,dictation]).ready?.engine,.transcriber)
        XCTAssertNil(AppleSpeechPlan(resources:[upgraded,dictation]).upgrade)
    }

    func testAppleSpeechCannotRepeatCommittedOrDiscardedWords() {
        var fence = RecognitionBoundary()
        XCTAssertNil(fence.advance(by:10,for:fence.generation))
        fence.move(listening:true)
        let old = fence.generation
        XCTAssertEqual(fence.advance(by:16000,for:old),0)
        XCTAssertTrue(fence.accepts(start:5,end:15000))
        fence.move(listening:true)
        XCTAssertFalse(fence.accepts(start:5,end:15000))
        XCTAssertNil(fence.advance(by:5000,for:old))
        XCTAssertEqual(fence.advance(by:16000,for:fence.generation),16000)
        XCTAssertFalse(fence.accepts(start:5,end:17000))
        XCTAssertTrue(fence.accepts(start:16000,end:32000))
        fence.move(listening:false)
        XCTAssertFalse(fence.accepts(start:16000,end:32000))
    }

    func testSharedDetectorSurvivesRemovalOfACoreMLPack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let manager = FileManager.default
        defer { try? manager.removeItem(at:dir) }
        let files = RecognitionFiles(directory:dir)
        for item in RecognitionChoice.senseVoice.assets + [.base] {
            let dest = files.path(for:item)
            try manager.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
            manager.createFile(atPath:dest.path,contents:Data())
            let handle = try FileHandle(forWritingTo:dest)
            try handle.truncate(atOffset:UInt64(item.bytes))
            try handle.close()
        }
        XCTAssertTrue(files.installed(.senseVoice))
        XCTAssertTrue(files.installed(.base))
        try files.remove(.base)
        XCTAssertTrue(files.installed(.senseVoice))
        XCTAssertTrue(files.present(.detector))
        try files.remove(.senseVoice)
        XCTAssertFalse(files.present(.detector))
        XCTAssertFalse(manager.fileExists(atPath:files.folder(.senseVoice).path))
    }

    func testFabricatedOrBrokenDownloadsCannotLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let manager = FileManager.default
        try manager.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? manager.removeItem(at:dir) }
        let files = RecognitionFiles(directory:dir)
        XCTAssertTrue(files.installed(.system))
        XCTAssertFalse(files.installed(.base))
        XCTAssertEqual(files.requiredBytes(.small),190970585)
        let input = Data("fixture".utf8)
        let digest = SHA256.hash(data:input).map{String(format:"%02x",$0)}.joined()
        let sample = RecognitionAsset(file:"sample",bytes:Int64(input.count),sha256:digest,url:RecognitionAsset.base.url)
        let path = files.path(for:sample)
        try input.write(to:path)
        try files.verified(sample,file:path,cancelled:{false})
        XCTAssertThrowsError(try files.verified(sample,file:path,cancelled:{true}))
        try Data("broken!".utf8).write(to:path)
        XCTAssertThrowsError(try files.verified(sample,file:path,cancelled:{false}))
        let link = dir.appendingPathComponent("linked")
        try manager.createSymbolicLink(at:link,withDestinationURL:path)
        XCTAssertThrowsError(try files.verified(sample,file:link,cancelled:{false}))
        XCTAssertThrowsError(try files.verify(.small,cancelled:{false}))
        for file in [RecognitionAsset.base,.small,.detector] {
            let target = files.path(for:file)
            manager.createFile(atPath:target.path,contents:Data())
            let handle = try FileHandle(forWritingTo:target)
            try handle.truncate(atOffset:UInt64(file.bytes))
            try handle.close()
        }
        XCTAssertTrue(files.installed(.small))
        XCTAssertThrowsError(try files.verify(.small,cancelled:{false}))
        try files.remove(.base)
        XCTAssertFalse(files.installed(.base))
        XCTAssertTrue(files.present(.detector))
        try files.remove(.small)
        XCTAssertFalse(files.present(.detector))
    }

    func testBluetoothAndPhoneFormatsResampleOnAContinuousClock() throws {
        for rate in [8000.0,16000,24000,44100,48000] {
            let converter = InputResampler()
            var rendered = [Float]()
            let size = Int(rate)
            for i in stride(from:0,to:size,by:1024) {
                let samples = (i..<min(size,i+1024)).map{Float(sin(Double($0)*2*Double.pi*440/rate))*0.25}
                rendered += try converter.samples(samples,rate:rate)
            }
            XCTAssertTrue(rendered.allSatisfy(\.isFinite))
            XCTAssertEqual(rendered.count,16000,accuracy:192)
            XCTAssertGreaterThan(rendered.max() ?? 0,0.2)
        }
        XCTAssertThrowsError(try InputResampler().samples([0],rate:0))
    }

    func testCancelledRecognizerCannotAcceptAnotherFrame() {
        let ticket = RecognitionTicket()
        XCTAssertFalse(ticket.cancelled)
        ticket.cancel()
        ticket.cancel()
        XCTAssertTrue(ticket.cancelled)
    }
}
#endif
