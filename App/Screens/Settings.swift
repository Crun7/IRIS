import SwiftUI
import AVFAudio

struct SheetHost: View {
    let screen: Screen
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: ConversationSession
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var linkVideo: VisualInput
    @EnvironmentObject private var account: Account
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            Group {
                switch screen {
                case .liveCall: LiveView()
                case .liveSetup: LiveSetup()
                case .settings: SettingsScreen()
                case .sound: VoiceSettings()
                case .dialogue: DialogueSettings()
                case .privacy: PrivacySettings()
                case .accounts: AccountsScreen()
                case .glasses: GlassesScreen()
                case .history: SessionShelf()
                case .dot: DotHandoff()
                case .composer: Composer()
                case .diagnostics: Diagnostics()
                }
            }.toolbar { closeToolbar }
            .toolbarBackground(.hidden,for:.navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for:Screen.self) { value in
                Group {
                    switch value {
                    case .liveSetup: LiveSetup()
                    case .glasses: GlassesScreen()
                    case .diagnostics: Diagnostics(initial:.voice)
                    case .accounts: AccountsScreen()
                    case .dot: DotHandoff()
                    case .sound: VoiceSettings()
                    case .dialogue: DialogueSettings()
                    case .privacy: PrivacySettings()
                    default: EmptyView()
                    }
                }.toolbar { closeToolbar }
                    .navigationBarTitleDisplayMode(.inline)
            }
        }.tint(.ink)
        .environment(\.locale,prefs.interfaceLanguage.locale)
        .allowsHitTesting(linkVideo.link.prompt == nil)
        .accessibilityHidden(linkVideo.link.prompt != nil)
        .overlay { if linkVideo.link.prompt != nil { AwarePairing() } }
        .overlay {
            if phase != .active {
                ZStack { Color.paper.ignoresSafeArea(); Wordmark() }
            }
        }
        .presentationBackground(Color.paper)
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(14)
        .interactiveDismissDisabled(account.busy != nil || linkVideo.link.prompt != nil)
        // The keyboard can promote a medium sheet while a send tap is in
        // progress. Keep the editor and its action at a stable height.
        .presentationDetents([.large])
    }
    @ToolbarContentBuilder private var closeToolbar:some ToolbarContent {
        if #available(iOS 26,*) {
            ToolbarItem(placement:.topBarTrailing) { finish }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement:.topBarTrailing) { finish }
        }
    }
    private var finish:some View {
        Button("Done") { dismiss() }.buttonStyle(.plain).font(.subheadline)
            .foregroundStyle(Color.ink).frame(minWidth:44,minHeight:44).disabled(account.busy != nil)
            .accessibilityIdentifier("closeSheet")
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var video: VisualInput
    private var language:String {
        ["zh-CN":String(iris:"Mandarin"),"zh-HK":String(iris:"Cantonese"),"en-GB":String(iris:"English (UK)"),"en-US":String(iris:"English (US)")][prefs.language] ?? prefs.language
    }
    private var sound:String { (prefs.usesSerena ? "Serena" : String(iris:"iPhone")) + " · " + prefs.speed.label }
    private var device:String { video.standby ? String(iris:"Standby") : video.available ? String(iris:"Connected") : video.registered ? String(iris:"Authorized") : String(iris:"Connect and test") }
    private func item(_ mark:SettingMark, _ title:String, _ value:String, _ page:Screen, _ id:String) -> some View {
        NavigationLink(value:page) {
            HStack(spacing:12) {
                SettingDrawing(mark)
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:8) {
                        Text(title).fixedSize()
                        Spacer(minLength:4)
                        Text(value).font(.subheadline).foregroundStyle(Color.subtleInk).fixedSize()
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(title)
                        Text(value).font(.subheadline).foregroundStyle(Color.subtleInk)
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .fixedSize(horizontal:false,vertical:true)
                }
            }
            .padding(.vertical,9)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        }.accessibilityIdentifier(id)
    }
    var body: some View {
        List {
            InterfaceLanguageControl()
                .listRowBackground(Color.paper)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top:0,leading:20,bottom:5,trailing:20))
            Section {
                item(.sound,String(iris:"Voice & speed"),sound,.sound,"voiceSettings")
                item(.dialogue,String(iris:"Conversation"),language,.dialogue,"dialogueSettings")
                item(.glasses,String(iris:"Glasses"),device,.glasses,"glassesLink")
            }.rowBackground()
            Section {
                item(.account,"ChatGPT",account.plan ? (account.automatic ? String(iris:"Automatic") : String(iris:"Manual")) : account.signed ? String(iris:"Access needed") : String(iris:"Signed out"),.accounts,"accountLink")
                item(.dot,prefs.dotName,prefs.dotConfigured ? String(iris:"Quick call") : String(iris:"Set up calls"),.dot,"dotSettings")
                item(.place,String(iris:"Location & privacy"),prefs.locationMode.summary,.privacy,"dataSettings")
            } footer: {
                HStack {
                    Text("Iris")
                    Spacer()
                    Text((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—") + " · " + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"))
                }.font(.caption).foregroundStyle(Color.subtleInk).padding(.top,14)
            }.rowBackground()
        }
        .listSectionSpacing(18).paperList().navigationTitle("Settings")
    }
}

