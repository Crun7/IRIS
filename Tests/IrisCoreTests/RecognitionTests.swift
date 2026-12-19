import Foundation
import XCTest
@testable import IrisCore

final class RecognitionTests:XCTestCase {
    func testDetectorRequiresSeveralFramesAndKeepsAnOnsetAndTail() {
        var detector = SpeechSegmenter(delay:0.95)
        let samples = [Float](repeating:0.25,count:512)
        let frame = SpeechSegmenter.seconds
        var clips = [SpeechSegmenter.Clip]()
        var starts = 0
        for i in 1...80 {
            let p:Float = i==4 || (15...30).contains(i) || (60...62).contains(i) ? 0.92 : 0.01
            switch detector.receive(samples,probability:p,at:Double(i)*frame) {
            case .started: starts += 1
            case .clip(let segment):clips.append(segment)
            default:break
            }
        }
        XCTAssertEqual(starts,2)
        XCTAssertEqual(clips.count,1)
        if let first = clips.first {
            XCTAssertEqual(first.start,14*frame,accuracy:0.0001)
            XCTAssertEqual(first.end,30*frame,accuracy:0.0001)
            XCTAssertGreaterThan(first.samples.count,512*16)
            XCTAssertLessThan(first.samples.count,512*48)
        }
    }

    func testManualPauseAndLongUtteranceBounds() {
        var detector = SpeechSegmenter(delay:1.6)
        let buffer = [Float](repeating:0.1,count:512)
        var clips = 0, overflow = 0
        for i in 1...1100 {
            let silent = (21...47).contains(i) || (69...130).contains(i) || i>1020
            switch detector.receive(buffer,probability:silent ? 0.02:0.92,at:Double(i)*0.032) {
            case .clip: clips += 1
            case .tooLong: overflow += 1
            default: break
            }
        }
        XCTAssertEqual(clips,1,"A short pause must not create two turns.")
        XCTAssertEqual(overflow,1,"Long audio must never auto-submit a truncated turn.")
    }

    func testLanguageAndRecognizerPreferencesAreIndependent() throws {
        let suite = "iris.language.tests."+UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { prefs.removePersistentDomain(forName:suite) }
        XCTAssertEqual(InterfaceLanguage.read(prefs),.system)
        XCTAssertEqual(RecognitionChoice.read(prefs),.system)
        prefs.set("zh-HK",forKey:"language")
        prefs.set(["en-GB","zh-Hans"],forKey:"AppleLanguages")
        prefs.set("small",forKey:RecognitionLanguage.mandarin.key)
        for choice in [InterfaceLanguage.english,.chinese,.system] {
            choice.save(to:prefs)
            XCTAssertEqual(InterfaceLanguage.read(prefs),choice)
            XCTAssertEqual(RecognitionChoice.read(prefs),.small)
            XCTAssertEqual(prefs.string(forKey:"language"),"zh-HK")
            XCTAssertEqual(prefs.stringArray(forKey:"AppleLanguages"),["en-GB","zh-Hans"])
        }
        XCTAssertNil(prefs.object(forKey:InterfaceLanguage.key))
        prefs.set("unknown",forKey:InterfaceLanguage.key)
        XCTAssertEqual(InterfaceLanguage.read(prefs),.system)
        XCTAssertEqual(InterfaceLanguage.english.text("Unknown phrase"),"Unknown phrase")
    }

    func testOneRecognitionDefaultAndLanguageAppropriateAlternatives() {
        XCTAssertEqual(RecognitionLanguage("zh-CN").options,[.system,.senseVoice,.paraformer,.base,.small])
        XCTAssertEqual(RecognitionLanguage("zh-HK").options,[.system,.senseVoice,.base,.small])
        XCTAssertEqual(RecognitionLanguage("en-GB").options,[.system,.parakeet,.base,.small])
        XCTAssertEqual(RecognitionLanguage("en-GB"),RecognitionLanguage("en-US"))
        for (choice,files,bytes) in [(RecognitionChoice.senseVoice,9,239913642),
                                     (.paraformer,17,222136057),(.parakeet,21,483105645)] {
            XCTAssertEqual(choice.assets.first,.detector)
            let model = choice.assets.dropFirst()
            XCTAssertEqual(Set(model.map(\.file)).count,files)
            XCTAssertEqual(model.reduce(0){$0+$1.bytes},Int64(bytes))
            XCTAssertTrue(model.allSatisfy { $0.file.hasPrefix(choice.rawValue+"/") })
        }
    }

    func testManifestAndInputOrder() throws {
        XCTAssertEqual(VisionSource.allCases,[.glasses,.phone,.voice])
        XCTAssertTrue(RecognitionChoice.system.assets.isEmpty)
        XCTAssertEqual(RecognitionChoice.base.assets.count,2)
        XCTAssertEqual(RecognitionChoice.small.assets.count,2)
        for asset in RecognitionChoice.allCases.flatMap(\.assets) {
            XCTAssertEqual(asset.url.scheme,"https")
            XCTAssertEqual(asset.url.host,"huggingface.co")
            XCTAssertEqual(asset.sha256.count,64)
            XCTAssertFalse(asset.url.absoluteString.contains("/main/"))
            XCTAssertFalse(asset.file.hasPrefix("/"))
            XCTAssertFalse(asset.file.contains(".."))
            XCTAssertFalse(asset.file.contains("//"))
            XCTAssertTrue(asset.bytes > 0)
            XCTAssertEqual(asset.url.pathComponents.last,asset.file.components(separatedBy:"/").last)
        }
        XCTAssertEqual(DotLink.task(in:"交给我的 Dot，问清楚。"),"问清楚。")
        XCTAssertNil(DotLink.task(in:"别交给我的 Dot，问清楚。"))
        XCTAssertFalse(DotLink.isCall("别呼叫小光。",name:"小光"))
    }

    func testLateTranscriptionNeverBorrowsAFrameFromTheNextObject() throws {
        var frames = VisualWindow()
        for t in [1.0,2.0,3.0,4.0] {
            frames.insert(.init(jpeg:Data([UInt8(t)]),time:t,source:.glasses))
        }
        let picked = frames.select(for:.glasses,onset:1,now:2.15)
        XCTAssertEqual(picked.map(\.time),[1,2])
        XCTAssertTrue(frames.select(for:.glasses,onset:0.1,now:0.9).isEmpty)
        XCTAssertTrue(frames.select(for:.phone,onset:1,now:2.15).isEmpty)
        XCTAssertEqual(frames.select(for:.glasses,onset:nil,now:4.2).last?.time,4)
    }
}
