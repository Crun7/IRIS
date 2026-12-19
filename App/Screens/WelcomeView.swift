import SwiftUI

/// The same home works before and after sign-in. The Dot lives in ChatGPT.
/// Only the local conversation owns an Iris input source or a transcript.
struct AssistantHome:View {
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var account:Account
    @EnvironmentObject private var video:VisualInput
    @EnvironmentObject private var inbox:DotInbox
    @EnvironmentObject private var live:LiveCall
    @Environment(\.dynamicTypeSize) private var type
    private var returning:Bool { call.browsingAgents && call.hasSession }
    private var hasShortcut:Bool { prefs.dotConfigured && DotLink.run(prefs.dotShortcut) != nil }

    var body:some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 630 && geo.size.height > 390 && !type.isAccessibilitySize
            let short = geo.size.height < 680
            let inset:CGFloat = wide ? 38 : (geo.size.width < 350 ? 20 : 27)
            VStack(spacing:0) {
                header
                BookRule()
                if wide {
                    HStack(alignment:.center,spacing:42) {
                        VStack(alignment:.leading,spacing:19) {
                            CorrespondencePlate()
                            heading
                        }.frame(width:(geo.size.width-inset*2)*0.40)
                        ScrollView {
                            agents.frame(minHeight:max(280,geo.size.height-156))
                        }.scrollBounceBehavior(.basedOnSize)
                    }
                } else {
                    ScrollView {
                        VStack(alignment:.leading,spacing:0) {
                            if !type.isAccessibilitySize {
                                CorrespondencePlate()
                                    .frame(maxWidth:.infinity,maxHeight:short ? 115 : 171)
                                    .padding(.vertical,short ? 12 : 23)
                            }
                            heading.padding(.top,type.isAccessibilitySize ? 15 : 0)
                            agents
                        }.padding(.bottom,8)
                    }.scrollBounceBehavior(.basedOnSize)
                }
                Hairline()
                utilities
            }.padding(.horizontal,inset).padding(.top,short ? 8 : 15).padding(.bottom,6)
        }.foregroundStyle(Color.ink)
        .buttonStyle(SoftPress())
        .modifier(ChooseAudio())
    }

    private var header:some View {
        HStack(spacing:16) {
            Wordmark()
            #if DEBUG && targetEnvironment(simulator)
            if account.chosen?.slug == "gpt-sim" {
                Text("Demo").font(.caption).foregroundStyle(Color.subtleInk)
            }
            #endif
            Spacer(minLength:0)
            if account.signed {
                Button { call.review() } label: {
                    HStack(spacing:5) {
                        Text("Chats")
                        if call.hasUnsavedTurns { Circle().fill(Color.rust).frame(width:4,height:4) }
                    }.frame(minHeight:44)
                }.accessibilityIdentifier("history")
            }
            TextTool(title:String(iris:"Settings")) { call.sheet = .settings }
                .accessibilityIdentifier(account.signed ? "settings" : "privacy")
        }.font(.subheadline).padding(.bottom,7).disabled(account.busy != nil)
    }

    private var heading:some View {
        HStack(spacing:12) {
            Text("Assistants").font(.subheadline).tracking(0.8).foregroundStyle(Color.subtleInk)
                .accessibilityAddTraits(.isHeader)
            Hairline()
        }.padding(.bottom,6)
    }

    @ViewBuilder private var agents:some View {
        VStack(alignment:.leading,spacing:0) {
            if let problem = call.message ?? account.notice { Notice(text:problem) }
            dot
            Hairline()
            gpt
            Hairline()
            liveEntry
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private var dot:some View {
        VStack(alignment:.leading,spacing:4) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) {
                    agentName(prefs.dotName).fixedSize()
                    Spacer(minLength:4)
                    callButton.fixedSize()
                }
                VStack(alignment:.leading,spacing:2) { agentName(prefs.dotName); callButton }
            }
            HStack(spacing:24) {
                TextTool(title:String(iris:"New task")) { call.newDotTask() }
                    .accessibilityIdentifier("shareToDot")
                HStack(spacing:6) {
                    if inbox.readyNotice { Circle().fill(Color.rust).frame(width:5,height:5) }
                    TextTool(title:inbox.readyNotice ? String(iris:"New reply") : String(iris:"Replies")) {
                        call.openReplies()
                    }.accessibilityIdentifier("openReplies")
                }
            }.foregroundStyle(Color.subtleInk)
        }
        .padding(.vertical,14)
        .disabled(call.openingDot || account.busy != nil)
    }

    /// Live is separate from the ChatGPT plan: it uses the GPT-Live API.
    private var liveEntry:some View {
        Button {
            call.reader.stop()
            call.sheet = .liveCall
        } label: {
            HStack(alignment:.firstTextBaseline,spacing:10) {
                agentName("Live").fixedSize()
                Spacer(minLength:4)
                Text(live.phase != .idle ? String(iris:"In call") : String(iris:"See and talk"))
                    .font(.subheadline).foregroundStyle(live.phase != .idle ? Color.rust : Color.subtleInk)
                    .lineLimit(1).minimumScaleFactor(0.8)
                FineArrow().accessibilityHidden(true)
            }.padding(.vertical,14).contentShape(Rectangle())
        }
        .disabled(call.connecting || call.waiting || call.openingDot || account.busy != nil)
        .accessibilityIdentifier("openLive")
    }

    private var callButton:some View {
        Button {
            call.requestDotCall()
        } label: {
            HStack(spacing:8) {
                Text(hasShortcut ? String(iris:"Call") : String(iris:"Set up calls"))
                    .font(.body.weight(.medium))
                FineArrow(up:hasShortcut).accessibilityHidden(true)
            }.frame(minHeight:44).contentShape(Rectangle())
        }
        .accessibilityLabel(hasShortcut ? prefs.callLabel : String(iris:"Set up calls"))
        .accessibilityIdentifier("openDot")
    }

    private func agentName(_ value:String) -> some View {
        Text(verbatim:value).font(.display(32,relativeTo:.title))
            .tracking(-0.55).fixedSize(horizontal:false,vertical:true)
            .accessibilityAddTraits(.isHeader)
    }

    private var gpt:some View {
        VStack(alignment:.leading,spacing:12) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) {
                    agentName("ChatGPT").fixedSize()
                    Spacer(minLength:0)
                    if account.signed { InputSelector().fixedSize() }
                }
                VStack(alignment:.leading,spacing:2) {
                    agentName("ChatGPT")
                    if account.signed { InputSelector() }
                }
            }
            if account.signed {
                if returning {
                    Button { call.showConversation() } label: {
                        HStack(spacing:8) {
                            Text("Back to chat").font(.subheadline)
                            FineArrow().accessibilityHidden(true)
                        }.frame(minHeight:44)
                    }.accessibilityIdentifier("returnToChat")
                }
                if video.standby {
                    HStack(spacing:8) {
                        Text("Ready · Mic and camera off").foregroundStyle(Color.subtleInk)
                        Spacer(minLength:0)
                        Button("Disconnect") { video.disconnectStandby() }
                            .frame(minHeight:44).accessibilityIdentifier("disconnectStandby")
                    }.font(.footnote)
                }
                PendingQuote()
                if account.ready {
                    HStack(spacing:18) {
                        Button { call.begin() } label: {
                            ActionLabel(label:beginLabel)
                        }.accessibilityIdentifier("begin")
                        TextTool(title:String(iris:"Type")) { call.sheet = .composer }
                            .accessibilityIdentifier("type")
                    }
                } else {
                    Button { call.sheet = .accounts } label: {
                        ActionLabel(label:account.busy ?? String(iris:"Check ChatGPT"))
                    }.disabled(account.busy != nil)
                }
            } else {
                if call.hasLockedConversation {
                    Text("Sign back in to restore the interrupted chat. Switching accounts or closing Iris clears it from memory.")
                        .font(.footnote).foregroundStyle(Color.subtleInk)
                    Button("Discard this chat",role:.destructive) { call.discardLocked() }.font(.footnote)
                }
                SignInButton(id:account.lastID)
                if !account.rows.isEmpty {
                    TextTool(title:String(iris:"Switch account")) { call.sheet = .accounts }
                        .disabled(account.busy != nil)
                } else {
                    Text("Uses your ChatGPT plan").font(.footnote).foregroundStyle(Color.subtleInk)
                }
            }
        }.padding(.vertical,17)
    }
    private var beginLabel:String {
        if call.source == .glasses && video.retryGlasses { return String(iris:"Reconnect") }
        if returning { return String(iris:"Resume") }
        switch call.source {
        case .glasses: return String(iris:"Talk with glasses")
        case .phone: return String(iris:"Talk with camera")
        case .voice: return String(iris:"Start talking")
        }
    }

    private var utilities:some View {
        HStack(spacing:13) {
            TextTool(title:String(iris:"Device test")) { call.sheet = .diagnostics }
                .accessibilityIdentifier("testAudio")
            Spacer(minLength:3)
            if !call.hasSession {
                TextTool(title:String(iris:"Try the demo"),icon:"arrow.right") { call.demo() }
                    .accessibilityIdentifier("demo")
            } else {
                TextTool(title:String(iris:"Device")) { call.sheet = .glasses }
                    .accessibilityIdentifier("glasses")
            }
        }.disabled(account.busy != nil).padding(.top,4)
    }
}