struct VoiceSettings: View {
    @EnvironmentObject private var prefs: Preferences
    var voices:[AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language == prefs.language }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }
    var body:some View {
        List {
            Section {
                if NativeSerena.showChoice && !prefs.english {
                    Picker("Speech engine",selection:$prefs.serena) {
                        Text("Serena").tag(true)
                        Text("System").tag(false)
                    }.accessibilityIdentifier("voiceEngine")
                }
                if !prefs.usesSerena {
                    Picker("System voice",selection:$prefs.voice) {
                        Text("Default").tag("")
                        ForEach(voices,id:\.identifier) { voice in
                            Text(voice.name + (voice.quality == .premium ? String(iris:" · Premium") : voice.quality == .enhanced ? String(iris:" · Enhanced") : "")).tag(voice.identifier)
                        }
                    }
                }
                VStack(alignment:.leading,spacing:12) {
                    Text("Playback speed")
                    Picker("Playback speed",selection:$prefs.speed) {
                        ForEach(SpeechPace.allCases,id:\.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("playbackSpeed")
                }.padding(.vertical,10)
                NavigationLink(value:Screen.diagnostics) { Text("Audio") }.accessibilityIdentifier("voiceTest")
            } footer: {
                if prefs.usesSerena { Text("Serena runs on this device and pauses when locked.") }
            }.rowBackground()
        }.paperList().navigationTitle("Voice & speed")
    }
}

struct DialogueSettings: View {
    @EnvironmentObject private var prefs:Preferences
    var body:some View {
        List {
            Section {
                InterfaceLanguageControl(compact:true)
                Picker("Conversation language",selection:$prefs.language) {
                    Text("Mandarin").tag("zh-CN")
                    Text("Cantonese").tag("zh-HK")
                    Text("English (UK)").tag("en-GB")
                    Text("English (US)").tag("en-US")
                }.accessibilityIdentifier("conversationLanguage").onChange(of:prefs.language) { _,_ in prefs.voice = "" }
                NavigationLink {
                    RecognitionSettings()
                } label: {
                    ViewThatFits(in:.horizontal) {
                        HStack {
                            Text("Speech recognition").fixedSize()
                            Spacer(minLength:6)
                            Text(prefs.recognition.label).font(.subheadline).foregroundStyle(Color.subtleInk).fixedSize()
                        }
                        VStack(alignment:.leading,spacing:4) {
                            Text("Speech recognition")
                            Text(prefs.recognition.label).font(.subheadline).foregroundStyle(Color.subtleInk)
                        }
                    }
                }.accessibilityIdentifier("recognitionSettings")
                Toggle("Brief replies",isOn:$prefs.concise)
                Toggle("Allow interruptions",isOn:$prefs.interrupt)
                VStack {
                    HStack { Text("Send after silence"); Spacer(); Text(String(format:String(iris:"%.2f s"),prefs.delay)).foregroundStyle(Color.subtleInk) }
                    Slider(value:$prefs.delay,in:0.55...2.05,step:0.1).accessibilityLabel("Send after silence")
                }.padding(.vertical,7)
                if !prefs.foregroundSpeech {
                    Toggle("Keep talking when locked",isOn:$prefs.pocket)
                    if prefs.pocket {
                        Text("Dictation and the glasses camera continue in the background. Iris pauses after three minutes of silence.").font(.footnote).foregroundStyle(Color.subtleInk)
                    }
                }
            }.rowBackground()
            Section {
                DisclosureGroup("Hands-free controls") {
                    Text("Ask Siri to “Start a chat with Iris”. Say “Interrupt”, “Pause” or “End conversation”. Say “Ask my Dot to…” to prepare a draft for review.")
                        .font(.subheadline).lineSpacing(4)
                }
                DisclosureGroup("Camera shortcuts") {
                    Toggle("Recall · 30 s on device",isOn:$prefs.recentView)
                        .accessibilityIdentifier("recallSetting")
                    Text("With a camera on, ask “What did I just see?” or “What was there five seconds ago?” Only explicit recall questions use the recent samples. Pausing or leaving clears them.")
                    Text("Say “Watch for Exit 7” to look for printed text on device for two minutes. Say “Stop looking” to cancel. Check the signs yourself.")
                }.font(.subheadline).lineSpacing(4)

            }.rowBackground()
        }.paperList().navigationTitle("Conversation")
    }
}

struct PrivacySettings: View {
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var call:ConversationSession
    private var locationHint:String {
        switch prefs.locationMode {
        case .off: return String(iris:"No location access. Questions about dates or times can still use local time.")
        case .automatic: return String(iris:"Share an approximate location with GPT for places, transport and wildlife. Apple Maps handles walking directions.")
        case .always: return String(iris:"While chatting in the foreground, share an approximate location with GPT on each question. Updates stop when paused or away. Say “Don’t use my location” in a question to skip that turn.")
        }
    }
    var body:some View {
        List {
            Section {
                Picker("Location",selection:$prefs.locationMode) {
                    ForEach(LocationMode.allCases,id:\.self) { mode in Text(mode.label).tag(mode) }
                }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("locationMode")
                    .onChange(of:prefs.locationMode) { _,mode in
                        if mode == .always { call.prepareLocationPermission() }
                    }
            } header: {
                Text("Location")
            } footer: {
                Text(locationHint).accessibilityIdentifier("locationHint")
            }.rowBackground()
            Section {
                DisclosureGroup("When is location used?") {
                    Text("Automatic uses your words, including short follow-ups like “What about this one?”. Iris withholds location for IDs, passwords and screenshots. Only explicit place and route queries use Apple Maps.")
                        .font(.subheadline).lineSpacing(4)
                }
                DisclosureGroup("What goes to GPT?") {
                    Text("Audio stays on your iPhone. Each question includes text and recent messages. Camera modes include one or two full frames and may include a previous frame from the same camera within 75 seconds. They can show more than the wide preview.")
                        .font(.subheadline).lineSpacing(4)
                }
                DisclosureGroup("What stays on my phone?") {
                    Text("Chats are temporary by default. Saved text is encrypted by account and may mention places. Iris doesn’t save audio, photos or walking routes. Credentials stay in Keychain.")
                        .font(.subheadline).lineSpacing(4)
                }
                Link("iPhone permissions ↗",destination:URL(string:UIApplication.openSettingsURLString)!)
                Link("ChatGPT plan access ↗",destination:URL(string:"https://developers.openai.com/siwc/token-sharing-open-source")!)
            }.rowBackground()
        }.paperList().navigationTitle("Location & privacy")
    }
}

struct Fact: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.body.weight(.medium))
            Text(detail).font(.subheadline).lineSpacing(4).foregroundStyle(Color.subtleInk).fixedSize(horizontal:false,vertical:true)
        }.padding(.vertical,10)
    }
}

