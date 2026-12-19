import SwiftUI

/// The name shown here comes from the same device and language check used
/// at microphone startup. AssetInventory installs only after the button tap.
struct DictationAssets:View {
    @EnvironmentObject private var prefs:Preferences
    @Environment(\.scenePhase) private var phase
    @State private var plan:AppleSpeechPlan?
    @State private var installing = false
    @State private var failed = false

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let plan {
                if let ready = plan.ready {
                    Text(ready.engine == .transcriber ? String(iris:"SpeechAnalyzer · Ready") : String(iris:"On-device dictation · Ready"))
                        .accessibilityIdentifier("appleReady")
                } else if plan.upgrade == nil {
                    Text("This dictation language is unavailable. Choose another in Settings.")
                }
                if let resource = plan.upgrade {
                    Button {
                        Task { await download(resource,language:prefs.language) }
                    } label: {
                        HStack(spacing:8) {
                            if installing { ProgressView().tint(Color.rust) }
                            Text(installing ? String(iris:"Preparing dictation…") :
                                 resource.engine == .transcriber ? String(iris:"Download SpeechAnalyzer files") : String(iris:"Download dictation files"))
                        }.foregroundStyle(Color.rust).frame(minHeight:44)
                    }
                    .buttonStyle(SoftPress()).disabled(installing).accessibilityIdentifier("getAppleSpeech")
                }
                if failed { Text("Download incomplete. Check your connection and dictation settings.") }
            } else { Text("Checking on-device dictation…") }
        }
        .font(.footnote).foregroundStyle(Color.subtleInk)
        .fixedSize(horizontal:false,vertical:true)
        .task(id:prefs.language) {
            plan = nil
            failed = false
            await refresh(prefs.language)
        }
        .onChange(of:phase) { _,next in
            if next == .active && !installing { Task { await refresh(prefs.language) } }
        }
    }

    @MainActor private func refresh(_ language:String) async {
        let result = await AppleSpeechPlan.resolve(language)
        if prefs.language == language,!Task.isCancelled { plan = result }
    }

    @MainActor private func download(_ resource:AppleSpeechPlan.Resource,language:String) async {
        guard #available(iOS 26,*),!installing else { return }
        installing = true
        failed = false
        defer { installing = false }
        do { try await resource.install() }
        catch { if language == prefs.language { failed = true } }
        await refresh(language)
    }
}
