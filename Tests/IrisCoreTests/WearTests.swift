import Foundation
import XCTest
@testable import IrisCore

final class WearTests:XCTestCase {
    func testLocalSpeechFormsPreserveAmbiguousCodes() {
        XCTAssertEqual(SpokenText.mandarin("下午2:30，门票£12.50。"),"下午两点半，门票十二英镑五十便士。")
        XCTAssertEqual(SpokenText.mandarin("上午8:05，差价£0.05"),"上午八点零五分，差价五便士")
        XCTAssertEqual(SpokenText.mandarin("B12、12:30、£1,200.50、£99.999、007"),"B12、12:30、£1,200.50、£99.999、007")
        XCTAssertTrue(FollowUp.textOnly("再短一点",hasHistory:true))
        XCTAssertTrue(FollowUp.textOnly("Say that in English.",hasHistory:true))
        XCTAssertFalse(FollowUp.textOnly("用英文说这个标牌上写了什么",hasHistory:true))
        XCTAssertFalse(FollowUp.textOnly("翻译成中文",hasHistory:false))
        XCTAssertFalse(FollowUp.textOnly("What about this one?",hasHistory:true))
        XCTAssertNil(LookBack.parse("你五秒前说了什么"))
        XCTAssertEqual(WearCommand.parse("读一下小光的回复",name:"小光"),.readReply)
        XCTAssertNil(WearCommand.parse("别读一下小光的回复",name:"小光"))
    }

    func testOnlyWholeCommandsSwitchOrRead() {
        for text in ["换个话题。","Iris，换个话题","Iris, new topic!","Switch topics."] {
            XCTAssertEqual(WearCommand.parse(text),.newTopic,text)
        }
        for phrase in ["别换个话题","我没说再说一遍","Please don't change topic","What does new topic mean?",
                       "再说一遍这五个字是什么意思","Cancel the alert after ten minutes","不要读回复"] {
            XCTAssertNil(WearCommand.parse(phrase),phrase)
        }
        XCTAssertEqual(WearCommand.parse("回到上个话题"),.previousTopic)
        XCTAssertEqual(WearCommand.parse("Read my Dot’s reply."),.readReply)
        XCTAssertEqual(WearCommand.parse("再说一遍"),.replay)
        XCTAssertEqual(WearCommand.parse("Say that again."),.replay)
        XCTAssertEqual(WearCommand.parse("Iris, turn on recall."),.recall(true))
        XCTAssertEqual(WearCommand.parse("关闭回看。"),.recall(false))
        XCTAssertNil(WearCommand.parse("打不开回看怎么回事"))
    }

    func testFindAndStopInBothLanguages() {
        XCTAssertEqual(WearCommand.parse("看到 7 号出口提醒我。"),.find("7 号出口"))
        XCTAssertEqual(WearCommand.parse("看到B12登机口时，提醒我"),.find("B12登机口"))
        XCTAssertEqual(WearCommand.parse("Iris, watch for Exit 7."),.find("Exit 7"))
        XCTAssertEqual(WearCommand.parse("Let me know when you see platform 3."),.find("platform 3"))
        XCTAssertEqual(WearCommand.parse("不用找了"),.stopFinding)
        XCTAssertNil(WearCommand.parse("不要看到7号出口就提醒我"))
        XCTAssertNil(WearCommand.parse("What if I tell you to watch for B12?"))
    }

    func testCloseNumbersWordsAndLanguagesDoNotCollide() {
        for target in ["7 号出口","EXIT 7","七号出口","Exit seven"] {
            for line in ["EXIT 7 →","７号出口","Way out 7","出口 7"] {
                XCTAssertTrue(SignText.matches(target,line:line),"\(target) — \(line)")
            }
            for line in ["GATE 7","EXIT 17","Exit 70","7号站台","17号出口","出口71","7A出口","L7出口","No match"] {
                XCTAssertFalse(SignText.matches(target,line:line),"\(target) — \(line)")
            }
        }
        XCTAssertTrue(SignText.matches("B12登机口",line:"Gate B12"))
        XCTAssertFalse(SignText.matches("B12",line:"GATE B120"))
        XCTAssertFalse(SignText.matches("A3",line:"BA3"))
        XCTAssertTrue(SignText.matches("Way out",line:"WAY OUT ➜"))
        XCTAssertFalse(SignText.matches(".*",line:"Way out"))
        XCTAssertFalse(SignText.matches("Exit 7",line:""))
    }

    func testTwoFramesNotTwoLinesAndNeverAfterTimeout() {
        var watch = SignWatch(target:"Exit 7",source:.glasses,started:12)
        XCTAssertFalse(watch.see(["Exit 7"],frame:11,now:12))
        XCTAssertFalse(watch.see(["Exit 7","7号出口"],frame:13,now:13))
        XCTAssertFalse(watch.see(["Exit 7"],frame:13,now:14))
        XCTAssertFalse(watch.see(["Exit 17"],frame:14,now:14))
        XCTAssertFalse(watch.see(["Exit 7"],frame:15,now:15))
        XCTAssertFalse(watch.see(["Exit 7"],frame:22,now:22))
        XCTAssertFalse(watch.see(["Exit 7"],frame:23,now:26))
        XCTAssertTrue(watch.see(["Exit 7"],frame:23.6,now:26))
        XCTAssertFalse(watch.see(["Exit 7"],frame:24,now:26))
        var late = SignWatch(target:"B12",source:.phone,started:0)
        XCTAssertFalse(late.see(["B12"],frame:119,now:119))
        XCTAssertFalse(late.see(["B12"],frame:119.8,now:120))
    }

