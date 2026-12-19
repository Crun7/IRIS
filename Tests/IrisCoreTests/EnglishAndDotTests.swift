import XCTest
@testable import IrisCore

final class EnglishAndDotTests:XCTestCase {
    func testDraftAndCallAreSeparateCommands() {
        for phrase in ["交给小光。","Iris，交给 Dot","Iris, hand this to my Dot.","Ask my Dot"] {
            XCTAssertEqual(DotLink.task(in:phrase,name:"小光"),"",phrase)
            XCTAssertFalse(DotLink.isCall(phrase))
        }
        XCTAssertEqual(DotLink.task(in:"Iris，交给小光，帮我核对房租。",name:"小光"),"帮我核对房租。")
        XCTAssertEqual(DotLink.task(in:"交给Dot帮我找门票"),"帮我找门票")
        XCTAssertEqual(DotLink.task(in:"Iris, ask my Dot to compare B2 and B12."),"compare B2 and B12.")
        for phrase in ["别交给小光","交给小光是什么意思","What does ask my Dot mean?", "Do not call my Dot",
                       "She said call my Dot","Call my Dot tomorrow","What if I ask my Dot to help?"] {
            XCTAssertNil(DotLink.task(in:phrase,name:"小光"),phrase)
            XCTAssertFalse(DotLink.isCall(phrase),phrase)
        }
        XCTAssertTrue(DotLink.isCall("Iris, call my Dot."))
        XCTAssertTrue(DotLink.isCall("呼叫 Dot"))
        XCTAssertFalse(DotLink.isCall("呼叫小光"))
        XCTAssertTrue(DotLink.isCall("呼叫小光",name:"小光"))
        XCTAssertNil(DotLink.task(in:"交给小光，核对",name:"小田"))
        XCTAssertNil(DotLink.task(in:"交给任意人，核对",name:".*"))
        XCTAssertEqual(DotLink.run("Call Dot")?.absoluteString, "shortcuts://run-shortcut?name=Call%20Dot")
    }

    func testDraftHasAnExplicitTaskAndOnlyChosenText() {
        let frame = Snapshot(jpeg:Data("private-pixels".utf8),time:0,source:.phone)
        let turn = Exchange(question:"Which stop?",answer:"Bank.",snapshot:frame,source:.phone)
        let quote = DotLink.draft(for:turn,english:true)
        let text = DotLink.message(task:"  Check lifts. ",context:quote,english:true)
        XCTAssertTrue(text.hasPrefix("Check lifts.\n"))
        XCTAssertTrue(text.contains("Which stop?"))
        XCTAssertTrue(text.contains("Bank."))
        XCTAssertFalse(text.contains("private-pixels"))
        XCTAssertEqual(DotLink.message(task:"Check lifts.",context:"  ",english:true),"Check lifts.")
        XCTAssertEqual(DotLink.message(task:" ",context:"\n",english:false),"")
        XCTAssertTrue(DotLink.interrupted("How?",reply:"Try",english:true).contains("interrupted"))
    }

    func testEnglishVisualContext() throws {
        let early = Snapshot(jpeg:Data([1]),time:1,source:.glasses)
        let last = Snapshot(jpeg:Data([2]),time:2,source:.glasses)
        var q = Question(text:"Do you know this building?",source:.glasses,pictures:[early,last],
                         history:[],now:2.2,concise:true,english:true)
        XCTAssertEqual(q.reference,early)
        let data = try q.request(model:"fixture")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let instructions = try XCTUnwrap(body["instructions"] as? String)
        XCTAssertTrue(instructions.contains("natural English"))
        XCTAssertFalse(instructions.contains("简体中文"))
        XCTAssertTrue(String(decoding:data,as:UTF8.self).contains("Do you know this building?"))
        q = Question(text:"What about this one now?",source:.glasses,pictures:[early,last],
                     history:[],now:2.2,concise:false,english:true)
        XCTAssertEqual(q.reference,last)
    }

    func testEnglishPrivacyAndLocationExamples() throws {
        XCTAssertEqual(SceneIntent.classify("What kind of tree is this?"),.nature)
        XCTAssertEqual(SceneIntent.classify("Which platform do I need?"),.transit)
        XCTAssertEqual(SceneIntent.classify("What about that one?",previous:.place),.place)
        XCTAssertEqual(SceneIntent.classify("Walking directions to Tower Bridge"),.route("tower bridge"))
        for q in ["What is this building? Don’t use my location.", "Read the building name in this photo",
                  "What street is this without sharing my location?", "What bird is on my screen?", "My passport, where am I?"] {
            XCTAssertEqual(SceneIntent.classify(q,mode:.always),.ordinary,q)
        }
        let now = Date()
        let fix = SceneFix(latitude:51.50123,longitude:-0.12255,accuracy:25,timestamp:now)
        let hint = try XCTUnwrap(SceneContext.make(intent:.nature,at:now,fix:fix,english:true))
        XCTAssertTrue(hint.hint.contains("51.50"))
        XCTAssertFalse(hint.hint.contains("51.50123"))
        XCTAssertTrue(hint.hint.contains("season"))
    }

    func testEnglishInterruptionsAndNaturalPauses() {
        XCTAssertEqual(SpeechGate.action("Iris, pause."),.pause)
        XCTAssertEqual(SpeechGate.action("Interrupt!"),.interrupt)
        XCTAssertEqual(SpeechGate.action("Goodbye, Iris."),.end)
        XCTAssertEqual(SpeechGate.action("Should we end the conversation?"),.question)
        XCTAssertTrue(SpokenText.hasContinuation("I was wondering"))
        XCTAssertFalse(SpokenText.hasContinuation("What time is it?"))
        XCTAssertEqual(SpokenText.join("Could you check,","the train?"),"Could you check the train?")
    }
}
