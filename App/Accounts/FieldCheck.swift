import Foundation
import SwiftUI

struct FieldTrial: Codable, Equatable {
    let choice: InferenceChoice
    let test: Int
    let first: Double
    let total: Double
    let passed: Bool
    // Only the fixed public exercises enter this report.
    var shortAnswer: String? = nil
}
enum FieldCheck {
    static let limit = 4
    static func failure(_ error:Error, taskCancelled:Bool) -> String {
        if taskCancelled || error is CancellationError {
            return String(iris:"Test cancelled. No retry sent.")
        }
        if let network = error as? URLError {
            if network.code == .cancelled { return String(iris:"Request cancelled. No retry sent.") }
            // The integer helps diagnose the interruption without recording
            // request URLs, headers, account data or an underlying error body.
            return AppIssue.readable(network) + String(format:String(iris:" (network error %lld)"),Int64(network.code.rawValue))
        }
        return AppIssue.readable(error)
    }
    static func candidates(_ models:[ChatModel]) -> [InferenceChoice] {
        guard let first = ModelChoice.best(models), ModelChoice.applicable(first,to:models) else { return [] }
        let fast = ["gpt-6-luna","gpt-6.1-terra","gpt-5.6-luna","gpt-5.4-mini","gpt-6.2-sol","gpt-6.1-sol"]
        for name in fast where name != first.model {
            if let m = models.first(where:{$0.slug == name && $0.canSee}) {
                let effort = ModelChoice.options(for:m).contains("none") ? "none" : ModelChoice.nominal(m).effort
                return [first,.init(model:name,effort:effort)]
            }
        }
        if let m = models.first(where:{$0.slug==first.model}),ModelChoice.options(for:m).contains("none"),first.effort != "none" {
            return [first,.init(model:first.model,effort:"none")]
        }
        return [first]
    }
    static func make(_ test:Int) throws -> Question {
        let name = test == 0 ? "Field1847" : "Field2907"
        guard let url = Bundle.main.url(forResource:name,withExtension:"jpg") else { throw AppIssue(String(iris:"Test image missing.")) }
        let data = try Data(contentsOf:url)
        guard data.count <= 800_000 else { throw AppIssue(String(iris:"Test image too large. Stopped.")) }
        let question = test == 0 ? "我坐东铁线去罗湖。按车上这张图，上水后看上面还是下面的分支？另一个终点叫什么？只用中文回答分支和站名。" :
            "花丛里这个黄黑相间、带翅膀的像什么昆虫？是活的还是装饰？只用中文说昆虫名和判断。"
        let scene = SceneContext(hint:test == 0 ? "模拟地点：香港新界。工作日下午。根据车内显示的路线图回答，不推测实时班次。" :
            "模拟地点：香港公园。春日下午。判断以画面证据为准。",usedLocation:false)
        return Question(text:question,source:.glasses,pictures:[Snapshot(jpeg:data,time:1,source:.glasses)],history:[],now:1,concise:true,scene:scene)
    }
    static func correct(_ raw:String,test:Int) -> Bool {
        let t = SpeechGate.normalized(raw)
        if test == 0 {
            let route = t.replacingOccurrences(of:"上水",with:"")
            let upper = route.hasPrefix("上") || ["上方","上面","上边","上支","上邊","上侧","上側","上分支","上路","往上","看上","走上","选上","選上"].contains { route.contains($0) }
            return upper && (t.contains("落马洲") || t.contains("落馬洲") || t.contains("lokmachau")) &&
                !route.hasPrefix("下") && !["罗湖在下","羅湖在下","去下","走下","看下","选下","選下","不是上","不走上","不看上","不是落"].contains { route.contains($0) }
        }
        return t.contains("蜂") && ["装饰","模型","摆件","雕塑","假","仿真","裝飾","擺件","道具","摆设","造型"].contains { t.contains($0) }
            && !["不是装饰","不是裝飾","不是模型","不是假","不是摆件","不是擺件","并非装饰","並非裝飾","是活的不是","是活蜂","是真蜂"].contains { t.contains($0) }
    }
    static func winner(_ samples:[FieldTrial],choices:[InferenceChoice]) -> InferenceChoice? {
        // Only complete, accurate runs qualify. Small differences do not
        // justify sacrificing the primary visual model's reasoning.
        var winner:InferenceChoice?
        var best = Double.infinity
        for choice in choices {
            let rows = samples.filter { $0.choice == choice }
            guard rows.count == 2, Set(rows.map(\.test)) == Set([0,1]),
                  rows.allSatisfy({ $0.passed && $0.first.isFinite && $0.first>0 }) else { continue }
            let mean = rows.map(\.first).reduce(0,+)/2
            if winner == nil || best-mean >= max(0.20,best*0.15) { winner = choice; best = mean }
        }
        return winner
    }
}

/// This mode is launched explicitly for this device test. No camera, mic,
/// location request, personal chat, screenshot or user-supplied text is used.
struct FieldCheckView:View {
    @StateObject private var account = Account()
    @Environment(\.scenePhase) private var phase
    @State private var started = false
    @State private var done = false
    @State private var message = String(iris:"Checking your existing plan access…")
    let open:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            Wordmark()
            BookRule()
            Spacer()
            Text(message).font(.title3)
            Text("Up to four plan requests using two public photos and preset questions. No live camera, mic or location.")
                .font(.footnote).foregroundStyle(Color.subtleInk)
            Spacer()
            if done {
                Button(action:open) { ActionLabel(label:String(iris:"Open Iris")) }.buttonStyle(SoftPress())
            } else { ProgressView() }
        }.padding(28).foregroundStyle(Color.ink).background(Color.paper)
        .task(id:phase) {
            guard phase == .active,!started else { return }
            started = true
            message = await account.fieldTrial { message = $0 }
            done = true
        }
    }
}

struct FieldTrialReport:Codable {
    let samples:[FieldTrial]
    let attempts:Int
    let selected:InferenceChoice?
    let status:String
}
@MainActor final class FieldClock {
    private let start = ProcessInfo.processInfo.systemUptime
    var elapsed:Double { ProcessInfo.processInfo.systemUptime-start }
    private(set) var first:Double?
    func observe(_ text:String) {
        if first == nil && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { first = elapsed }
    }
}
