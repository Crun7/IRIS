import CryptoKit
import XCTest
@testable import IrisCore

final class ArchiveTests: XCTestCase {
    private let key = SymmetricKey(size:.bits256)
    private let scope = SessionArchive.scope(client:"client",subject:"subject")
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Test-" + UUID().uuidString)
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath:root.path) { try FileManager.default.removeItem(at:root) }
    }
    private func sample(_ count:Int = 1) -> Dialogue {
        var value = Dialogue()
        for i in 0..<count {
            let frame = Snapshot(jpeg:Data("sensitive-photo".utf8),time:55,source:.glasses)
            value.append(Exchange(question:"私密问题-\(i)",answer:"私密回答-\(i)",snapshot:frame,source:.glasses))
        }
        return value
    }
    private func file(_ archive:SessionArchive,_ id:UUID) -> URL {
        archive.folder.appendingPathComponent(id.uuidString).appendingPathExtension("sj")
    }
    func testRoundTripIsTextOnlyAndBounded() throws {
        let store = try SessionArchive(parent:root,scope:scope,key:key)
        let record = Checkpoint(title:"    ",dialogue:sample(30))
        XCTAssertEqual(record.title,"私密问题-0")
        let plaintext = String(decoding:try JSONEncoder().encode(record),as:UTF8.self)
        XCTAssertFalse(plaintext.contains("snapshot"))
        XCTAssertFalse(plaintext.contains(Data("sensitive-photo".utf8).base64EncodedString()))
        try store.save(record)
        let ciphertext = try Data(contentsOf:file(store,record.id))
        XCTAssertNil(ciphertext.range(of:Data("私密".utf8)))
        let restored = try store.load(record.id)
        XCTAssertEqual(restored,record)
        let turns = restored.restore().turns
        XCTAssertEqual(turns.count,24)
        XCTAssertEqual(restored.restore().transcript.count,30)
        var continued = restored.restore()
        continued.append(Exchange(question:"接着聊",answer:"好"))
        try store.save(Checkpoint(id:record.id,title:record.title,dialogue:continued))
        let updated = try store.load(record.id)
        XCTAssertEqual(updated.lines.count,31)
        XCTAssertEqual(updated.lines.first?.question,"私密问题-0")
        XCTAssertTrue(updated.restore().transcript.allSatisfy { $0.snapshot == nil })
        XCTAssertTrue(turns.allSatisfy { $0.snapshot == nil })
        XCTAssertEqual(turns.last?.source,.glasses)
        let q = Question(text:"继续",source:.voice,pictures:[],history:turns,now:56,concise:true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:q.request(model:"gpt")) as? [String:Any])
        let body = try XCTUnwrap(object["input"] as? [[String:Any]])
        XCTAssertEqual(body.count,17)
        XCTAssertTrue(try XCTUnwrap(String(data:JSONSerialization.data(withJSONObject:body.first!),encoding:.utf8)).contains("私密问题-22"))
        XCTAssertFalse(String(decoding:try q.request(model:"gpt"),as:UTF8.self).contains("input_image"))
    }
    func testRejectsCrossAccountSubstitutionAndWrongKeys() throws {
        let store = try SessionArchive(parent:root,scope:scope,key:key)
        let second = SessionArchive.scope(client:"client",subject:"another")
        XCTAssertNotEqual(scope,second)
        XCTAssertNotEqual(scope,SessionArchive.scope(client:"other",subject:"subject"))
        let other = try SessionArchive(parent:root,scope:second,key:key)
        let item = Checkpoint(title:"只有我",dialogue:sample())
        try store.save(item)
        XCTAssertTrue(try other.list().items.isEmpty)
        try FileManager.default.copyItem(at:file(store,item.id),to:file(other,item.id))
        XCTAssertThrowsError(try other.load(item.id))
        XCTAssertEqual(try other.list().unreadable,1)
        let wrong = try SessionArchive(parent:root,scope:scope,key:SymmetricKey(size:.bits256))
        XCTAssertThrowsError(try wrong.load(item.id))
        XCTAssertEqual(try store.load(item.id),item)
        XCTAssertThrowsError(try SessionArchive(parent:root,scope:"../invalid",key:key))
    }
    func testTamperDetectionKeepsOtherSessionsReadable() throws {
        let store = try SessionArchive(parent:root,scope:scope,key:key)
        let first = Checkpoint(title:"第一项",dialogue:sample())
        let second = Checkpoint(title:"第二项",dialogue:sample())
        try store.save(first)
        try store.save(second)
        var data = try Data(contentsOf:file(store,first.id))
        try data.write(to:file(store,UUID()))
        data[data.endIndex-1] ^= 1
        try data.write(to:file(store,first.id))
        XCTAssertThrowsError(try store.load(first.id))
        let result = try store.list()
        XCTAssertEqual(result.unreadable,2)
        XCTAssertEqual(result.items,[second])
    }
    func testUpdatingSortingAndDeletingCheckpoints() throws {
        let store = try SessionArchive(parent:root,scope:scope,key:key)
        let now = Date()
        let old = Checkpoint(title:"  旧  ",dialogue:sample(),at:now.addingTimeInterval(-8))
        let other = Checkpoint(title:"其他",dialogue:sample(2),at:now)
        try store.save(other)
        try store.save(old)
        XCTAssertEqual(try store.list().items,[other,old])
        let update = Checkpoint(id:old.id,title:"  续聊  ",dialogue:sample(3),at:now.addingTimeInterval(1))
        try store.save(update)
        XCTAssertEqual(update.title,"续聊")
        XCTAssertEqual(try store.list().items,[update,other])
        XCTAssertThrowsError(try store.save(Checkpoint(id:old.id,title:"空",dialogue:Dialogue())))
        XCTAssertEqual(try store.load(old.id),update)
        try store.delete(old.id)
        XCTAssertEqual(try store.list().items,[other])
        XCTAssertThrowsError(try store.load(old.id))
    }
    func testDotURLCarriesOnlyTheUserSelectedShortcutName() throws {
        for name in ["呼叫我的 Dot","Dot &input=clipboard#fragment","abc?name=override", "A+B=二"] {
            let url = try XCTUnwrap(DotLink.run(name))
            let parts = try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false))
            XCTAssertEqual(parts.scheme,"shortcuts")
            XCTAssertEqual(parts.host,"run-shortcut")
            XCTAssertNil(parts.fragment)
            XCTAssertEqual(parts.queryItems,[URLQueryItem(name:"name",value:name)])
        }
        XCTAssertNil(DotLink.run("   "))
        XCTAssertNil(DotLink.run("测试\n指令"))
        XCTAssertNil(DotLink.run(String(repeating:"x",count:101)))
        XCTAssertTrue(DotLink.draft(for:nil).isEmpty)
        let draft = DotLink.draft(for:sample(4).turns.last)
        XCTAssertTrue(draft.contains("私密问题-3"))
        XCTAssertFalse(draft.contains("私密问题-2"))
        XCTAssertFalse(draft.contains("sensitive-photo"))
    }
}
