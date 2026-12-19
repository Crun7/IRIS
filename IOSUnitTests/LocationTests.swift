#if targetEnvironment(simulator)
@testable import Iris
import CoreLocation
import XCTest

@MainActor private final class SyntheticGPS:SceneLocator {
    var authorizationStatus:CLAuthorizationStatus = .authorizedWhenInUse
    var location:CLLocation?
    var desiredAccuracy:CLLocationAccuracy = 0
    var distanceFilter:CLLocationDistance = 0
    var grants=0, reads=0, starts=0, stops=0
    func requestWhenInUseAuthorization(){ grants += 1 }
    func requestLocation(){ reads += 1 }
    func startUpdatingLocation(){ starts += 1 }
    func stopUpdatingLocation(){ stops += 1 }
    func fix(_ latitude:Double,secondsAgo:Double = 0) {
        location=CLLocation(coordinate:.init(latitude:latitude,longitude:7.176098),
                            altitude:12,horizontalAccuracy:36,verticalAccuracy:8,
                            timestamp:Date().addingTimeInterval(-secondsAgo))
    }
}

@MainActor final class LocationTests:XCTestCase {
    func testSelectedModePersistsAcrossLaunch() throws {
        let id = "test.location."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:id))
        defer { defaults.removePersistentDomain(forName:id) }
        defaults.set(false,forKey:"locationHelp")
        let prefs=Preferences(defaults:defaults)
        XCTAssertEqual(prefs.locationMode,.off)
        for mode in [LocationMode.always,.automatic,.off] {
            prefs.locationMode = mode
            XCTAssertEqual(Preferences(defaults:defaults).locationMode,mode)
        }
    }
    func testLiveUpdatesStopAndResumeWithoutSendingVetoedLocation() async throws {
        let gps=SyntheticGPS()
        gps.fix(43.713249)
        let helper=SceneAssistant(locator:gps,active:{true})
        helper.followWhileTalking(true)
        helper.followWhileTalking(true)
        XCTAssertEqual(gps.starts,1)
        XCTAssertEqual(gps.desiredAccuracy,kCLLocationAccuracyHundredMeters)
        let first=try await helper.resolve("刚才那个呢",mode:.always,at:Date())
        XCTAssertEqual(first.context?.usedLocation,true)
        XCTAssertTrue(helper.mayAttach)
        XCTAssertEqual(gps.reads,0)
        let veto=try await helper.resolve("这次别定位，给我翻译一下",mode:.always,at:Date())
        XCTAssertNil(veto.context)
        XCTAssertFalse(helper.mayAttach)
        XCTAssertFalse(helper.following)
        XCTAssertEqual(gps.stops,1)
        gps.fix(44.893209)
        let next=try await helper.resolve("这个呢",mode:.always,at:Date())
        XCTAssertTrue(try XCTUnwrap(next.context).hint.contains("44.89"))
        XCTAssertFalse(try XCTUnwrap(next.context).hint.contains("43.71"))
        XCTAssertEqual(gps.starts,2)
        helper.clear()
        XCTAssertFalse(helper.following || helper.mayAttach)
        XCTAssertEqual(gps.stops,2)
    }
    func testAlwaysForTypedQuestionIsOneShotWithNoOpenSession() async throws {
        let gps=SyntheticGPS()
        let helper=SceneAssistant(locator:gps,active:{true})
        let run=Task { try await helper.resolve("今天有几小时",mode:.always,at:Date()) }
        for _ in 0..<12 where gps.reads == 0 { try await Task.sleep(for:.milliseconds(5)) }
        gps.fix(43.713249)
        let result=try await run.value
        XCTAssertEqual(result.context?.usedLocation,true)
        XCTAssertTrue(helper.mayAttach)
        XCTAssertEqual(gps.reads,1)
        XCTAssertEqual(gps.starts,0)
        XCTAssertEqual(gps.stops,1)
        XCTAssertFalse(helper.following)
    }
    func testOffAndForegroundOnlyGates() async throws {
        let gps=SyntheticGPS()
        gps.fix(43.713249)
        let helper=SceneAssistant(locator:gps,active:{false})
        helper.followWhileTalking(true)
        let hidden=try await helper.resolve("这是什么花",mode:.always,at:Date())
        XCTAssertNotEqual(hidden.context?.usedLocation,true)
        let open=SceneAssistant(locator:gps,active:{true})
        for q in ["这是什么鸟","今天几点","这棵树叫什么","带我去公园"] {
            let result=try await open.resolve(q,mode:.off,at:Date())
            XCTAssertNotEqual(result.context?.usedLocation,true)
            XCTAssertFalse(open.mayAttach)
        }
        XCTAssertEqual(gps.reads+gps.grants+gps.starts,0)
    }
    func testAutoInheritsOnlyOneRecentCategoryWhenUseful() async throws {
        let gps=SyntheticGPS()
        gps.fix(43.713249)
        let helper=SceneAssistant(locator:gps,active:{true})
        let first=try await helper.resolve("这是什么鸟",mode:.automatic,at:Date())
        XCTAssertEqual(first.context?.usedLocation,true)
        gps.fix(45.81647)
        let second=try await helper.resolve("旁边这个呢",mode:.automatic,at:Date())
        XCTAssertTrue(try XCTUnwrap(second.context).hint.contains("45.82"))
        let after=try await helper.resolve("这个呢",mode:.automatic,at:Date().addingTimeInterval(80))
        XCTAssertNil(after.context)
        let plain=try await helper.resolve("读一下菜单",mode:.automatic,at:Date())
        XCTAssertNil(plain.context)
        XCTAssertEqual(gps.starts+gps.reads,0)
    }
    func testPermissionLossAndExpiredFixFailClosed() async throws {
        let gps=SyntheticGPS()
        gps.fix(43.713249)
        let helper=SceneAssistant(locator:gps,active:{true})
        helper.followWhileTalking(true)
        _=try await helper.resolve("吃什么",mode:.always,at:Date())
        XCTAssertTrue(helper.mayAttach)
        gps.authorizationStatus = .denied
        helper.authorizationChanged()
        XCTAssertFalse(helper.following || helper.mayAttach)
        let denied=try await helper.resolve("吃什么",mode:.always,at:Date())
        XCTAssertNotEqual(denied.context?.usedLocation,true)
        XCTAssertEqual(denied.badge,"未取得位置")
        gps.fix(43.713249,secondsAgo:50)
        gps.authorizationStatus = .authorizedWhenInUse
        let stale=try await helper.resolve("读菜单",mode:.automatic,at:Date())
        XCTAssertNil(stale.context)
        let expired=try await helper.resolve("这个呢",mode:.always,at:Date())
        XCTAssertFalse(try XCTUnwrap(expired.context).usedLocation)
        XCTAssertFalse(helper.mayAttach)
        helper.clear()
    }
    func testClearingPendingLookupDoesNotResurrectLocation() async throws {
        let gps=SyntheticGPS()
        let helper=SceneAssistant(locator:gps,active:{true})
        let job=Task { try await helper.resolve("这个呢",mode:.always,at:Date()) }
        for _ in 0..<12 where gps.reads==0 { try await Task.sleep(for:.milliseconds(5)) }
        helper.clear()
        gps.fix(43.713249)
        let result=try await job.value
        XCTAssertNotEqual(result.context?.usedLocation,true)
        XCTAssertFalse(helper.mayAttach || helper.following)
        XCTAssertEqual(gps.stops,1)
    }
    func testFirstAuthorizationCallbackDoesNotCancelTheQuestion() async throws {
        let gps=SyntheticGPS()
        gps.authorizationStatus = .notDetermined
        let helper=SceneAssistant(locator:gps,active:{true})
        let job=Task { try await helper.resolve("刚才那个呢",mode:.always,at:Date()) }
        for _ in 0..<12 where gps.grants == 0 { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertEqual(gps.grants,1)
        helper.authorizationChanged()
        gps.authorizationStatus = .authorizedWhenInUse
        gps.fix(43.713249)
        helper.authorizationChanged()
        let result=try await job.value
        XCTAssertEqual(result.context?.usedLocation,true)
        XCTAssertTrue(helper.mayAttach)
    }
}
#endif
