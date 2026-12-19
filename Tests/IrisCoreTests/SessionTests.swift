import XCTest
@testable import IrisCore
import Security
import CryptoKit

final class SessionTests: XCTestCase {
    private func frame(_ index: Int, _ time: Double, _ source: VisionSource = .glasses) -> Snapshot {
        Snapshot(jpeg: Data([UInt8(index)]), time:time, source:source)
    }
    func testNeverSendPictureInVoiceOnly() throws {
        let sample = frame(23, 3)
        let past = Exchange(question:"什么",answer:"橘子",snapshot:sample,source:.glasses)
        let q = Question(text:"换个话题",source:.voice,pictures:[sample], history:[past],now:3.5,concise:true)
        let request = try q.request(model:"example")
        let raw = String(decoding:request,as:UTF8.self)
        XCTAssertFalse(raw.contains("image_url"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with:request) as? [String:Any])
        XCTAssertEqual(Set(json.keys),Set(["model","instructions","input","store","stream"]))
        XCTAssertEqual(json["store"] as? Bool,false)
        XCTAssertEqual(json["stream"] as? Bool,true)
        XCTAssertTrue(raw.contains("橘子"))
    }
    func testSnapshotsAreBoundedByAgeAndCamera() {
        var window = VisualWindow()
        for index in 0...30 { window.insert(frame(index, Double(index)*0.45)) }
        XCTAssertLessThanOrEqual(window.frames.count,12)
        XCTAssertTrue(window.select(for:.voice,onset:nil,now:14).isEmpty)
        XCTAssertTrue(window.select(for:.glasses,onset:nil,now:18).isEmpty)
        XCTAssertTrue(window.select(for:.phone,onset:nil,now:14).isEmpty)
        window.insert(frame(88,14,.phone))
        window.insert(frame(1,12,.phone))
        XCTAssertEqual(window.frames,[frame(88,14,.phone)])
        window.clear()
        XCTAssertTrue(window.frames.isEmpty)
    }
    func testQuestionWithMissingCurrentImageFailsClosed() {
        let question = Question(text:"看看",source:.glasses,pictures:[frame(1,1),frame(4,10,.phone)],history:[],now:10,concise:true)
        XCTAssertThrowsError(try question.request(model:"test"))
    }
    func testCorrectionUsesFreshViewAndOnlyPreviousQuestionText() throws {
        let past = Exchange(question:"先前",answer:"已回答",snapshot:frame(1,2),source:.glasses)
        let question = Question(text:"现在这个，只说颜色",source:.glasses,pictures:[frame(2,4)],
                                history:[past],now:4.1,concise:true,interrupted:"刚才那个是什么")
        let data = try question.request(model:"test")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with:data) as? [String:Any])
        let messages = try XCTUnwrap(json["input"] as? [[String:Any]])
        let current = try XCTUnwrap(messages.last?["content"] as? [[String:String]])
        XCTAssertTrue(current.first?["text"]?.contains("刚才那个是什么") == true)
        XCTAssertTrue(current.contains { $0["text"] == question.text })
        XCTAssertEqual(current.compactMap { $0["image_url"] },["data:image/jpeg;base64,Ag=="])
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("AQ=="))
    }
    func testSpeakingThenTurningHead() {
        var window = VisualWindow()
        window.insert(frame(1,1))
        window.insert(frame(2,1.5))
        window.insert(frame(3,2))
        window.insert(frame(4,3.3))
        XCTAssertEqual(window.select(for:.glasses, onset:1.1, now:3.6), [frame(1,1),frame(4,3.3)])
        XCTAssertEqual(window.select(for:.glasses, onset:2.97, now:3.7), [frame(4,3.3)])
    }
    func testHistoryMatchesReferencedObject() throws {
        let early = frame(1,1), late = frame(4,3.3)
        let first = Question(text:"这个是什么",source:.glasses,pictures:[early,late],history:[],now:3.6,concise:true)
        let next = Question(text:"现在这个呢",source:.glasses,pictures:[late],history:[
            Exchange(question:first.text,answer:"拿铁",snapshot:first.reference,source:.glasses)
        ],now:4,concise:true)
        XCTAssertEqual(first.reference,early)
        XCTAssertEqual(next.reference,late)
        let data = try next.request(model:"test")
        let item = try XCTUnwrap(try JSONSerialization.jsonObject(with:data) as? [String:Any])
        let messages = try XCTUnwrap(item["input"] as? [[String:Any]])
        let previous = try XCTUnwrap(messages.first?["content"] as? [[String:String]])
        XCTAssertEqual(previous.last?["image_url"],"data:image/jpeg;base64,AQ==")
        XCTAssertEqual(Question(text:"现在是什么",source:.glasses,pictures:[early,late],history:[],now:3.6,concise:true).reference,late)
    }
    func testBoundHistoryAndRemovePreviousImages() throws {
        var d = Dialogue()
        for n in 0...30 { d.append(Exchange(question:"question\(n)",answer:"answer\(n)",snapshot:frame(n,Double(n)))) }
        XCTAssertEqual(d.turns.count,24)
        XCTAssertEqual(d.turns.compactMap(\.snapshot),[frame(30,30)])
        let query = Question(text:"和上个比",source:.glasses,pictures:[frame(31,31)],history:d.turns,now:31,concise:true)
        let data = try query.request(model:"test")
        let text = String(decoding:data,as:UTF8.self)
        XCTAssertEqual(text.components(separatedBy:"input_image").count-1,2)
        XCTAssertTrue(text.contains("question23"))
        XCTAssertFalse(text.contains("question22"))
        d.purgePictures()
        XCTAssertTrue(d.turns.compactMap(\.snapshot).isEmpty)
        d.clear()
        XCTAssertTrue(d.turns.isEmpty)
    }
    func testSSETruncationAndCompletion() throws {
        var s = ReplyStream()
        XCTAssertEqual(try s.line("event: response.output_text.delta"),.skip)
        XCTAssertEqual(try s.line(#"data: {"type":"response.output_text.delta","delta":"你好"}"#),.text("你好"))
        XCTAssertEqual(try s.line("data: [DONE]"),.skip)
        XCTAssertThrowsError(try s.result())
        XCTAssertEqual(try s.line(#"data: {"type":"response.completed"}"#),.complete)
        XCTAssertEqual(try s.result(),"你好")
        XCTAssertEqual(try s.line(#"data: {"type":"response.output_text.delta","delta":"迟到"}"#),.skip)
        XCTAssertEqual(try s.result(),"你好")
    }
    func testFinalTextRecoveryAndNoDuplicateSpeech() throws {
        let delta = #"data: {"type":"response.output_text.delta","delta":"车"}"#
        let done = #"data: {"type":"response.output_text.done","text":"车站"}"#
        let complete = #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","content":[{"type":"output_text","text":"not user-facing"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"车站"}]}]}}"#
        for lines in [[complete],[done,complete],[delta,done,complete],[delta,complete],[done,done,complete]] {
            var stream = ReplyStream(), spoken = ""
            for line in lines {
                if case .text(let part) = try stream.line(line) { spoken += part }
            }
            XCTAssertTrue(stream.complete)
            XCTAssertEqual(try stream.result(),"车站")
            XCTAssertEqual(spoken,"车站")
        }
    }

    func testFinalTextStillRequiresSuccessfulBoundedCompletion() throws {
        var stream = ReplyStream()
        _ = try stream.line(#"data: {"type":"response.output_text.done","text":"未完成"}"#)
        XCTAssertThrowsError(try stream.result())
        XCTAssertThrowsError(try stream.line(#"data: {"type":"response.completed","response":{"status":"incomplete"}}"#))
        XCTAssertFalse(stream.complete)
        let line = try JSONSerialization.data(withJSONObject:["type":"response.output_text.done","text":String(repeating:"中",count:8001)])
        XCTAssertThrowsError(try stream.line("data: "+String(decoding:line,as:UTF8.self)))
        var refusal=ReplyStream()
        _=try refusal.line(#"data: {"type":"response.refusal.done","refusal":"无法回答"}"#)
        _=try refusal.line(#"data: {"type":"response.completed"}"#)
        XCTAssertEqual(try refusal.result(),"无法回答")
    }

    func testEarlyError() throws {
        var s = ReplyStream()
        _ = try s.line(#"data: {"type":"response.output_text.delta","delta":"一半"}"#)
        XCTAssertThrowsError(try s.line(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#)) {
            XCTAssertEqual(($0 as? AppIssue), AppIssue.http(429))
        }
        XCTAssertThrowsError(try s.result())
        XCTAssertThrowsError(try s.line("data: invalid"))
        XCTAssertThrowsError(try s.line(#"data: {"type":"response.incomplete"}"#))
        for code in ["subscription_sharing_usage_limit_exceeded","chatpass_v2_invalid_authorization_context"] {
            XCTAssertThrowsError(try s.line("data: {\"type\":\"error\",\"code\":\"\(code)\"}")) {
                XCTAssertTrue(($0 as? AppIssue)?.requiresPause == true)
            }
        }
    }
    func testChunksAndStop() {
        var chunks = SpokenChunks()
        XCTAssertEqual(chunks.add("你看，"), [])
        XCTAssertEqual(chunks.add("这是**绿茶**。容量"),["你看，这是绿茶。"])
        XCTAssertEqual(chunks.add("是 3.5 升",finish:true),["容量是 3.5 升"])
        XCTAssertEqual(SpeechGate.action("停一下！"),.interrupt)
        XCTAssertEqual(SpeechGate.action("等会儿"),.interrupt)
        XCTAssertEqual(SpeechGate.action("暂停。"),.pause)
        XCTAssertEqual(SpeechGate.action("结束对话。"),.end)
        XCTAssertEqual(SpeechGate.action("Iris，结束。"),.end)
        XCTAssertEqual(SpeechGate.action("再见 Iris！"),.end)
        XCTAssertEqual(SpeechGate.action("Iris 是什么意思？"),.question)
        XCTAssertEqual(SpeechGate.action("不要停。"),.question)
        XCTAssertEqual(SpeechGate.action("暂停这个词怎么说？"),.question)
    }
    func testSmallCorrectionsCarryMeaningDuringPlayback() {
        let changes = [
            ("前面应该走左边出口","前面应该走右边出口"),
            ("前面的车站应该是三号线","前面的车站应该是四号线"),
            ("现在应该是13号站台","现在应该是12号站台"),
            ("这个入口现在可以进去","这个入口现在不可以进去"),
            ("这个入口现在不可以进去","这个入口现在可以进去"),
            ("请从二楼的东门进入","请从二楼的西门进入"),
            ("Take the exit on the left now","Take the exit on the right now")
        ]
        for (spoken,heard) in changes {
            XCTAssertTrue(SpeechGate.accepts(heard,whilePlaying:"我看到了。"+spoken+"。"),heard)
            XCTAssertFalse(SpeechGate.accepts(spoken,whilePlaying:spoken),spoken)
        }
        for (spoken,heard) in [("这瓶含500毫升","这瓶含有500毫升"),("这瓶有500毫升","这瓶有五百毫升"),
                               ("地铁是3号线","地铁是三号线"),("请向左走","向左走")] {
            XCTAssertFalse(SpeechGate.accepts(heard,whilePlaying:spoken),heard)
        }
    }

    func testBargeInAndEcho() {
        XCTAssertTrue(SpeechGate.accepts("只说容量",whilePlaying:"这个瓶子是玻璃的"))
        XCTAssertTrue(SpeechGate.accepts("等等，",whilePlaying:"等等我"))
        XCTAssertFalse(SpeechGate.accepts("这瓶含 500 毫升",whilePlaying:"这瓶含500毫升。"))
        XCTAssertFalse(SpeechGate.accepts("这瓶含有500毫升",whilePlaying:"这瓶含500毫升。"))
        XCTAssertFalse(SpeechGate.accepts("， 。",whilePlaying:""))
    }
}

final class AuthenticationTests: XCTestCase {
    func testDynamicRegistrationContract() throws {
        let attempt = try LoginAttempt(hostID:"urn:uuid:demo",port:41000)
        let url = try attempt.url()
        let items = try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems)
        let params = Dictionary(uniqueKeysWithValues:items.map { ($0.name,$0.value ?? "") })
        XCTAssertEqual(params["agent_name_hint"],"Iris")
        XCTAssertEqual(params["client_id"],"dynamic_agent_client")
        XCTAssertEqual(params["ext_agent_host_id"],"urn:uuid:demo")
        XCTAssertEqual(params["redirect_uri"],"http://127.0.0.1:41000/auth/callback")
        XCTAssertEqual(params["code_challenge"],Data(SHA256.hash(data:Data(attempt.verifier.utf8))).url64)
        XCTAssertTrue((params["scope"] ?? "").contains("chatgpt.tokens.use.direct"))
        XCTAssertNil(params["code_verifier"])
        XCTAssertEqual(attempt.verifier.count,43)
        let next = try LoginAttempt(hostID:"urn:uuid:demo",port:41001,registered:"oaiapp_example")
        XCTAssertNotEqual(attempt.nonce,next.nonce)
        XCTAssertNotEqual(attempt.state,next.state)
        XCTAssertNotEqual(attempt.verifier,next.verifier)
        XCTAssertFalse(try next.url().absoluteString.contains("agent_name_hint"))
        XCTAssertTrue(try next.url(consent:true).absoluteString.contains("prompt=consent"))
    }
    func testCallbackHardening() throws {
        let a = try LoginAttempt(hostID:"host",port:56789)
        let path = "GET /auth/callback?state=\(a.state)&code=aa%2Bbb%3D&client_id=issued HTTP/1.1\r\nHost: 127.0.0.1:56789"
        let result = try XCTUnwrap(a.validate(path)).get()
        XCTAssertEqual(result,CodeGrant(client:"issued",code:"aa+bb="))
        XCTAssertEqual(a.exchange(result)["client_id"],"issued")
        XCTAssertEqual(a.exchange(result)["redirect_uri"],a.redirect)
        XCTAssertFalse(PlanConfig.form(a.exchange(result)).contains("aa+bb"))
        XCTAssertNil(a.validate(path.replacingOccurrences(of:a.state,with:"wrong")))
        XCTAssertNil(a.validate(path.replacingOccurrences(of:"127.0.0.1",with:"example.com")))
        XCTAssertNil(a.validate(path.replacingOccurrences(of:"&code=",with:"&state=duplicate&code=")))
        XCTAssertNil(a.validate(path.replacingOccurrences(of:"GET",with:"POST")))
        XCTAssertNil(a.validate(path.replacingOccurrences(of:"callback?",with:"callback/extra?")))
        XCTAssertThrowsError(try a.validate(path.replacingOccurrences(of:"issued",with:PlanConfig.dynamic))?.get())
        XCTAssertThrowsError(try a.validate(path.replacingOccurrences(of:"code=",with:"error=access_denied&code="))?.get())
        let b = try LoginAttempt(hostID:"host",port:56789,registered:"known")
        let rebound = path.replacingOccurrences(of:a.state,with:b.state)
        XCTAssertThrowsError(try b.validate(rebound)?.get())
        XCTAssertEqual(try b.validate(rebound.replacingOccurrences(of:"&client_id=issued",with:""))?.get().client,"known")
    }
    func testRealRS256SignatureAndClaims() throws {
        let params: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits:2048]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(params as CFDictionary,nil))
        let pub = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let bytes = try XCTUnwrap(SecKeyCopyExternalRepresentation(pub,nil)) as Data
        // Apple exports a PKCS#1 SEQUENCE with a 257-byte positive INTEGER and 65537.
        let n = Data(bytes.suffix(261).prefix(256))
        let keys = OpenID.SetOfKeys(keys:[.init(kid:"example",kty:"RSA",n:n.url64,e:"AQAB",use:"sig",alg:"RS256")])
        func make(_ issuer: String = PlanConfig.issuer, exp:Int = 1000) throws -> String {
            let token = Data(#"{"alg":"RS256","kid":"example"}"#.utf8).url64 + "." +
                (try JSONSerialization.data(withJSONObject:["iss":issuer,"nonce":"abc","aud":"app","sub":"tester","exp":exp,"iat":80])).url64
            let sig = try XCTUnwrap(SecKeyCreateSignature(key,.rsaSignatureMessagePKCS1v15SHA256,Data(token.utf8) as CFData,nil)) as Data
            return token + "." + sig.url64
        }
        func check(_ token: String, client:String = "app", nonce:String = "abc") throws -> String {
            try OpenID.check(token:token,keys:keys,client:client,nonce:nonce,now:Date(timeIntervalSince1970:100)).subject
        }
        let valid = try make()
        XCTAssertEqual(try check(valid),"tester")
        XCTAssertThrowsError(try check(make("https://example.org")))
        XCTAssertThrowsError(try check(make(exp:99)))
        XCTAssertThrowsError(try check(valid,client:"other"))
        XCTAssertThrowsError(try check(valid,nonce:"other"))
        XCTAssertThrowsError(try check(valid + "XYZ"))
    }
    func testNoGrantNoInferenceAndRotation() throws {
        func tokens(_ scope:String?, _ refresh:String?, previous:SessionTokens?=nil) throws -> SessionTokens {
            try SessionTokens(TokenReply(access_token:"x",refresh_token:refresh,id_token:nil,expires_in:3600,scope:scope,token_type:"Bearer",earliest_refresh_at:nil), previous:previous)
        }
        XCTAssertFalse(try tokens("openid","one").plan)
        XCTAssertFalse(try tokens("chatgpt.tokens.use.direct.fake","two").plan)
        let existing = try tokens("openid chatgpt.tokens.use.direct","valid")
        XCTAssertTrue(existing.plan)
        let rotated = try tokens(nil,"new",previous:existing)
        XCTAssertEqual(rotated.refresh,"new")
        XCTAssertTrue(rotated.plan)
        XCTAssertFalse(rotated.needsRefresh(Date()))
        XCTAssertTrue(rotated.needsRefresh(Date().addingTimeInterval(3550)))
        XCTAssertFalse(try tokens("openid","last",previous:rotated).plan)
    }
    func testTokenTimestampsAndIdentityOnly() throws {
        let identityOnly = try JSONDecoder().decode(TokenReply.self,from:Data(#"{"scope":"openid email profile","id_token":"test"}"#.utf8))
        XCTAssertFalse(try SessionTokens(identityOnly).plan)
        for value in ["1893456000", "\"1893456000\"", "1893456000000", "\"2030-01-01T00:00:00Z\""] {
            let json = "{\"earliest_refresh_at\":\(value),\"access_token\":\"sample\",\"expires_in\":3600}"
            let reply = try JSONDecoder().decode(TokenReply.self,from:Data(json.utf8))
            XCTAssertEqual(reply.earliest_refresh_at,1893456000)
        }
    }
}