struct AccountsScreen: View {
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var call: ConversationSession
    private enum Change {
        case leave(String)
        case login(String?)
        var signingOut: Bool { if case .leave = self { return true }; return false }
        func leavesCurrent(_ current: String?) -> Bool {
            switch self {
            case .leave(let id): return current == id
            case .login(let id): return id != current
            }
        }
    }
    @State private var pending: Change?
    @State private var confirmProbe = false
    private func request(_ action: Change) {
        if action.signingOut || (action.leavesCurrent(account.activeID) && call.hasUnsavedTurns) {
            pending = action
        } else { perform(action) }
    }
    private func perform(_ action: Change, saving: Bool = false) {
        if saving {
            do { try call.saveBeforeLeaving() }
            catch {
                account.notice = String(iris:"Couldn’t save. Account unchanged and chat retained. Unlock your phone or check storage.")
                return
            }
        }
        switch action {
        case .leave(let id): Task { await account.disconnect(id) }
        case .login(let id):
            let consent = id != nil && id == account.activeID && !account.plan
            Task { await account.authorize(existing:id,consent:consent) }
        }
    }
    var body: some View {
        List {
            Section {
                VStack(alignment:.leading, spacing:10) {
                    Text(account.plan ? String(iris:"Plan connected") : account.signed ? String(iris:"Access needed") : String(iris:"Connect ChatGPT"))
                        .font(.display(22,relativeTo:.title2)).foregroundStyle(Color.ink)
                    Text("Uses your plan. Previous ChatGPT chats stay separate.")
                        .foregroundStyle(Color.subtleInk).font(.subheadline).lineSpacing(3)
                    Link("Manage ChatGPT usage and access ↗",destination:PlanConfig.usage).font(.subheadline)
                }.padding(.vertical,7)
            }.rowBackground()
            if let notice = account.notice { Notice(text:notice).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:6,leading:22,bottom:6,trailing:22)) }
            if let busy = account.busy {
                HStack(spacing:12) { ProgressView(); Text(busy) }.rowBackground()
            }
            if account.plan {
                Section {
                    if let chosen = account.chosen {
                        Picker("Model",selection:Binding(get:{ account.automatic ? "" : chosen.id },set:{ value in
                            if value.isEmpty { account.changeChoice(nil) }
                            else if let model = account.models.first(where:{ $0.id == value }) { account.select(model) }
                        })) {
                            Text("Automatic for glasses").tag("")
                            ForEach(account.models) { model in Text(model.display_name).tag(model.id) }
                        }.accessibilityIdentifier("modelChoice")
                        let efforts = ModelChoice.options(for:chosen)
                        if !efforts.isEmpty {
                            Picker("Reasoning effort",selection:Binding(get:{account.selection?.effort ?? ""},set:{ value in
                                account.changeChoice(.init(model:chosen.id,effort:value.isEmpty ? nil : value))
                            })) {
                                Text("Model default").tag("")
                                ForEach(efforts,id:\.self) { value in Text(value).tag(value) }
                            }
                        }
                        Text(chosen.display_name + " · " + (account.selection?.effort ?? String(iris:"Model default")) +
                             (account.automatic ? (account.measured == account.selection ? String(iris:" · Measured here") : String(iris:" · Automatic")) : String(iris:" · Manual")))
                            .font(.footnote).foregroundStyle(Color.subtleInk)
                    }
                }.rowBackground().disabled(account.busy != nil)
                Section {
                    Button("Refresh models") { Task { await account.discover() } }
                    DisclosureGroup("Connection check") {
                    Button("Test vision · 1 request") { confirmProbe = true }.disabled(!account.ready)
                    if let result = account.connectionCheck { Text(result).font(.subheadline).foregroundStyle(Color.subtleInk) }
                    if let latency = call.latency {
                        HStack {
                            Text("Time to first text")
                            Spacer()
                            Text(String(format:String(iris:"%.1f s"),latency)).monospacedDigit().foregroundStyle(Color.subtleInk)
                        }.font(.subheadline)
                    }
                    if let seconds = call.firstSentence { Text(String(format:String(iris:"First sentence  %.2f s"),seconds)).font(.footnote) }
                    if let seconds = call.firstAudio { Text(String(format:String(iris:"First audio queued  %.2f s"),seconds)).font(.footnote) }
                    if call.speechStats.starts.count >= 3,
                       let median = call.speechStats.percentile(0.5), let tail = call.speechStats.percentile(0.9) {
                        Text(String(format:String(iris:"Est. speech end to playback · last %lld · median %.2f s · P90 %.2f s"),
                                    Int64(call.speechStats.starts.count),median,tail)).font(.footnote)
                    }
                    }
                }.rowBackground().disabled(account.busy != nil)
            }
            if !account.rows.isEmpty {
                Section("Accounts on this device") {
                    ForEach(account.rows) { row in
                        VStack(alignment:.leading,spacing:10) {
                            HStack {
                                Text(row.label).font(.subheadline).lineLimit(1)
                                Spacer()
                                if row.active { Text("Current").font(.footnote).foregroundStyle(Color.subtleInk) }
                            }
                            HStack {
                                Button(row.active ? (account.plan ? String(iris:"Sign in again") : String(iris:"Grant plan access")) : String(iris:"Sign in and switch")) {
                                    request(.login(row.id))
                                }
                                Spacer()
                                if row.hasSession {
                                    Button("Sign out",role:.destructive) { request(.leave(row.id)) }
                                        .accessibilityIdentifier("signOut")
                                }
                            }.font(.subheadline).buttonStyle(.borderless)
                        }.padding(.vertical,5)
                    }
                }.rowBackground().disabled(account.busy != nil)
            }
            Section {
                SignInButton(handler:{ request(.login(nil)) }).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:6,leading:22,bottom:6,trailing:22))
            } header: {
                if !account.rows.isEmpty { Text("Add account") }
            }
        }.paperList()
            .navigationTitle("ChatGPT account")
            .confirmationDialog(String(iris:"This sends an image of random digits to GPT."),isPresented:$confirmProbe,titleVisibility:.visible) {
                Button("Send test image") { Task { await account.checkPicture() } }
                Button("Cancel",role:.cancel) {}
            }
            .alert("Change account?",isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending = nil } }),presenting:pending) { action in
                if action.leavesCurrent(account.activeID) && call.hasUnsavedTurns {
                    Button(!call.parked.isEmpty ? String(iris:"Save all topics and continue") : call.savedSession == nil ? String(iris:"Save and continue") : String(iris:"Update and continue")) { perform(action,saving:true) }
                    Button("Discard changes and continue",role:.destructive) { perform(action) }
                } else {
                    Button("Sign out of ChatGPT",role:.destructive) { perform(action) }
                }
                Button("Cancel",role:.cancel) {}
            } message: { action in
                Text((action.leavesCurrent(account.activeID) && call.hasUnsavedTurns ? String(iris:"Changing accounts will clear unsaved text in this chat.") : "")
                     + (action.signingOut ? String(iris:"Signing out removes credentials, keeping your account entry and saved chats.") : String(iris:"Sign in to the original account to see saved chats.")))
            }
    }
}

