#if targetEnvironment(simulator)
@testable import Iris
import Foundation
import XCTest

/// No network call can escape this fixture. All addresses and credentials are
/// synthetic. The contract is dots-bridge 0.6 public_message / public_received.
private final class BridgeFixture:URLProtocol {
    enum Mode { case normal,offlineOnce,duplicateSubscriptions,wrongTask,wrongUpdate,wrongOwner,failed,cancelled,expired,waiting }
    private static let lock = NSLock()
    static var mode = Mode.normal
    static var sent = [[String:Any]]()
    static var fetches = 0
    static var paths = [String]()
    static var authorized = true
    static func reset(_ scenario:Mode) {
        lock.withLock {
            mode = scenario
            sent = []
            fetches = 0
            paths = []
            authorized = true
        }
    }
    static func report() -> (Int,Int,Bool) {
        lock.withLock { (sent.count,fetches,authorized) }
    }
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private func payload() -> [String:Any] {
        var data = request.httpBody ?? Data()
        if let input = request.httpBodyStream, data.isEmpty {
            input.open();defer { input.close() }
            var buffer=[UInt8](repeating:0,count:2048)
            while data.count<80000 {
                let n = input.read(&buffer,maxLength:buffer.count)
                if n<=0 { break }
                data.append(contentsOf:buffer.prefix(n))
            }
        }
        return (try? JSONSerialization.jsonObject(with:data)) as? [String:Any] ?? [:]
    }
    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path
        var code = 200
        var body = [String:Any]()
        let scenario = Self.mode
        Self.lock.withLock {
            Self.paths.append(path)
            Self.authorized = Self.authorized && url.host=="bridge.invalid" &&
                request.value(forHTTPHeaderField:"Authorization")=="Bearer test-bridge-only"
            if path == "/api/subscriptions" {
                let item = ["id":"sub_a","channel":"default"]
                body = ["subscriptions":scenario == .duplicateSubscriptions ? [item,item] : [item]]
            } else if path.hasSuffix("/responses") {
                body = ["messages":[["sequence":3,"request_id":scenario == .wrongUpdate ? "req_notmine":"req_1",
                         "kind":"progress","channel":"default","text":"Checking lift access"]]]
            } else if path == "/api/messages" || path == "/api/messages/req_1" {
                if request.httpMethod == "POST" {
                    code = 202
                    Self.sent.append(payload())
                    if scenario == .offlineOnce && Self.sent.count == 1 { code = -1 }
                } else { Self.fetches += 1 }
                let form = Self.sent.last ?? [:]
                let reply = Self.fetches>=2 && scenario != .waiting
                let status = scenario == .expired ? "expired" : scenario == .cancelled ? "cancelled" : reply ? "replied" : "pending"
                body = ["request_id":scenario == .wrongTask ? "../somewhere":"req_1",
                        "channel":"default","subscription_id":scenario == .wrongOwner ? "sub_b":"sub_a",
                        "metadata":form["metadata"] ?? [:],"text":form["text"] ?? "",
                        "delivery_status":scenario == .failed ? "failed":"accepted","reply_status":status]
                if reply { body["reply"] = "Lift open until 8 pm." }
            } else { code = 404 }
        }
        if code == -1 { client?.urlProtocol(self,didFailWithError:URLError(.networkConnectionLost));return }
        let response = HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",
                                       headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:body))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor final class DotRelayTests:XCTestCase {
    private func transport(_ mode:BridgeFixture.Mode) -> DotRelay {
        BridgeFixture.reset(mode)
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [BridgeFixture.self]
        return DotRelay(configuration:c)
    }
    private func identity() throws -> RelayAccess {
        try RelayAccess(site:"https://bridge.invalid",key:"test-bridge-only",channel:"default")
    }
    private func box(_ mode:BridgeFixture.Mode,interval:Duration = .milliseconds(20)) async throws -> DotInbox {
        let inbox = DotInbox(service:transport(mode),persistent:false,delay:interval)
        inbox.bind("local-test")
        inbox.configure(site:"https://bridge.invalid",key:"test-bridge-only",channel:"default")
        try await settle(inbox)
        return inbox
    }
    private func settle(_ inbox:DotInbox) async throws {
        for _ in 0..<150 where inbox.running { try await Task.sleep(for:.milliseconds(15)) }
        XCTAssertFalse(inbox.running)
    }
    func testOriginAndCredentialRestrictions() {
        for site in ["http://bridge.invalid","https://name@bridge.invalid","https://bridge.invalid/#x",
                     "https://bridge.invalid/api","https://bridge.invalid?secret=value"] {
            XCTAssertThrowsError(try RelayAccess(site:site,key:"fixture",channel:"default"))
        }
        XCTAssertThrowsError(try RelayAccess(site:"https://bridge.invalid",key:"a\nb",channel:"default"))
    }
    func testBridgeContractProgressAndFinalAreDistinct() async throws {
        let remote = transport(.normal)
        let access = try await remote.verify(identity())
        let ticket = RelayTicket("Check the station lift")
        let (queued,first) = try await remote.check(ticket,access:access)
        XCTAssertEqual(first,.accepted)
        let (noted,progress) = try await remote.check(queued,access:access)
        XCTAssertEqual(progress,.progress("Checking lift access"))
        XCTAssertEqual(noted.sequence,3)
        let (_,result) = try await remote.check(noted,access:access)
        XCTAssertEqual(result,.reply("Lift open until 8 pm."))
        let counts = BridgeFixture.report()
        XCTAssertEqual(counts.0,1)
        XCTAssertEqual(counts.1,2)
        XCTAssertTrue(counts.2)
        let body = try XCTUnwrap(BridgeFixture.sent.first)
        XCTAssertEqual(Set(body.keys),Set(["channel","subscription_id","text","idempotency_key","metadata"]))
        XCTAssertFalse(BridgeFixture.paths.contains("/api/received"))
    }
    func testAmbiguousOrWrongChannelNeverBecomesReady() async throws {
        let inbox = try await box(.duplicateSubscriptions)
        XCTAssertNil(inbox.destination)
        XCTAssertNotNil(inbox.issue)
        inbox.send("ignored",expected:"nothing")
        XCTAssertEqual(BridgeFixture.report().0,0)
        for mode in [BridgeFixture.Mode.wrongOwner,.wrongTask,.wrongUpdate] {
            let other = try await box(mode)
            other.send("Check a ticket",expected:try XCTUnwrap(other.destination))
            try await settle(other)
            XCTAssertNotNil(other.issue)
            XCTAssertTrue(other.reply.isEmpty)
            XCTAssertFalse(other.readyNotice)
        }
    }
    func testDoubleActionAndUnknownDeliveryReuseOneID() async throws {
        let inbox = try await box(.offlineOnce)
        let label = try XCTUnwrap(inbox.destination)
        inbox.send("ask once",expected:"wrong address")
        XCTAssertFalse(inbox.hasTask)
        inbox.send("ask once",expected:label)
        inbox.send("twice",expected:label)
        try await settle(inbox)
        XCTAssertFalse(inbox.knownRequest)
        XCTAssertEqual(BridgeFixture.report().0,1)
        inbox.refresh()
        XCTAssertFalse(inbox.running)
        inbox.refresh(allowRetry:true)
        try await settle(inbox)
        let sent = BridgeFixture.sent
        XCTAssertEqual(sent.count,2)
        XCTAssertEqual(Set(sent.compactMap{$0["idempotency_key"] as? String}).count,1)
        XCTAssertTrue(sent.allSatisfy{$0["text"] as? String=="ask once"})
        XCTAssertTrue(inbox.readyNotice)
        XCTAssertEqual(inbox.reply,"Lift open until 8 pm.")
        inbox.refresh(allowRetry:true)
        XCTAssertEqual(BridgeFixture.report().0,2)
    }
    func testBackgroundAndAccountSwitchQuarantineLateResponses() async throws {
        let inbox = try await box(.normal,interval:.milliseconds(120))
        var announcements = 0
        inbox.onReady = {_,_ in announcements += 1}
        inbox.hearWhenReady = true
        inbox.send("Check",expected:try XCTUnwrap(inbox.destination))
        for _ in 0..<25 where !inbox.knownRequest { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(inbox.knownRequest)
        inbox.setForeground(false)
        try await Task.sleep(for:.milliseconds(220))
        XCTAssertFalse(inbox.hearWhenReady)
        XCTAssertEqual(BridgeFixture.report().1,0)
        inbox.setForeground(true)
        inbox.refresh()
        inbox.bind("different-test-account")
        try await Task.sleep(for:.milliseconds(170))
        XCTAssertEqual(announcements,0)
        XCTAssertFalse(inbox.hasTask)
        XCTAssertNil(inbox.destination)
        XCTAssertTrue(inbox.reply.isEmpty)
    }
    func testTerminalFailureIsNeverAnAnswer() async throws {
        for (mode,phase) in [(BridgeFixture.Mode.failed,RelayPhase.failed),(.cancelled,.cancelled),(.expired,.expired)] {
            let inbox = try await box(mode)
            inbox.send("Check",expected:try XCTUnwrap(inbox.destination))
            try await settle(inbox)
            XCTAssertEqual(inbox.phase,phase)
            XCTAssertTrue(inbox.isFinal)
            XCTAssertFalse(inbox.readyNotice)
            XCTAssertTrue(inbox.reply.isEmpty)
        }
    }
}
#endif