    func testRecallRoutingDoesNotChangeCurrentComparisons() {
        XCTAssertEqual(LookBack.parse("刚才那家店叫什么？"),.previousScene)
        XCTAssertEqual(LookBack.parse("What was that sign we just passed?"),.previousScene)
        XCTAssertEqual(LookBack.parse("十二秒前那是什么？"),.seconds(12))
        XCTAssertEqual(LookBack.parse("What was there five seconds ago?"),.seconds(5))
        XCTAssertEqual(LookBack.parse("看 31 秒前的店"),.seconds(31))
        for q in ["和刚才比，哪个更大？","不用回看，刚才那家店不用管","你刚才说什么","Do you know this shop?",
                  "Can you repeat what you said?","The sign says 12 seconds."] {
            XCTAssertNil(LookBack.parse(q),q)
        }
    }

    func testRecallPrefersDifferentPastSceneWithinFrameAndMemoryLimits() {
        var history = RecentView()
        for n in 0...40 {
            history.insert(Snapshot(jpeg:Data([UInt8(n)]),time:Double(n),source:.glasses),
                           signature:ViewSignature(luma:[n>35 ? 12 : 168]))
        }
        XCTAssertLessThanOrEqual(history.count,31)
        let prior = history.select(.previousScene,source:.glasses,onset:39,now:40)
        XCTAssertEqual(prior.last?.time,35)
        XCTAssertLessThanOrEqual(prior.count,2)
        XCTAssertEqual(history.select(.seconds(12),source:.glasses,onset:39,now:40).first?.time,27)
        XCTAssertTrue(history.select(.seconds(31),source:.glasses,onset:39,now:40).isEmpty)
        XCTAssertTrue(history.select(.seconds(30),source:.glasses,onset:25,now:40).isEmpty)
        XCTAssertTrue(history.select(.previousScene,source:.phone,onset:39,now:40).isEmpty)
        XCTAssertTrue(history.select(.previousScene,source:.glasses,onset:79,now:80).isEmpty)
        for i in 0...14 {
            history.insert(Snapshot(jpeg:Data(repeating:1,count:1_390_000),time:Double(i),source:.phone),signature:.init(luma:[]))
        }
        XCTAssertLessThanOrEqual(history.bytes,12*1024*1024)
        history.clear()
        XCTAssertEqual(history.bytes,0)
        XCTAssertEqual(history.count,0)
    }

    func testHistoricalRequestExcludesEarlierContextImagesAndLiveLocation() throws {
        let shot = Snapshot(jpeg:Data([1,2,3]),time:4,source:.phone)
        let ref = Snapshot(jpeg:Data([9,8,7]),time:17,source:.phone)
        let turn = Exchange(question:"Is it open?",answer:"I can’t tell.",snapshot:ref,source:.phone)
        var q = Question(text:"What did we pass?",source:.phone,pictures:[shot],history:[turn],now:21,concise:true,
                         scene:SceneContext(hint:"CURRENT_GPS_TEST",usedLocation:true),english:true,historical:true)
        let payload = String(decoding:try q.request(model:"fixture"),as:UTF8.self)
        XCTAssertFalse(payload.contains("CURRENT_GPS_TEST"))
        XCTAssertFalse(payload.contains(ref.jpeg.base64EncodedString()))
        XCTAssertTrue(payload.contains("17 seconds ago"))
        XCTAssertTrue(payload.contains(shot.jpeg.base64EncodedString()))
        XCTAssertNil(q.reference)
        q.pictures = [Snapshot(jpeg:Data([2]),time:-10,source:.phone)]
        XCTAssertThrowsError(try q.request(model:"fixture"))
        q.pictures = [Snapshot(jpeg:Data([3]),time:13,source:.glasses)]
        XCTAssertThrowsError(try q.request(model:"fixture"))
    }

    func testAdaptiveWaitOnlyAfterRealActivityAndCompleteQuestion() {
        var detector = TurnTiming()
        XCTAssertEqual(detector.wait(text:"多少钱？",since:0,now:0.5,delay:0.95),0.45,accuracy:0.001)
        for i in 0...10 { detector.observe(i<2 ? 0.6 : 0.02,at:Double(i)*0.075) }
        XCTAssertEqual(detector.wait(text:"多少钱？",since:0.18,now:0.68,delay:0.95),0)
        XCTAssertGreaterThan(detector.wait(text:"我想问一下，",since:0.18,now:0.68,delay:0.95),0.9)
        XCTAssertGreaterThan(detector.wait(text:"How much is it?",since:0.18,now:0.68,delay:1.5),0.9)
        detector.observe(0.6,at:0.9)
        detector.observe(0.7,at:1.0)
        XCTAssertGreaterThan(detector.wait(text:"多少钱？",since:0,now:1.06,delay:0.95),0)
        detector.reset()
        XCTAssertNil(detector.lastSpeech)
        XCTAssertFalse(TurnTiming.shortQuestion("Ask my Dot to check this?"))
    }

    func testLatencyStatisticsAreBoundedAndExcludeInvalidValues() {
        var stats = SpeechStats()
        for n in 1...25 { stats.record(Double(n)) }
        stats.record(-1);stats.record(.nan);stats.record(.infinity)
        XCTAssertEqual(stats.starts.count,20)
        XCTAssertEqual(stats.percentile(0.50),15)
        XCTAssertEqual(stats.percentile(0.90),23)
        XCTAssertNil(stats.percentile(5))
    }
}
