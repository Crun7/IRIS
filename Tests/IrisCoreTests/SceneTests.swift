import XCTest
@testable import IrisCore

final class SceneTests:XCTestCase {
    let now = Date(timeIntervalSince1970:1_770_000_000)
    var fix:SceneFix { SceneFix(latitude:51.5012345,longitude:-0.127654,accuracy:21,timestamp:now) }

    func testAppropriateContextOnly() {
        for s in ["读出这段话","翻译这张菜单","这是多少钱","今天的密码是什么","不要定位，前面是什么建筑","截图里这个教堂在哪","这是什么东西","只用一句话","画里的这棵树"] {
            XCTAssertFalse(SceneIntent.classify(s).needsFix,s)
        }
        for s in ["这棵是什么树","这个动物是什么","这个季节有这种花吗","这只鸟叫什么","what plant is it?"] {
            XCTAssertEqual(SceneIntent.classify(s),.nature,s)
        }
        for s in ["这栋是什么建筑","那座教堂叫什么","我在哪","这是哪条街","附近的地标呢","what building is this?"] {
            XCTAssertEqual(SceneIntent.classify(s),.place,s)
        }
        XCTAssertEqual(SceneIntent.classify("今天还能停车吗"),.clock)
        XCTAssertEqual(SceneIntent.classify("哪个站台换乘"),.transit)
        XCTAssertEqual(SceneIntent.classify("按指示牌怎么去博物馆"),.ordinary)
    }
    func testWalkDestinationAndAmbiguity() {
        for s in ["我要去大英博物馆怎么走？","我想去大英博物馆，应该怎么走","带我去大英博物馆","怎么步行去大英博物馆","大英博物馆怎么走"] {
            XCTAssertEqual(SceneIntent.classify(s),.route("大英博物馆"),s)
        }
        XCTAssertEqual(SceneIntent.classify("步行去地铁站"),.route("地铁站"))
        XCTAssertEqual(SceneIntent.classify("How do I get to Hyde Park?"),.route("hyde park"))
        XCTAssertEqual(SceneIntent.classify("去那里怎么走"),.route(""))
        XCTAssertEqual(SceneIntent.classify("还有多远？"),.routeAgain)
        XCTAssertEqual(SceneIntent.classify("开车怎么去车站"),.transit)
    }
    func testInvalidAndStaleFixes() {
        var f = fix
        XCTAssertTrue(f.walkable(at:now))
        XCTAssertFalse(f.usable(at:now.addingTimeInterval(36)))
        XCTAssertFalse(f.usable(at:now.addingTimeInterval(-5)))
        XCTAssertFalse(f.walkable(at:now.addingTimeInterval(21)))
        f.accuracy = 120
        XCTAssertFalse(f.walkable(at:now))
        f.accuracy = -1
        XCTAssertFalse(f.usable(at:now))
        f.accuracy = 10
        f.speed = 10
        XCTAssertFalse(f.walkable(at:now))
        f.latitude = .nan
        XCTAssertFalse(f.usable(at:now))
    }
    func testLocationIsCoarseAndOnlyInCurrentTurn() throws {
        let hint = try XCTUnwrap(SceneContext.make(intent:.place,at:now,timeZone:TimeZone(secondsFromGMT:0)!,fix:fix,landmarks:["测试地点甲"]))
        XCTAssertTrue(hint.usedLocation)
        XCTAssertTrue(hint.hint.contains("51.501"))
        XCTAssertFalse(hint.hint.contains("51.5012345"))
        let ordinary = SceneContext.make(intent:.ordinary,at:now,fix:fix)
        XCTAssertNil(ordinary)
        let clock = SceneContext.make(intent:.clock,at:now,fix:fix)
        XCTAssertEqual(clock?.usedLocation,false)
        let nature = try XCTUnwrap(SceneContext.make(intent:.nature,at:now,fix:fix))
        XCTAssertFalse(nature.hint.contains("51.501"))
        var q = Question(text:"这是什么建筑",source:.voice,pictures:[],history:[],now:2,concise:true,scene:hint)
        let raw = try q.request(model:"gpt-6.1-terra",effort:"low")
        XCTAssertTrue(String(decoding:raw,as:UTF8.self).contains("测试地点甲"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with:raw) as? [String:Any])
        XCTAssertEqual((json["reasoning"] as? [String:String])?["effort"],"low")
        let answer=Exchange(question:q.text,answer:"一座建筑")
        var d=Dialogue(); d.append(answer)
        q.history = [answer]
        q.scene = nil
        for data in [try q.request(model:"s"),try JSONEncoder().encode(Checkpoint(title:"记录",dialogue:d))] {
            XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("测试地点甲"))
        }
    }
    func testMotionIsNotGaze() throws {
        var f=fix
        f.speed=1.5;f.course=91;f.courseAccuracy=8
        XCTAssertTrue(f.approximate(for:.place,at:now)?.contains("不代表眼镜") == true)
        f.courseAccuracy=60
        XCTAssertFalse(try XCTUnwrap(f.approximate(for:.place,at:now)).contains("移动方向"))
        let stale=try XCTUnwrap(SceneContext.make(intent:.place,at:now.addingTimeInterval(90),fix:fix,landmarks:["地点甲"]))
        XCTAssertFalse(stale.hint.contains("地点甲"))
    }
}
