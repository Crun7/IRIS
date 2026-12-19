import SwiftUI

/// Development-only launch path. Probe the four supported application locales,
/// not a person's settings. Never instantiate SessionRoot, the mic or GPT.
struct AppleRecognitionCheck:View {
    let open:()->Void
    @Environment(\.scenePhase) private var phase
    @State private var entries = [(String,String)]()
    @State private var finished = false
    private static let languages = ["zh-CN","zh-HK","en-GB","en-US"]

    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            Wordmark()
            BookRule()
            Text("Speech recognition").font(.title2)
            Text("Local availability only. No mic, camera, downloads or GPT.")
                .font(.subheadline).foregroundStyle(Color.subtleInk)
            ForEach(entries,id:\.0) { entry in
                HStack { Text(entry.0); Spacer(); Text(entry.1) }.font(.subheadline)
            }
            if !finished { ProgressView().tint(.rust) }
            Spacer()
            Button(action:open) { ActionLabel(label:String(iris:"Open Iris")) }.buttonStyle(SoftPress())
        }.padding(28).foregroundStyle(Color.ink).background(Color.paper)
        .task(id:phase) {
            guard phase == .active,!finished else { return }
            await check()
        }
    }

    @MainActor private func check() async {
        entries.removeAll()
        var rows = [String:[String:String]]()
        for language in Self.languages {
            let plan = await AppleSpeechPlan.resolve(language)
            guard !Task.isCancelled else { return }
            let name = plan.ready?.engine.rawValue ?? "none"
            rows[language] = ["ready":name,"download":plan.upgrade?.engine.rawValue ?? "none"]
            entries.append((language,plan.ready?.engine.rawValue ?? String(iris:"Files needed")))
        }
        defer { finished = true }
        guard let arg = CommandLine.arguments.first(where:{$0.hasPrefix("--probe-id=")}),
              let id = UUID(uuidString:String(arg.dropFirst("--probe-id=".count))),
              let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String else { return }
        let report:[String:Any] = ["probe":id.uuidString,"build":build,"engines":rows]
        let url = URL.cachesDirectory.appendingPathComponent("IrisSpeechCheck.json")
        if let bytes = try? JSONSerialization.data(withJSONObject:report) {
            try? bytes.write(to:url,options:[.atomic,.completeFileProtection])
        }
    }
}