struct GlassesScreen: View {
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var video: VisualInput
    private var buttonText: String {
        if video.enrollment.checkOnly { return String(iris:"Check access again") }
        if video.registering { return String(iris:"Waiting for authorization…") }
        return video.enrollment.problem == nil ? String(iris:"Authorize glasses") : String(iris:"Renew access")
    }
    private var usesWiFi: Bool {
        Bundle.main.object(forInfoDictionaryKey:"UISupportedExternalAccessoryProtocols") == nil
    }
    var body: some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:14) {
                    Text(!video.registered ? String(iris:"Connect Ray-Ban Meta") : video.available ? String(iris:"Glasses found") : String(iris:"Authorized · Looking for glasses"))
                        .font(.display(23,relativeTo:.title2))
                    if let hint = video.deviceHint {
                        Text(hint).font(.subheadline).foregroundStyle(Color.subtleInk).lineSpacing(4)
                    }
                }.padding(.vertical,8)
            }.rowBackground()
            if let error = video.setupError { Notice(text:error).rowBackground() }
            NavigationLink(value:Screen.diagnostics) { Text("Bluetooth audio test") }.rowBackground().accessibilityIdentifier("testAudio")
            if !video.registered {
                DisclosureGroup("First-time setup") {
                    Fact(title:String(iris:"01   Verify your identity"),detail:String(iris:"In Meta’s developer centre, go to Team → Verification. Check that your individual status is Verified."))
                    Fact(title:String(iris:"02   Link your Meta account"),detail:String(iris:"Under Team → Members, check Meta account. If unlinked, select Connect → Get link, then open it with the account paired to your glasses."))
                        .accessibilityIdentifier("pairingAccount")
                    Link("Meta Wearables Developer Center ↗",destination:URL(string:"https://wearables.developer.meta.com/")!).font(.subheadline)
                    Fact(title:String(iris:"03   Turn on Developer Mode"),detail:String(iris:"Put on your paired glasses. In Meta AI → Settings → App info, tap the version five times and enable Developer Mode. If Install appears under your glasses, tap it and wait for a DAT version."))
                        .accessibilityIdentifier("pairingMode")
                }.rowBackground().accessibilityIdentifier("setupSteps")
                VStack(alignment:.leading,spacing:10) {
                    Button { Task { await video.register() } } label: {
                        ActionLabel(label:buttonText,icon:"arrow.up.forward")
                    }.disabled(video.registering && !video.enrollment.checkOnly)
                        .accessibilityIdentifier("registerGlasses").buttonStyle(SoftPress())
                    if let issue = video.enrollment.problem {
                        Notice(text:issue).accessibilityIdentifier("glassesIssue")
                    }
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top:6,leading:22,bottom:6,trailing:22))
                DisclosureGroup("Can’t connect in Meta AI?") {
                    Fact(title:String(iris:"Check two things"),detail:String(iris:"Check that verification is complete and your Meta account says Connected. If Pending, accept the link from your glasses account. Then check for DAT in Meta AI’s app info."))
                    Text("If both are ready, note the exact error and the firmware and DAT versions. Keep the pairing. You can still use glasses audio with the phone camera.")
                        .font(.subheadline).foregroundStyle(Color.subtleInk).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
                    Link("Meta setup guide ↗",destination:URL(string:"https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/#enable-developer-mode-in-the-meta-ai-app")!)
                }.accessibilityIdentifier("glassesHelp").rowBackground()
            } else {
                Section {
                    NavigationLink { Diagnostics(initial:.glasses) } label: { Text("Test camera and audio") }
                    Toggle("Quick reconnect",isOn:$prefs.quickReturn)
                        .accessibilityIdentifier("quickReturn")
                        .onChange(of:prefs.quickReturn) { _,active in if !active { video.disconnectStandby() } }
                    if video.standby { Button("Disconnect standby") { video.disconnectStandby() } }
                } footer: {
                    if prefs.quickReturn { Text("Keep the connection for one minute after you pause or end. The mic and camera stop. Leaving Iris disconnects.") }
                }.rowBackground()
                if let metric = video.lastConnection {
                    HStack {
                        Text(metric.reused ? String(iris:"Reused · First frame") : String(iris:"New · First frame"))
                        Spacer()
                        Text(String(format:String(iris:"%.2f s"),metric.seconds)).monospacedDigit().foregroundStyle(Color.subtleInk)
                    }.rowBackground()
                }
                Section {
                    DisclosureGroup("Troubleshooting") {
                        Text(VisualInput.usesAware ? String(iris:"Wi-Fi Aware is preferred. Pair at the first prompt or switch to the glasses hotspot.") : usesWiFi ? String(iris:"Allow your iPhone to join the glasses network.") : String(iris:"Using Bluetooth for video."))
                            .font(.subheadline).foregroundStyle(Color.subtleInk)
                        Toggle("Pause camera during replies",isOn:$prefs.stopDuringReply)
                        Text("Enable only if audio cuts out while the glasses camera is on.").font(.footnote).foregroundStyle(Color.subtleInk)
                        Button("Update glasses apps") { Task { await video.update(false) } }
                        Button("Check for firmware updates") { Task { await video.update(true) } }
                    }
                }.rowBackground()
            }
        }.navigationTitle("Glasses").paperList()
            .onAppear { video.prepare() }
    }
}
