@testable import Iris
import XCTest
import UIKit
import MWDATCore

@MainActor final class ConnectionTests:XCTestCase {
    func testPairingCannotResolveAnotherDeviceOrExpiredAttempt() {
        var flow=GlassesLink()
        let a=UUID(),b=UUID()
        flow.start(a,device:"one",now:0)
        var sent=[GlassesLink.Prompt.Choice]()
        let item=GlassesLink.Prompt(device:"one",code:"000012",respond:{sent.append($0)})
        XCTAssertTrue(flow.offer(item,for:a,now:1))
        XCTAssertFalse(flow.offer(item,for:a,now:2))
        XCTAssertNil(flow.choose(.confirm,id:b))
        XCTAssertFalse(flow.expired(at:59))
        flow.choose(.confirm,id:item.id)?()
        XCTAssertNil(flow.choose(.hotspot,id:item.id))
        XCTAssertEqual(sent,[.confirm])
        XCTAssertFalse(flow.finish(.cancelled,device:"two",for:a,now:61))
        XCTAssertTrue(flow.finish(.paired,device:"one",for:a,now:62))
        XCTAssertTrue(flow.withheld)
        XCTAssertNil(flow.prompt)
        flow.frame()
        XCTAssertFalse(flow.withheld)
        flow.start(b,device:"one",now:64)
        XCTAssertFalse(flow.finish(.cancelled,device:"one",for:a,now:65))
        XCTAssertFalse(flow.offer(item,for:a,now:65))
        XCTAssertNil(flow.outcome)
        XCTAssertTrue(flow.expired(at:105))
    }
    func testHotspotChoiceIsExplicitAndTimeoutBounded() {
        var link=GlassesLink()
        let id=UUID()
        var chosen:GlassesLink.Prompt.Choice?
        let request=GlassesLink.Prompt(device:"one",code:"012345",respond:{chosen=$0})
        link.start(id,device:"one",now:0)
        XCTAssertTrue(link.offer(request,for:id,now:10))
        XCTAssertTrue(link.withheld)
        XCTAssertFalse(link.expired(at:68))
        XCTAssertTrue(link.expired(at:111))
        link.choose(.hotspot,id:request.id)?()
        XCTAssertEqual(chosen,.hotspot)
        XCTAssertTrue(link.finish(.cancelled,device:"one",for:id,now:12))
        XCTAssertTrue(link.expired(at:53))
        link.frame()
        XCTAssertFalse(link.expired(at:200))
    }
    func testTeardownDefersRetryAndRejectsLateRestarts() async throws {
        let drain=GlassesDrain(settle:0.02)
        var stopped=false
        drain.track { stopped }
        XCTAssertFalse(drain.ready)
        do { try await drain.wait(timeout:0.01); XCTFail("should not reopen") } catch {}
        stopped=true
        try await drain.wait()
        XCTAssertTrue(drain.ready)
        drain.track { false }
        let job=Task { try await drain.wait() }
        job.cancel()
        do { try await job.value; XCTFail() } catch is CancellationError {}
        drain.track { true }
        try await drain.wait()
        XCTAssertTrue(drain.ready)
        XCTAssertTrue(VisualInput.issue(.deviceNotWorn).contains("佩戴"))
    }
    func testVisibleCatalogAndEffortSupport() {
        let tera=ChatModel(slug:"gpt-6.1-terra",display_name:"Terra",visibility:"list")
        let sol=ChatModel(slug:"gpt-6.2-sol",display_name:"Sol",visibility:"list")
        var luna=ChatModel(slug:"gpt-6-luna",display_name:"Luna",visibility:"list")
        let opaque=ChatModel(slug:"gpt-unknown",display_name:"Unknown",visibility:"list")
        let auto=InferenceChoice(model:tera.id,effort:"low")
        XCTAssertEqual(ModelChoice.best([opaque,sol,luna,tera]),auto)
        XCTAssertFalse(ModelChoice.options(for:sol).contains("none"))
        XCTAssertNil(ModelChoice.nominal(opaque).effort)
        XCTAssertEqual(FieldCheck.candidates([luna,tera]),[auto,.init(model:luna.id,effort:"none")])
        luna.input_modalities=["text"]
        XCTAssertEqual(ModelChoice.best([luna,sol],measured:.init(model:luna.id,effort:"low"))?.model,sol.id)
        luna.efforts=["high"]
        XCTAssertFalse(ModelChoice.options(for:luna).contains("low"))
    }
    func testFieldNetworkFailureIncludesOnlySafeDiagnosticInfo() {
        let error = URLError(.badServerResponse,userInfo:[NSLocalizedDescriptionKey:"private-data"])
        let status = FieldCheck.failure(error,taskCancelled:false)
        XCTAssertTrue(status.contains(String(error.code.rawValue)))
        XCTAssertFalse(status.contains("private-data"))
        XCTAssertNotEqual(status,FieldCheck.failure(error,taskCancelled:true))
        XCTAssertTrue(FieldCheck.failure(URLError(.cancelled),taskCancelled:false).contains("请求已取消"))
        XCTAssertEqual(FieldCheck.failure(AppIssue.http(429),taskCancelled:false),AppIssue.http(429).message)
    }
    func testRealImagesAreIndependentOfPersonalData() throws {
        XCTAssertEqual(FieldCheck.limit,4)
        for i in 0...1 {
            let q=try FieldCheck.make(i)
            XCTAssertTrue(q.history.isEmpty)
            XCTAssertEqual(q.pictures.count,1)
            XCTAssertNotNil(UIImage(data:q.pictures[0].jpeg))
            XCTAssertFalse(q.scene?.usedLocation ?? true)
        }
        XCTAssertTrue(FieldCheck.correct("上面，落马洲。",test:0))
        XCTAssertFalse(FieldCheck.correct("下，落马洲。",test:0))
        XCTAssertFalse(FieldCheck.correct("上水后看下面，另一个终点落马洲。",test:0))
        XCTAssertTrue(FieldCheck.correct("上水後看上面的分支，另一端是落馬洲。",test:0))
        XCTAssertFalse(FieldCheck.correct("看下方，落马洲在上面。",test:0))
        XCTAssertTrue(FieldCheck.correct("蜜蜂，花园摆件。",test:1))
        XCTAssertFalse(FieldCheck.correct("蜜蜂，是活的。",test:1))
        XCTAssertFalse(FieldCheck.correct("蜜蜂，不是擺件。",test:1))
    }
    func testAccuracyBeatsSpeedAndTieKeepsVisualModel() {
        let a=InferenceChoice(model:"a",effort:"low"),b=InferenceChoice(model:"b",effort:"none")
        func run(_ m:InferenceChoice,_ t:Double,_ ok:Bool) -> [FieldTrial] {
            (0...1).map { FieldTrial(choice:m,test:$0,first:t,total:t+0.1,passed:ok) }
        }
        let good=run(a,1.5,true)
        XCTAssertEqual(FieldCheck.winner(good+run(b,0.4,false),choices:[a,b]),a)
        XCTAssertEqual(FieldCheck.winner(good+run(b,0.8,true),choices:[a,b]),b)
        XCTAssertEqual(FieldCheck.winner(good+run(b,1.45,true),choices:[a,b]),a)
        XCTAssertNil(FieldCheck.winner(run(b,0.8,false),choices:[a,b]))
    }
}
