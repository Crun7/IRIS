import SwiftUI

/// Saved Live choices. Nothing here is a secret; keys live in the Keychain.
@MainActor
final class LiveSettings: ObservableObject {
    private let defaults = UserDefaults.standard
    @Published var source: VisionSource { didSet { defaults.set(source.rawValue, forKey: "live.source") } }
    @Published var mode: LivePlan.Mode { didSet { defaults.set(mode.rawValue, forKey: "live.mode") } }
    @Published var minutes: Int { didSet { defaults.set(minutes, forKey: "live.minutes") } }
    @Published var budgetCents: Int { didSet { defaults.set(budgetCents, forKey: "live.budget") } }
    @Published var chineseVoice: String { didSet { defaults.set(chineseVoice, forKey: "live.voice.zh") } }
    @Published var englishVoice: String { didSet { defaults.set(englishVoice, forKey: "live.voice.en") } }
    @Published var connector: LiveConnector?
    let installID: String

    init() {
        source = defaults.string(forKey: "live.source").flatMap(VisionSource.init(rawValue:)) ?? .glasses
        mode = defaults.string(forKey: "live.mode").flatMap(LivePlan.Mode.init(rawValue:)) ?? .talk
        minutes = defaults.object(forKey: "live.minutes") as? Int ?? 15
        budgetCents = defaults.object(forKey: "live.budget") as? Int ?? 100
        chineseVoice = defaults.string(forKey: "live.voice.zh") ?? LivePlan.defaultVoice(english: false)
        englishVoice = defaults.string(forKey: "live.voice.en") ?? LivePlan.defaultVoice(english: true)
        if let saved = defaults.string(forKey: "live.install") { installID = saved }
        else {
            installID = "iris-" + UUID().uuidString.lowercased()
            defaults.set(installID, forKey: "live.install")
        }
        connector = LiveConnector.load()
    }

    func plan(english: Bool, watchFor: String? = nil) -> LivePlan {
        var plan = LivePlan(english: english, video: source != .voice, voice: english ? englishVoice : chineseVoice)
        plan.mode = source == .voice ? .talk : mode
        plan.minutes = minutes
        plan.budgetCents = budgetCents
        plan.watchFor = watchFor
        plan.installID = installID
        return plan
    }
}

