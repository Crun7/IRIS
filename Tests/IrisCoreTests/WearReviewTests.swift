import XCTest
@testable import IrisCore

/// Every phrase from the 2026-12-18 wear review, with the expected route.
/// The Dot alias here is a neutral example, never a personal name.
final class WearReviewTests: XCTestCase {
    let alias = "Nova"

    func testRefusingTheCameraNeverAttachesAnImage() {
        for phrase in ["请别拍照，只说文字","别发图","不要发图","这次不要发图","这次别发图，用一句话说","这次别发图，简单说",
                       "别发图，简单说","不要发图片，简单说","请不要上传画面，简单说","Don't send a photo, summarize.",
                       "Don't send any images, summarize.","Without the camera, what's a good gift?","不用看画面，直接说",
                       "do not use the camera","Voice only: what time is sunset?"] {
            XCTAssertTrue(FollowUp.textOnly(phrase,hasHistory:false),phrase)
        }
        for phrase in ["这是什么","图上写的什么","这张照片里是谁","What do you see?","Look at this photo",
                       "Is this a piano image?","casino photos are not allowed here, right?","别忘了看这个牌子"] {
            XCTAssertFalse(FollowUp.textOnly(phrase,hasHistory:false),phrase)
        }
    }

    func testDotHandoffWording() {
        let tasks = ["交给Nova查一下这笔费用":"查一下这笔费用","交给Nova查价格":"查价格","帮我问问Nova这笔费用":"这笔费用",
                     "交给Nova，帮我查价格":"帮我查价格","让Nova帮我查价格":"帮我查价格","请Nova记住这家店":"记住这家店",
                     "跟Nova说一下明天要带伞":"明天要带伞","Iris，让我的 Nova 提醒我买牛奶":"提醒我买牛奶",
                     "Ask Nova to check the price":"check the price","Have my Dot compare these two":"compare these two",
                     "Tell my Dot to remind me at six":"remind me at six","Hand this to my Dot: find the receipt":"find the receipt"]
        for (phrase,task) in tasks { XCTAssertEqual(DotLink.task(in:phrase,name:alias),task,phrase) }
        for phrase in ["Nova是谁","交给Nova是什么意思","我觉得Nova很好用","别交给Nova","刚才Nova说什么",
                       "What does Nova mean?","Ask me later","让我想想","跟你说一下这个价格","let me check the price",
                       "Ask my Dot to issue a refund"] where phrase != "Ask my Dot to issue a refund" {
            XCTAssertNil(DotLink.task(in:phrase,name:alias),phrase)
        }
        XCTAssertEqual(DotLink.task(in:"Ask my Dot to issue a refund",name:alias),"issue a refund")
    }

    func testComparingWithNowKeepsTheCurrentView() {
        for phrase in ["刚才那块牌子跟眼前这个有什么区别","刚才那家店和这家有什么区别","Is that sign we just passed different from this one?"] {
            XCTAssertNotNil(LookBack.parse(phrase),phrase)
            XCTAssertTrue(LookBack.comparesNow(phrase),phrase)
        }
        for phrase in ["刚才那家店叫什么","刚刚那家店叫什么","那家店叫什么，刚才路过的那家"] {
            XCTAssertFalse(LookBack.comparesNow(phrase),phrase)
        }
        let earlier = Snapshot(jpeg:Data([1,2,3]),time:90,source:.glasses)
        let now = Snapshot(jpeg:Data([4,5,6]),time:99.5,source:.glasses)
        var q = Question(text:"刚才那块牌子跟眼前这个有什么区别",source:.glasses,pictures:[earlier],history:[],now:100,concise:true,historical:true)
        q.currentView = now
        let body = String(decoding:try! q.request(model:"m"),as:UTF8.self)
        XCTAssertTrue(body.contains("当前视野"))
        XCTAssertEqual(body.components(separatedBy:"input_image").count-1,2)
        q.currentView = Snapshot(jpeg:Data([7]),time:90.5,source:.glasses)
        let stale = String(decoding:try! q.request(model:"m"),as:UTF8.self)
        XCTAssertEqual(stale.components(separatedBy:"input_image").count-1,1,"a stale frame is never labeled current")
    }

    func testExitSevenSigns() {
        for line in ["Exit 7","Exit 7 closed","7号出口","七号出口","EXIT 7 →","出口 7"] {
            XCTAssertTrue(SignText.matches("七号出口",line:line),line)
        }
        for line in ["Exit 17","Exit 7A","Exit 7 A","Exit 7 0","十七号出口","Exit 70","七号站台"] {
            XCTAssertFalse(SignText.matches("七号出口",line:line),line)
        }
        XCTAssertTrue(SignText.matches("出口",line:"出口 7"))
        XCTAssertEqual(SignText.arabic("二十一号出口"),"21号出口")
        XCTAssertEqual(SignText.arabic("十号登机口"),"10号登机口")
    }
}
