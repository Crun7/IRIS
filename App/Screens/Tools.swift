import SwiftUI

struct Diagnostics: View {
    @EnvironmentObject private var video: VisualInput
    @EnvironmentObject private var call: ConversationSession
    @EnvironmentObject private var audio: VoiceIO
    @EnvironmentObject private var prefs: Preferences
    @State private var mode = VisionSource.glasses
    @State private var dictation = false
    @EnvironmentObject private var library:RecognitionLibrary
    init(initial: VisionSource = .glasses,checkDictation:Bool = false) {
        _mode = State(initialValue:initial)
        _dictation = State(initialValue:checkDictation)
    }
    private var purpose:String {
        switch mode {
        case .glasses: return String(iris:"Check the glasses camera, microphone and speakers together.")
        case .phone: return String(iris:"Check the rear camera preview and your audio route.")
        case .voice: return String(iris:"Speak to check the level, then play a sample. The camera stays off.")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack(spacing:0) {
                    ForEach(VisionSource.allCases) { item in
                        if item != .glasses { Spacer(minLength:5) }
                        PageTab(label:item.title,active:mode == item) { mode = item }
                            .accessibilityIdentifier("testSource-" + item.rawValue)
                    }
                }.disabled(call.testing)
                if !call.testing {
                    let plate = Study.forSource(mode)
                    VStack(alignment:.leading,spacing:12) {
                        LineStudy(study:plate)
                            .frame(maxWidth:.infinity,maxHeight:dictation ? 124 : 172)
                        FigureLegend(study:plate)
                        Text(purpose).font(.subheadline).lineSpacing(3)
                            .foregroundStyle(Color.subtleInk).fixedSize(horizontal:false,vertical:true)
                            .accessibilityIdentifier("testPurpose")
                    }
                    Toggle("Test dictation too",isOn:$dictation)
                        .font(.subheadline).accessibilityIdentifier("testDictation")
                    if dictation {
                        Picker("Speech recognition",selection:$prefs.recognition) {
                            ForEach(prefs.recognitionLanguage.options.filter { library.installed.contains($0) },id:\.self) {
                                Text($0.label).tag($0)
                            }
                        }.pickerStyle(.menu).accessibilityIdentifier("testRecognition")
                        if prefs.recognition == .system {
                            DisclosureGroup("On-device dictation") { DictationAssets() }
                                .font(.footnote)
                        }
                    }
                }
                if mode != .voice && call.testing {
                    LiveLens().frame(maxWidth:540)
                    if let feed = video.preview {
                        TimelineView(.periodic(from:.now,by:1)) { _ in
                            HStack {
                                Text("Frames displayed · Last second")
                                Spacer()
                                Text(String(format:String(iris:"%lld fps"),Int64(feed.surface?.recentCount ?? 0))).monospacedDigit()
                            }.font(.caption).foregroundStyle(Color.subtleInk)
                        }
                        if video.frameSize != .zero {
                            HStack {
                                Text("Input size")
                                Spacer()
                                Text("\(Int(video.frameSize.width)) × \(Int(video.frameSize.height))")
                                    .monospacedDigit().accessibilityIdentifier("sensorSize")
                            }.font(.caption).foregroundStyle(Color.subtleInk)
                        }
                    }
                }
                VStack(alignment:.leading, spacing:17) {
                    if audio.active {
                        Fact(title:audio.hardwareInput,detail:String(iris:"Microphone"))
                        LevelMeter(level:audio.level)
                        Divider()
                        Fact(title:audio.route,detail:audio.isHeadset ? String(iris:"Bluetooth call audio") : String(iris:"Phone or system audio"))
                        if call.usesTestDictation {
                            Divider()
                            Text(audio.inputName).accessibilityIdentifier("activeRecognizer").font(.footnote).foregroundStyle(Color.subtleInk)
                            Fact(title:call.testWords.isEmpty ? String(iris:"Try saying “Hello, Iris”") : call.testWords,
                                 detail:String(iris:"Shown locally and cleared when the test ends."))
                        }
                    } else {
                        Text("Device checks stay on this iPhone. No GPT requests.")
                            .font(.footnote).foregroundStyle(Color.subtleInk)
                    }
                }.panel(19)
                if audio.loadingRecognition { Text("Loading speech recognition…").font(.footnote) }
                if prefs.usesSerena {
                    Text(audio.preparingSerena ? String(iris:"Verifying and loading Serena…") : String(iris:"02 Serena · On device · ") + prefs.speed.label)
                        .font(.subheadline).foregroundStyle(Color.subtleInk)
                }
                if let message = call.message { Notice(text:message) }
                if !call.testPhrase.isEmpty {
                    Text(String(format:String(iris:"Sample “%@”"),call.testPhrase)).font(.headline).foregroundStyle(Color.rust)
                }
                if call.testing && !call.connecting {
                    Button { call.testSound() } label: { ActionLabel(label:String(iris:"Play a sample phrase"),icon:"speaker.wave.2.fill") }
                        .disabled(audio.speaking || (mode != .voice && !video.hasView))
                        .opacity(audio.speaking || (mode != .voice && !video.hasView) ? 0.45 : 1)
                }
                if call.message != nil {
                    Link("Open iPhone Settings", destination: URL(string:UIApplication.openSettingsURLString)!)
                        .font(.subheadline).frame(maxWidth:.infinity)
                }
            }.padding(.horizontal,27).padding(.vertical,18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge:.bottom,spacing:0) {
            VStack(spacing:11) {
                Hairline()
                if !call.testing && mode == .glasses && !video.registered {
                    NavigationLink(value:Screen.glasses) { ActionLabel(label:String(iris:"Connect glasses first"),icon:"eyeglasses") }
                        .accessibilityIdentifier("connectTestGlasses")
                } else {
                    Button {
                        if call.testing { call.stopTesting() }
                        else { call.begin(test:true,testSource:mode,dictation:dictation) }
                    } label: {
                        ActionLabel(label:call.testing ? String(iris:"Stop test") : (mode == .glasses && video.retryGlasses ? String(iris:"Reconnect") : String(iris:"Start device test")),icon:call.testing ? "stop.fill" : "waveform",light:call.testing)
                    }.accessibilityIdentifier("beginTest")
                }
                Text("Stops when you leave or after 75 seconds.").font(.caption).foregroundStyle(Color.subtleInk)
                    .frame(maxWidth:.infinity)
            }.padding(.horizontal,27).padding(.bottom,9).background(Color.paper)
        }.buttonStyle(SoftPress()).navigationTitle("Device test").background(Color.paper)
            .modifier(ChooseAudio())
            .onDisappear { call.stopTesting() }
    }
}

