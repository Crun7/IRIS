import XCTest
@testable import IrisCore

final class LocationModeTests:XCTestCase {
    func testUpgradeKeepsOldConsentAndNeverEnablesAlways() throws {
        let id = "location.fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:id))
        defer { defaults.removePersistentDomain(forName:id) }
        XCTAssertEqual(LocationMode.read(defaults),.automatic)
        defaults.set(false,forKey:"locationHelp")
        XCTAssertEqual(LocationMode.read(defaults),.off)
        defaults.set(true,forKey:"locationHelp")
        XCTAssertEqual(LocationMode.read(defaults),.automatic)
        defaults.set("always",forKey:"locationMode")
        XCTAssertEqual(LocationMode.read(defaults),.always)
        defaults.set("bad",forKey:"locationMode")
        XCTAssertEqual(LocationMode.read(defaults),.off)
    }
    func testAlwaysIncludesShortOrdinaryClockAndTranslation() {
        for text in ["这个呢？","今晚吃什么","今天周几","这只手表怎么样","翻译这段话","What about this one?"] {
            XCTAssertFalse(SceneIntent.classify(text).needsFix,text)
            XCTAssertEqual(SceneIntent.classify(text,mode:.always),.surroundings,text)
        }
        XCTAssertEqual(SceneIntent.classify("按我的位置推荐"),.surroundings)
        XCTAssertEqual(SceneIntent.classify("带我去大英博物馆",mode:.always),.route("大英博物馆"))
        XCTAssertEqual(SceneIntent.classify("这个教堂叫什么",mode:.always),.place)
        XCTAssertEqual(SceneIntent.classify("这是什么鸟",mode:.always),.nature)
    }
    func testVetoAndPrivateTopicsOverrideBothModesAndFollowups() {
        for text in ["不用定位，这栋楼叫什么","这次别用我的位置，附近是哪里","不要共享当前坐标","不要定位，去博物馆怎么走",
                     "请别带 GPS，今天周几","这个截图里的机场在哪","翻译护照","读验证码","这是我的银行卡",
                     "don't use my location","do not share my current location","without GPS","这张老照片里的鸟"] {
            for mode in [LocationMode.automatic,.always] {
                XCTAssertEqual(SceneIntent.classify(text,mode:mode,previous:.place),.ordinary,text)
            }
        }
    }
    func testFollowupReusesOnlyRecentCategory() {
        for intent in [SceneIntent.nature,.place,.transit] {
            XCTAssertEqual(SceneIntent.classify("旁边这个呢？",previous:intent),intent)
        }
        XCTAssertEqual(SceneIntent.classify("这个呢",previous:.route("某站")),.ordinary)
        XCTAssertEqual(SceneIntent.classify("只说一句",previous:.place),.ordinary)
        XCTAssertEqual(SceneIntent.classify("这只表什么牌子",previous:.nature),.ordinary)
    }
    func testEverydayLocationUsesCoarserGridWithoutMovement() throws {
        let now = Date()
        let fix = SceneFix(latitude:51.501234,longitude:-0.127654,accuracy:11,timestamp:now,
                           speed:1.2,course:90,courseAccuracy:12,altitude:34,verticalAccuracy:8)
        let context = try XCTUnwrap(SceneContext.make(intent:.surroundings,at:now,fix:fix))
        XCTAssertTrue(context.usedLocation)
        XCTAssertTrue(context.hint.contains("51.50, -0.13"))
        XCTAssertFalse(context.hint.contains("51.501"))
        XCTAssertFalse(context.hint.contains("移动"))
        XCTAssertFalse(context.hint.contains("海拔"))
        XCTAssertFalse(context.hint.contains("附近公开地点"))
        XCTAssertFalse(try XCTUnwrap(SceneContext.make(intent:.surroundings,at:now.addingTimeInterval(39),fix:fix)).usedLocation)
    }
}