struct LiveView: View {
    @EnvironmentObject private var live: LiveCall
    @EnvironmentObject private var settings: LiveSettings
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var video: VisualInput
    @EnvironmentObject private var session: ConversationSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if live.phase == .idle { setup } else { inCall }
            }.padding(.horizontal, 24).padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.paper)
        .foregroundStyle(Color.ink)
        .buttonStyle(SoftPress())
        .interactiveDismissDisabled(live.phase != .idle)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Live").font(.display(40, relativeTo: .largeTitle)).tracking(-0.6)
                Spacer()
                if live.phase != .idle {
                    Text(clock).font(.body.monospacedDigit()).foregroundStyle(Color.subtleInk)
                }
            }
            Text("See what I see. GPT-Live hears and sees with you, in real time.")
                .font(.subheadline).foregroundStyle(Color.subtleInk).fixedSize(horizontal: false, vertical: true)
            Hairline(strong: true).padding(.top, 12)
        }.padding(.top, 8).padding(.bottom, 8)
    }

    private var clock: String {
        String(format: "%d:%02d · %@", live.elapsed / 60, live.elapsed % 60, live.meter.label)
    }

    // MARK: before the call

    @ViewBuilder private var setup: some View {
        if let notice = live.notice { Notice(text: notice).padding(.top, 6) }
        if let outcome = live.lastOutcome {
            Text(outcome).font(.footnote.monospacedDigit()).foregroundStyle(Color.subtleInk).padding(.top, 2)
        }
        row(String(iris: "See with")) {
            HStack(spacing: 18) {
                ForEach(VisionSource.allCases) { item in
                    PageTab(label: item.short, active: settings.source == item) { settings.source = item }
                        .accessibilityIdentifier("live-source-" + item.rawValue)
                }
            }
        }
        if settings.source != .voice {
            row(String(iris: "Style")) {
                HStack(spacing: 18) {
                    PageTab(label: String(iris: "Answer when asked"), active: settings.mode == .talk) { settings.mode = .talk }
                    PageTab(label: String(iris: "Speak up"), active: settings.mode == .watch) { settings.mode = .watch }
                }
            }
        }
        row(String(iris: "Limit")) {
            HStack(spacing: 18) {
                ForEach([5, 15, 30], id: \.self) { value in
                    PageTab(label: String(format: String(iris: "%d min"), value), active: settings.minutes == value) { settings.minutes = value }
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(costLine).font(.footnote.monospacedDigit())
            Text(privacyLine).font(.footnote).foregroundStyle(Color.subtleInk).fixedSize(horizontal: false, vertical: true)
        }.lineSpacing(3).panel(14)
        NavigationLink(value: Screen.liveSetup) {
            HStack {
                Text("Connection")
                Spacer()
                Text(settings.connector?.label ?? String(iris: "Set up")).foregroundStyle(settings.connector == nil ? Color.rust : Color.subtleInk)
                    .lineLimit(1)
                FineArrow()
            }.font(.subheadline).frame(minHeight: 48).contentShape(Rectangle())
        }.accessibilityIdentifier("liveConnection").overlay(alignment: .bottom) { Hairline() }
        Button {
            session.yieldToLive()
            live.start(settings.plan(english: prefs.english), source: settings.source, video: video, connector: settings.connector)
        } label: {
            ActionLabel(label: String(iris: "Start Live"))
        }
        .disabled(settings.connector == nil && live.exchange == nil)
        .padding(.top, 22)
        .accessibilityIdentifier("startLive")
        Text(settings.source == .glasses ?
             String(iris: "After it connects you can lock the phone and put it away. Say “end call” to finish.") :
             String(iris: "The phone camera stops when the screen locks; voice continues."))
            .font(.footnote).foregroundStyle(Color.subtleInk).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
    }

    private var costLine: String {
        let active = settings.source == .voice ? LivePlan.activeCents : LivePlan.activeCents + LivePlan.videoCents
        return String(format: String(iris: "Talking $%.2f/min · Standby $%.2f/min · Stops at $%.2f"),
                      active / 100, LivePlan.standbyCents / 100, Double(settings.budgetCents) / 100)
    }
    private var privacyLine: String {
        settings.source == .voice ?
            String(iris: "Only your voice streams to OpenAI, not stored. Nothing from your chats, location or Dot is sent.") :
            String(iris: "Your voice and the camera view stream to OpenAI, not stored. Nothing from your chats, location or Dot is sent. Ends when you say so, at the limit, or if the glasses stop.")
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).tracking(0.8).foregroundStyle(Color.subtleInk)
            content()
        }.panel(12)
    }

    // MARK: during the call

    @ViewBuilder private var inCall: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state).font(.display(28, relativeTo: .title)).accessibilityIdentifier("liveState")
            Text(detail).font(.footnote).foregroundStyle(Color.subtleInk).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 10)
        if let notice = live.notice { Notice(text: notice) }
        if live.plan?.video == true && live.source != .voice {
            LiveLens(maxFullHeight: 360).overlay(alignment: .bottomLeading) {
                if !live.videoOn {
                    Text("Camera off").font(.caption).padding(6).background(Color.paper.opacity(0.85))
                }
            }.padding(.vertical, 6)
        }
        transcriptView
        HStack(spacing: 22) {
            TextTool(title: live.muted ? String(iris: "Unmute") : String(iris: "Mute")) { live.toggleMute() }
                .accessibilityIdentifier("liveMute")
            if live.plan?.video == true {
                TextTool(title: live.videoOn ? String(iris: "Camera off") : String(iris: "Camera on")) { live.setCamera(!live.videoOn) }
                    .accessibilityIdentifier("liveCamera")
            }
            Spacer()
        }.disabled(live.phase != .active).padding(.top, 8)
        Button { live.end() } label: { ActionLabel(label: String(iris: "End call")) }
            .padding(.top, 10).accessibilityIdentifier("endLive")
            .disabled(live.phase == .ending)
        Text("The pause button on the lock screen stops the microphone and camera. Taking off the glasses also stops the video.")
            .font(.footnote).foregroundStyle(Color.subtleInk).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
    }

    private var state: String {
        switch live.phase {
        case .preparing: return String(iris: "Getting audio ready")
        case .camera: return String(iris: "Waiting for the camera")
        case .connecting: return live.reconnects > 0 ? String(iris: "Reconnecting") : String(iris: "Connecting")
        case .ending: return String(iris: "Ending")
        case .idle: return ""
        case .active:
            if live.paused { return String(iris: "Paused") }
            switch live.activity {
            case .standby: return String(iris: "Standing by")
            case .listening: return String(iris: "Listening")
            case .speaking: return String(iris: "Speaking")
            }
        }
    }
    private var detail: String {
        var parts: [String] = []
        if !live.route.isEmpty { parts.append(live.route) }
        if live.phase == .active {
            if live.activity == .standby { parts.append(String(iris: "Speak to wake Iris")) }
            if live.plan?.video == true {
                parts.append(live.cameraStale ? String(iris: "No fresh video") : live.videoOn ? String(iris: "Camera on") : String(iris: "Camera off"))
            }
        }
        if live.phase == .camera, !video.status.isEmpty { parts.append(video.status) }
        return parts.joined(separator: " · ")
    }

    private var transcriptView: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(live.transcript.lines.suffix(6)) { line in
                HStack(alignment: .top, spacing: 10) {
                    Text(line.wearer ? String(iris: "You") : "Iris").font(.caption).foregroundStyle(Color.subtleInk)
                        .frame(width: 34, alignment: .leading)
                    Text(line.text).font(line.wearer ? .subheadline : .body).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).panel(12)
    }
}

