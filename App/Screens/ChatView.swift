import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var call: ConversationSession
    @EnvironmentObject private var audio: VoiceIO
    @EnvironmentObject private var video: VisualInput
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var sight: LiveTools
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showingEnd = false

    var body: some View {
        GeometryReader { geo in
            let short = geo.size.height < 710
            let wide = geo.size.width > 630 && geo.size.height > 390 && !textSize.isAccessibilitySize
            let inset:CGFloat = wide ? 42 : (geo.size.width < 350 ? 20 : 28)
            VStack(alignment:.leading,spacing:0) {
                header
                BookRule()
                if wide {
                    HStack(alignment:.center,spacing:40) {
                        VStack(spacing:22) {
                            visual(height:geo.size.height*0.65)
                        }.frame(width:geo.size.width*0.41).frame(maxHeight:geo.size.height*0.66)
                        VStack(alignment:.leading,spacing:0) {
                            conversationHeading
                            ScrollView {
                                reading.frame(minHeight:max(150,geo.size.height-287),alignment:.center)
                            }.scrollBounceBehavior(.basedOnSize)
                            controls
                            footer
                        }
                    }.padding(.top,10)
                } else {
                    conversationHeading
                    ScrollView {
                        VStack(alignment:.leading,spacing:0) {
                            Spacer(minLength:showingView ? 8 : short ? 16 : 24)
                            if showingView {
                                visual(height:max(260,geo.size.height-241))
                            }
                            reading
                            Spacer(minLength:showingView ? 8 : short ? 18 : 30)
                        }.frame(minHeight:max(160,geo.size.height - (short ? 245 : 270)))
                    }.scrollBounceBehavior(.basedOnSize)
                    controls
                    footer
                }
            }.padding(.horizontal,inset).padding(.top,short ? 9 : 16).padding(.bottom,6)
        }
        .buttonStyle(SoftPress()).modifier(ChooseAudio())
        .onChange(of:call.confirmEnd,initial:true) { _,value in
            guard value else { return }
            showingEnd = true
            call.confirmEnd = false
        }
        .alert("End and clear this chat?",isPresented:$showingEnd) {
            if call.hasUnsavedTurns { Button("Save first") { Task { @MainActor in call.review() } } }
            Button("End and clear",role:.destructive) { Task { @MainActor in call.end() } }
            Button("Cancel",role:.cancel) {}
        } message: {
            if call.parked.isEmpty { Text("The mic and camera are off. Saved copies will stay on this iPhone.") }
            else { Text("Ending clears all temporary topics. Saved chats will stay on this iPhone.") }
        }
    }

    private var header: some View {
        HStack(spacing:9) {
            Button { call.showAgents() } label: {
                HStack(spacing:6) {
                    Image(systemName:"chevron.left").font(.footnote).accessibilityHidden(true)
                    Wordmark()
                }.frame(minHeight:44).contentShape(Rectangle())
            }.accessibilityLabel("Assistants").accessibilityIdentifier("agentHome")
            #if DEBUG && targetEnvironment(simulator)
            if account.chosen?.slug == "gpt-sim" {
                Text("Demo").font(.caption).foregroundStyle(Color.subtleInk)
            }
            #endif
            Spacer(minLength:2)
            WearTools()
            TextTool(title:String(iris:"Device")) { open(.glasses) }.accessibilityIdentifier("glasses")
            TextTool(title:String(iris:"Settings")) { open(.settings) }.accessibilityIdentifier("settings")
        }.padding(.bottom,10)
    }
    private func open(_ sheet:Screen) {
        call.reader.stop()
        if call.live || call.connecting || call.waiting { call.pause() }
        call.sheet = sheet
    }
    private var conversationHeading:some View {
        HStack(spacing:12) {
            Text(verbatim:"ChatGPT").font(.subheadline.weight(.semibold))
            Spacer(minLength:3)
            InputSelector()
        }.padding(.top,4)
    }

    private var showingView:Bool {
        call.source != .voice && (call.live || (call.connecting && video.running == .glasses))
    }
    @ViewBuilder private func visual(height:CGFloat) -> some View {
        if showingView { LiveLens(maxFullHeight:height) }
        else { CorrespondencePlate() }
    }
    private var reading: some View {
        VStack(alignment:.leading,spacing:showingView ? 10 : 19) {
            VStack(alignment:.leading,spacing:showingView ? 7 : 13) {
                if let saved = call.savedSession, !call.question.hasPrefix(saved.title) {
                    Text(saved.title).font(.footnote).foregroundStyle(Color.subtleInk).lineLimit(1)
                }
                if showingView && call.live {
                    if let job = sight.watch {
                        HStack {
                            Text(String(format:String(iris:"Looking for “%@”"),job.target))
                                .foregroundStyle(Color.rust).lineLimit(2)
                            Spacer()
                            Button("Stop looking") { call.perform(.stopFinding) }
                                .frame(minHeight:44).accessibilityIdentifier("stopLooking")
                        }.font(.footnote)
                    } else if let notice = sight.notice {
                        Text(notice).font(.footnote).foregroundStyle(Color.rust).accessibilityIdentifier("watchNotice")
                    } else {
                        HStack(spacing:8) {
                            Circle().fill(Color.rust).frame(width:5,height:5)
                            Text(title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                            if prefs.recentView {
                                Text("30 s").foregroundStyle(Color.rust).accessibilityLabel("Local recall on")
                            }
                            Text(audio.route).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength:0)
                            if let started = call.started {
                                Text(started,style:.timer).monospacedDigit().fixedSize()
                            }
                        }.font(.footnote).foregroundStyle(Color.subtleInk)
                    }
                } else if hasText {
                    if call.paused || call.live || call.waiting || !account.ready || call.connecting {
                        Text(title).font(.footnote).foregroundStyle(Color.subtleInk)
                    }
                } else {
                    Text(title).font(.display(35,relativeTo:.title)).tracking(-0.9)
                        .fixedSize(horizontal:false,vertical:true).accessibilityAddTraits(.isHeader)
                }
                if call.live && !showingView {
                    HStack(spacing:10) {
                        Circle().fill(Color.rust).frame(width:5,height:5)
                        Text(audio.route).lineLimit(1)
                        if !prefs.foregroundSpeech && prefs.pocket && call.source != .phone { Text("Continue when locked") }
                        Spacer(minLength:2)
                        if let started = call.started {
                            Text(started,style:.timer).monospacedDigit().fixedSize()
                        }
                    }.font(.footnote).foregroundStyle(Color.subtleInk)
                } else if video.standby {
                    HStack(spacing:10) {
                        Text("Ready · Mic and camera off").foregroundStyle(Color.subtleInk)
                        Spacer(minLength:1)
                        Button("Disconnect") { video.disconnectStandby() }
                            .accessibilityIdentifier("disconnectStandby").frame(minHeight:44)
                    }.font(.footnote)
                } else if !hasText && account.ready && !showingView && call.selectedQuote == nil {
                    Text(helper).font(.subheadline).lineSpacing(5)
                        .foregroundStyle(Color.subtleInk).fixedSize(horizontal:false,vertical:true)
                }
            }
            WearStatus()
            if let badge = call.sceneBadge { Text(badge).font(.caption).foregroundStyle(Color.subtleInk) }
            if hasText { transcript }
            if call.hasWalkingRoute {
                Button("Open walking route") { call.openWalkingRoute() }.foregroundStyle(Color.rust)
            }
            if let message = call.message ?? account.notice { Notice(text:message) }
        }.padding(.vertical,showingView ? 12 : 22).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var hasText: Bool { !call.partial.isEmpty || !call.response.isEmpty || !call.question.isEmpty }
    private var title: String {
        if audio.loadingRecognition { return String(iris:"Loading speech recognition…") }
        if audio.decoding { return String(iris:"Transcribing…") }
        if audio.preparingSerena { return String(iris:"Preparing Serena…") }
        if call.connecting { return video.running == .glasses && !video.hasView ? video.status : String(iris:"Connecting") }
        if !account.plan { return String(iris:"Plan access needed") }
        if account.chosen == nil { return account.busy == nil ? String(iris:"Connection incomplete") : String(iris:"Connecting") }
        if audio.speaking { return prefs.interrupt ? String(iris:"Speak to interrupt") : String(iris:"Answering") }
        if call.waiting { return call.response.isEmpty ? String(iris:"Thinking…") : String(iris:"Answering") }
        if call.live && call.source != .voice && !video.hasView { return video.status }
        if call.live && call.restoredTopic { return String(iris:"Previous topic · Text only") }
        if call.live { return String(iris:"Listening") }
        if call.paused { return String(iris:"Paused") }
        if hasText { return String(iris:"Text chat") }
        return String(iris:"Ready to talk?")
    }
    private var helper: String {
        if call.paused { return String(iris:"The mic and camera are off. Resume to pick up where you left off.") }
        switch call.source {
        case .voice: return String(iris:"Use your glasses or phone. Audio stays on this iPhone.")
        case .phone: return String(iris:"Share a frame from the rear camera when you ask.")
        case .glasses: return String(iris:"Share a frame from your glasses when you ask.")
        }
    }
    private var transcript: some View {
        VStack(alignment:.leading,spacing:showingView ? 9 : 16) {
            if !call.partial.isEmpty {
                Text(call.partial).font(.title3).lineSpacing(6).textSelection(.enabled)
                Text("Send after silence").foregroundStyle(Color.subtleInk).font(.caption)
            } else {
                HStack(alignment:.top,spacing:14) {
                    Text(String(format:"%02d",max(1,call.dialogue.transcript.count + (call.waiting || call.incomplete ? 1 : 0))))
                        .font(.system(.caption,design:.monospaced))
                        .padding(.top,3).accessibilityHidden(true)
                    Text(call.question).font(.subheadline).lineSpacing(4).textSelection(.enabled)
                }.foregroundStyle(Color.subtleInk)
                if call.typedTurn || call.incomplete {
                    HStack {
                        if call.typedTurn { Text("Typed · No image").foregroundStyle(Color.subtleInk) }
                        if call.incomplete && !call.awaitingImage { Text("Incomplete reply · Excluded from context").foregroundStyle(Color.rust) }
                    }.font(.footnote)
                }
                Hairline()
                if !call.response.isEmpty {
                    Text(call.response).font(showingView ? .body : .title3).lineSpacing(showingView ? 5 : 8)
                        .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing:0) {
            PendingQuote()
            if call.live || call.connecting { Hairline(strong:true) }
            HStack(spacing:12) {
                if call.live || call.connecting {
                    TextTool(title:String(iris:"Pause")) { call.pause() }.accessibilityIdentifier("pauseCall")
                    Spacer(minLength:0)
                    if audio.speaking || call.waiting || call.awaitingImage {
                        primary(String(iris:"Interrupt")) { call.interrupt() }
                    } else if !call.partial.isEmpty {
                        primary(String(iris:"Send now")) { call.commitVoice() }
                    } else {
                        LevelMeter(level:audio.level).frame(maxWidth:109)
                    }
                    Spacer(minLength:0)
                    Button("End") { call.requestEnd() }.font(.subheadline).foregroundStyle(Color.danger).frame(minWidth:44,minHeight:44)
                        .accessibilityIdentifier("endCall")
                } else if !account.ready {
                    primary(account.busy ?? String(iris:"Check ChatGPT")) { open(.accounts) }.disabled(account.busy != nil)
                } else {
                    if call.waiting {
                        primary(String(iris:"Stop reply")) { call.interrupt() }
                    } else {
                        primary(call.source == .glasses && video.retryGlasses ? String(iris:"Reconnect") : call.paused ? String(iris:"Resume") : call.hasSession ? String(iris:"Speak") : String(iris:"Talk to GPT")) { call.begin() }.accessibilityIdentifier("begin")
                    }
                    TextTool(title:call.source != .voice ? String(iris:"Text only") : String(iris:"Type")) { open(.composer) }.accessibilityIdentifier("type")
                    if call.hasSession {
                        TextTool(title:String(iris:"End")) { call.requestEnd() }.accessibilityIdentifier("end")
                    }
                }
            }.frame(minHeight:66)
            Hairline().padding(.top,8)
        }
    }
    private func primary(_ title:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            ActionLabel(label:title)
        }
    }
    private var footer: some View {
        HStack(spacing:12) {
            if account.signed {
                Button { call.review() } label: {
                    HStack(spacing:7) {
                        Text("Chats")
                        if call.hasUnsavedTurns {
                            Circle().fill(Color.rust).frame(width:4,height:4).accessibilityHidden(true)
                        }
                    }.frame(minWidth:44,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.accessibilityIdentifier("history").accessibilityHint(call.hasUnsavedTurns ? String(iris:"Unsaved changes") : String(iris:"View or restore chats on this iPhone"))
            }
            Spacer(minLength:1)
            TextTool(title:String(iris:"Ask Dot")) { call.openDot() }
                .accessibilityIdentifier("shareToDot").accessibilityLabel("Prepare a draft for your Dot")
            TextTool(title:prefs.dotConfigured ? prefs.callLabel : String(iris:"Set up calls"),icon:"arrow.up.right") {
                call.requestDotCall()
            }.disabled(call.openingDot).accessibilityIdentifier("openDot")
        }.font(.subheadline).foregroundStyle(Color.ink)
    }
}

struct LiveLens: View {
    @EnvironmentObject private var video: VisualInput
    @Environment(\.scenePhase) private var phase
    var maxFullHeight:CGFloat = 480
    @State private var full = false
    private var nativeAspect: CGFloat {
        let size = video.frameSize
        return size.width > 0 && size.height > 0 ? size.width/size.height : 9.0/16
    }
    var body: some View {
        ZStack {
            Color.vellum
            if !video.hasView {
                Text(video.status).font(.subheadline).foregroundStyle(Color.subtleInk)
            }
            if phase == .active, let feed = video.preview {
                CameraPreview(feed:feed,full:full).id(ObjectIdentifier(feed))
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel("Camera preview")
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("previewSurface")
            }
        }
        .aspectRatio(full ? nativeAspect : 4.0/3,contentMode:.fit)
        .frame(maxWidth:full ? maxFullHeight * nativeAspect : nil)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { if video.preview != nil { full.toggle() } }
        .overlay(alignment:.topTrailing) {
            if video.preview != nil {
                Button { full.toggle() } label: {
                    Text(full ? String(iris:"Wide") : String(iris:"Full")).font(.caption.weight(.medium)).foregroundStyle(Color.paper)
                        .padding(.horizontal,10).padding(.vertical,6)
                        .background(Color.ink.opacity(0.79),in:RoundedRectangle(cornerRadius:3))
                        .frame(minWidth:52,minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                 .accessibilityIdentifier("toggleFraming")
                 .accessibilityHint("Only the preview changes. Questions and shared photos use the full frame.")
                 .padding(.trailing,4)
            }
        }
        .frame(maxWidth:.infinity)
        .onChange(of:video.running) { _,_ in full = false }
    }
}
