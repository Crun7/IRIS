import SwiftUI

@main
struct IrisApp: App {
    @State private var checking = CommandLine.arguments.contains("--check-serena")
    @State private var checkingSpeech = CommandLine.arguments.contains("--check-recognition")
    var body: some Scene {
        WindowGroup {
            if checkingSpeech {
                AppleRecognitionCheck { checkingSpeech = false }
                    .environment(\.locale,InterfaceLanguage.read().locale)
                    .preferredColorScheme(.light)
            } else if checking {
                SerenaCheckView { checking = false }
                    .environment(\.locale,InterfaceLanguage.read().locale)
                    .preferredColorScheme(.light)
            }
            else { SessionRoot() }
        }
    }
}

private struct SessionRoot: View {
    @StateObject private var session = ConversationSession()
    @StateObject private var recognizers = RecognitionLibrary()
    var body: some View {
        Stage()
                .environmentObject(session)
                .environmentObject(session.audio)
                .environmentObject(session.video)
                .environmentObject(session.account)
                .environmentObject(session.prefs)
                .environmentObject(session.sight)
                .environmentObject(session.reader)
                .environmentObject(session.inbox)
                .environmentObject(session.liveCall)
                .environmentObject(session.liveSettings)
                .environmentObject(recognizers)
                .preferredColorScheme(.light)
                .tint(.ink)
    }
}

struct Stage: View {
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var call: ConversationSession
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var video: VisualInput
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var shortcut = VoiceLaunch.shared
    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            Group {
                if call.isDemo { DemoView() }
                else if account.signed && call.showsConversation { ChatView() }
                else { AssistantHome() }
            }.accessibilityHidden(video.link.prompt != nil)
             .allowsHitTesting(video.link.prompt == nil)
            if call.sheet == nil, video.link.prompt != nil { AwarePairing() }
            if phase != .active {
                Color.paper.ignoresSafeArea()
                Wordmark()
            }
        }
        .foregroundStyle(Color.ink)
        .onChange(of: phase) { _, value in
            if value == .inactive { call.foregroundChanged(false); call.refreshLocation(active:false) }
            if value != .inactive { call.background(value == .background) }
            if value == .active { video.recheckRegistration() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            call.reader.stop()
            call.sight.resetMemory()
            if call.prefs.foregroundSpeech && (call.live || call.testing || call.audio.preparingSerena || call.audio.loadingRecognition) {
                call.pause(String(iris:"Memory is low. Iris paused and unloaded the voice model."))
            }
            SerenaWorker.shared.unload()
        }
        .onOpenURL { url in Task { await video.callback(url) } }
        .onChange(of: account.plan) { _, granted in
            if !granted && (call.live || call.connecting || call.waiting) {
                call.pause(String(iris:"Plan access interrupted. Sign in to ChatGPT again."))
            }
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if CommandLine.arguments.contains("--pairing-fixture") {
                if CommandLine.arguments.contains("--pairing-sheet") { call.sheet = .diagnostics }
                video.fixturePairing("123456")
            }
            #endif
            if let seconds = LiveSelfTest.requested { await LiveSelfTest.shared.run(seconds:seconds) }
            if account.plan && account.models.isEmpty { await account.discover() }
            #if DEBUG && targetEnvironment(simulator)
            if CommandLine.arguments.contains("--framing-glasses") { call.showFramingFixture(.glasses) }
            if CommandLine.arguments.contains("--framing-phone") { call.showFramingFixture(.phone) }
            if CommandLine.arguments.contains("--live-demo") { await LiveDemo.run(call) }
            #endif
        }
        .task(id:shortcut.incoming?.id) {
            guard let item = shortcut.incoming else { return }
            defer { if item.id == shortcut.incoming?.id { shortcut.incoming = nil } }
            let owner = account.signedScope
            for _ in 0..<60 {
                if phase == .active { break }
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
            guard phase == .active, !Task.isCancelled, owner == account.signedScope else { return }
            call.importFromShortcut(item.text)
        }
        .task(id:shortcut.requested) {
            guard let date = shortcut.requested else { return }
            defer { if date == shortcut.requested { shortcut.clear() } }
            guard account.plan, !account.welcome, !call.isDemo, call.sheet == nil,
                  !call.live, !call.connecting, !call.waiting else { return }
            if call.hasSession {
                call.message = String(iris:"A chat is still open. Resume it or end it to start fresh.")
                return
            }
            for _ in 0..<100 {
                if phase == .active && account.ready { break }
                if phase == .background && Date().timeIntervalSince(date) > 2 { return }
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
            guard !Task.isCancelled, phase == .active, Date().timeIntervalSince(date) < 11, account.ready,
                  call.sheet == nil, !call.hasSession else { return }
            call.select(.voice)
            call.begin()
        }
        .onChange(of: account.welcome) { _, enabled in if enabled { call.sheet = nil } }
        .sheet(item: $call.sheet, onDismiss: {
            call.reader.stop()
            call.stopTesting()
            call.discardHandoff()
        }) { sheet in
            SheetHost(screen:sheet)
                .environment(\.locale,prefs.interfaceLanguage.locale)
        }
        .alert("ChatGPT plan connected", isPresented:$account.welcome) {
            Button("Got it") {}
            Link("Manage usage", destination: PlanConfig.usage)
        } message: {
            Text("Questions use your plan allowance or credits. After a pause, Iris sends the transcript, which may include other voices. Camera modes also send selected frames from this and the previous question. Say “Pause” to stop capture or “End conversation” to stop and review before clearing.")
        }
        .environment(\.locale,prefs.interfaceLanguage.locale)
    }
}

struct SignInButton: View {
    @EnvironmentObject private var account: Account
    var id: String?
    var consent = false
    var handler: (() -> Void)?
    var body: some View {
        Button {
            if let handler { handler() }
            else { Task { await account.authorize(existing: id, consent: consent) } }
        } label: {
            HStack(spacing:11) {
                if account.busy != nil { ProgressView().tint(.paper) }
                else { Image("ChatGPT").resizable().frame(width:20,height:20).accessibilityHidden(true) }
                Text(account.busy ?? "Continue with ChatGPT")
                    .font(.system(size:17,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }.foregroundStyle(Color.paper)
                .frame(maxWidth:.infinity).frame(minHeight:55)
                .background(Color.ink,in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("continueGPT")
        .buttonStyle(SoftPress())
        .disabled(account.busy != nil)
    }
}