private extension VisionSource {
    var short: String {
        switch self { case .glasses: String(iris: "Glasses"); case .phone: String(iris: "Phone"); case .voice: String(iris: "Voice") }
    }
}

/// Connection, voice and budget. The API key never leaves this screen except
/// to the iPhone Keychain.
struct LiveSetup: View {
    @EnvironmentObject private var settings: LiveSettings
    @State private var useRelay = true
    @State private var relay = ""
    @State private var token = ""
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Picker("Connect through", selection: $useRelay) {
                    Text("My relay").tag(true)
                    Text("API key on iPhone").tag(false)
                }.pickerStyle(.segmented)
                if useRelay {
                    TextField(String(iris: "https://your-relay.example/session"), text: $relay)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField(String(iris: "Relay token"), text: $token)
                } else {
                    SecureField(String(iris: "OpenAI project key (sk-…)"), text: $key)
                }
                Button("Save") { save() }.accessibilityIdentifier("saveLiveConnection")
                if let problem { Text(problem).foregroundStyle(Color.rust).font(.footnote) }
            } footer: {
                Text(useRelay ?
                     String(iris: "Recommended. The relay (in the repo's relay folder) keeps your OpenAI key on your server and only exchanges the connection offer. Audio and video go straight from this iPhone to OpenAI.") :
                     String(iris: "For your own phone only. Use a restricted OpenAI project key with a monthly budget. Stored in this iPhone's Keychain, never synced or backed up."))
                    .font(.footnote)
            }.rowBackground()
            Section("Voice") {
                Picker("Chinese", selection: $settings.chineseVoice) {
                    ForEach(LivePlan.chineseVoices, id: \.self) { Text($0.capitalized).tag($0) }
                }
                Picker("English", selection: $settings.englishVoice) {
                    ForEach(LivePlan.englishVoices, id: \.self) { Text($0.capitalized).tag($0) }
                }
            }.rowBackground()
            Section {
                Picker("Stop each call at", selection: $settings.budgetCents) {
                    ForEach([50, 100, 200, 500], id: \.self) { Text(String(format: "$%.2f", Double($0) / 100)).tag($0) }
                }
            } footer: {
                Text("A local estimate from OpenAI's per-minute prices. Your OpenAI usage page is authoritative.").font(.footnote)
            }.rowBackground()
            if settings.connector != nil {
                Section {
                    Button("Remove saved connection", role: .destructive) {
                        LiveConnector.forget()
                        settings.connector = nil
                    }
                }.rowBackground()
            }
        }
        .paperList()
        .navigationTitle("Live connection")
        .onAppear {
            if case .direct = settings.connector { useRelay = false }
            if case .relay(let url, _) = settings.connector { relay = url.absoluteString }
        }
    }

    private func save() {
        problem = nil
        if useRelay {
            guard let url = LiveConnector.plausibleRelay(relay) else { problem = String(iris: "Enter an https relay address."); return }
            guard token.count >= 16 else { problem = String(iris: "The relay token should be at least 16 characters."); return }
            LiveConnector.save(relay: url, token: token)
        } else {
            guard LiveConnector.plausibleKey(key) else { problem = String(iris: "That doesn't look like an OpenAI key."); return }
            LiveConnector.save(key: key)
        }
        token = ""; key = ""
        settings.connector = LiveConnector.load()
    }
}