struct CorrespondencePlate:View {
    var body:some View {
        Canvas { context,size in
            let unit = min(size.width/360,size.height/144)
            guard unit > 0 else { return }
            context.withCGContext { pen in
                pen.saveGState()
                pen.translateBy(x:(size.width-360*unit)/2,y:(size.height-144*unit)/2)
                pen.scaleBy(x:unit,y:unit)
                OpticalDrawing(pen:pen).correspondence()
                pen.restoreGState()
            }
        }.aspectRatio(360.0/144,contentMode:.fit).accessibilityHidden(true)
    }
}

/// The three sources belong to the Iris ChatGPT conversation only.
struct InputSelector:View {
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var video:VisualInput
    var body:some View {
        Menu {
            ForEach(VisionSource.allCases) { mode in
                Button {
                    if mode == .glasses && call.source == mode && !video.registered {
                        call.sheet = .glasses
                    } else { call.select(mode) }
                } label: {
                    if mode == call.source {
                        Label(mode.title,systemImage:"checkmark")
                    } else { Text(mode.title) }
                }.accessibilityIdentifier("source-"+mode.rawValue)
            }
        } label: {
            HStack(spacing:7) {
                SettingDrawing(call.source == .glasses ? .glasses : call.source == .phone ? .phone : .sound)
                Text(call.source.title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.82)
                Image(systemName:"chevron.down").font(.caption2).accessibilityHidden(true)
            }.frame(minHeight:44).contentShape(Rectangle()).foregroundStyle(Color.ink)
        }
        .menuOrder(.fixed)
        .disabled(call.connecting || call.testing || call.waiting)
        .accessibilityLabel("Conversation input")
        .accessibilityValue(call.source.title)
        .accessibilityIdentifier("inputSelector")
    }
}