struct Composer: View {
    @EnvironmentObject private var session: ConversationSession
    @EnvironmentObject private var account: Account
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            PendingQuote()
            TextField("Ask GPT something",text:$text,axis:.vertical)
                .focused($focused).lineLimit(3...6)
                .padding(.vertical,18).overlay(alignment:.bottom) { Hairline() }
                .accessibilityIdentifier("composerField")
            HStack {
                VStack(alignment:.leading, spacing:5) {
                    #if DEBUG && targetEnvironment(simulator)
                    if account.chosen?.slug == "gpt-sim" {
                        Text("Local sample reply · No GPT request")
                    } else { Text("Text only · Uses your plan") }
                    #else
                    Text("Text only · Uses your plan")
                    #endif
                    Link("Manage usage",destination:PlanConfig.usage)
                }.font(.caption).foregroundStyle(Color.subtleInk)
                Spacer()
                Button {
                    focused = false
                    session.typeQuestion(text)
                } label: {
                    HStack(spacing:9) { Text("Send"); FineArrow() }
                        .font(.body.weight(.medium)).foregroundStyle(Color.paper)
                        .frame(minWidth:96,minHeight:48)
                        .background(Color.ink,in:RoundedRectangle(cornerRadius:3))
                        .contentShape(Rectangle())
                }.buttonStyle(SoftPress()).accessibilityLabel("Send").accessibilityIdentifier("sendText")
                    .disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !account.ready)
                    .opacity(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? 0.4 : 1)
            }
            Spacer()
        }.padding(20).navigationTitle("Type a question")
            .onAppear { focused = true }
    }
}
