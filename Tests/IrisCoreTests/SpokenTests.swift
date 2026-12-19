import XCTest
@testable import IrisCore

final class SpokenTests:XCTestCase {
    private func render(_ text:String) -> [String] {
        var chunks=SpokenChunks(), lines=[String]()
        for c in text { lines += chunks.add(String(c)) }
        return lines + chunks.add("",finish:true)
    }
    func testOrdinaryCommaDoesNotRestartIntonation() {
        var chunks=SpokenChunks()
        XCTAssertEqual(chunks.add("这只蜜蜂下面有一根细细的杆子，"),[])
        XCTAssertEqual(chunks.add("看起来是个摆件。"),["这只蜜蜂下面有一根细细的杆子，看起来是个摆件。"])
        XCTAssertEqual(chunks.add("你再走近一点，我能看得更清楚吗？"),["你再走近一点，我能看得更清楚吗？"])
        XCTAssertEqual(chunks.add("",finish:true),[])
    }
    func testAmountsAndQuotedTextStayTogether() {
        XCTAssertEqual(render("她说：“别担心。”再看一眼？"),["她说：“别担心。”","再看一眼？"])
        XCTAssertEqual(render("Take 1.5 km. Walk to St Paul's."),["Take 1.5 km.","Walk to St Paul's."])
        XCTAssertEqual(render("The time is 12:30, and it costs £2.40."),["The time is 12:30, and it costs £2.40."])
        XCTAssertEqual(render("先听清楚时间：上午八点半、九点和十点。"),["先听清楚时间：上午八点半、九点和十点。"])
    }
    func testLongStreamBoundedAndLossless() {
        let text = String(repeating:"沿着这条路慢慢走，街对面有一家咖啡馆，",count:26)+"到了。"
        let lines=render(text)
        XCTAssertTrue(lines.allSatisfy { $0.count<100 && ($0.last=="，" || $0.last=="。") })
        XCTAssertEqual(lines.joined(),text)
        XCTAssertEqual(render(String(repeating:"树",count:240)).joined().count,240)
    }
    func testSpeakAmountsWithoutChangingIdentifiers() {
        XCTAssertEqual(SpokenText.mandarin("这瓶350毫升，比那瓶少了150毫升。"),"这瓶三百五十毫升，比那瓶少了一百五十毫升。")
        XCTAssertEqual(SpokenText.mandarin("约1.05公里，重3.2公斤"),"约一点零五公里，重三点二公斤")
        XCTAssertEqual(SpokenText.mandarin("B350、编号007、12:30、1.2.3、单号0350毫升、A4米"),"B350、编号007、12:30、1.2.3、单号0350毫升、A4米")
    }
    func testHoldAnUnfinishedTurnRatherThanSendHalf() {
        for t in ["我想问一下","其实我说的是，","帮我看看，","因为"] { XCTAssertTrue(SpokenText.hasContinuation(t)) }
        for t in ["这是哪？","停","你觉得呢？","先往前走。"] { XCTAssertFalse(SpokenText.hasContinuation(t)) }
        XCTAssertEqual(SpokenText.join("我想问一下，","这是什么？"),"我想问一下这是什么？")
        XCTAssertEqual(SpokenText.join("我想问一下","我想问一下这是什么？"),"我想问一下这是什么？")
    }
    func testLimitNearSilenceAcrossBlocksWithoutTrimmingWords() {
        var limiter=SpeechSilence()
        let vowel=[Float](repeating:0.25,count:240)
        let quiet=[Float](repeating:0,count:2400)
        XCTAssertEqual(limiter.process(vowel),vowel)
        XCTAssertEqual(limiter.process(quiet),quiet)
        let rest=(0..<10).map { _ in limiter.process(quiet).count }.reduce(0,+)
        XCTAssertEqual(rest+quiet.count,8160)
        var tail=[Float](repeating:0,count:240)
        tail[201]=0.005
        XCTAssertEqual(limiter.process(tail),tail)
        XCTAssertEqual(limiter.process(vowel),vowel)
    }
    func testDotOnlyMatchesTheWholeCommand() {
        XCTAssertTrue(DotLink.isCall("Iris，呼叫小光。",name:"小光"))
        XCTAssertFalse(DotLink.isCall("别呼叫小光",name:"小光"))
        XCTAssertFalse(DotLink.isCall("呼叫小光是什么意思",name:"小光"))
        XCTAssertFalse(DotLink.isCall("我想吃小光。",name:"小光"))
        XCTAssertFalse(DotLink.isCall("给小光发照片",name:"小光"))
        XCTAssertEqual(DotLink.run("mydot")?.absoluteString,"shortcuts://run-shortcut?name=mydot")
    }
}
