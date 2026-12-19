import SwiftUI
import UIKit

struct DotHandoff: View {
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var account:Account
    @EnvironmentObject private var video:VisualInput
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var prefs:Preferences
    @State private var shortcut = ""
    @State private var saved = false
    private var configured:Bool { prefs.dotConfigured && DotLink.run(prefs.dotShortcut) != nil }
    @EnvironmentObject private var inbox:DotInbox
    private enum Tab { case call,draft,replies }
    @State private var tab = Tab.call
    private var sharing:Bool { tab == .draft }
    @State private var expanding = false
    @State private var draft = ""
    @State private var context = ""
    @State private var sourceLabel = ""
    @State private var editedContexts = [String:String]()
    @State private var selection = "current"
    @State private var photo = false
    @State private var showFullImage = false
    @State private var error: String?
    @State private var share: ShareParcel?
    @State private var started = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:20) {
                PageTab(label:String(iris:"Call"),active:tab == .call) {
                    editing = false
                    call.stopDotCamera()
                    photo = false
                    tab = .call
                }.accessibilityIdentifier("dotVoiceTab")
                PageTab(label:String(iris:"Draft"),active:sharing) {
                    editing = false
                    if sourceLabel.isEmpty { selection = "none" }
                    tab = .draft
                }.accessibilityIdentifier("dotShareTab")
                PageTab(label:String(iris:"Replies"),active:tab == .replies) {
                    editing = false
                    call.stopDotCamera()
                    photo = false
                    tab = .replies
                }.accessibilityIdentifier("dotReplyTab")
                Spacer(minLength:0)
                if call.dotCamera != nil {
                    Text("Preview only").font(.caption).foregroundStyle(Color.rust)
                } else if tab != .replies && inbox.readyNotice {
                    Circle().fill(Color.rust).frame(width:6,height:6).accessibilityLabel("Reply available")
                }
            }.padding(.horizontal,27).padding(.top,12)
            ScrollView {
                VStack(alignment:.leading,spacing:sharing ? 13 : 21) {
                    switch tab {
                    case .call: connection
                    case .draft: editor
                    case .replies: DotReplies()
                    }
                }.padding(.horizontal,27).padding(.top,sharing ? 17 : 28).padding(.bottom,18)
            }.scrollDismissesKeyboard(.interactively).scrollBounceBehavior(.basedOnSize)
        }
        .navigationTitle(prefs.dotName).background(Color.paper)
        .onAppear {
            guard !started else { return }
            shortcut = prefs.dotShortcut
            tab = call.wantsDotReplies ? .replies : call.wantsDotShare ? .draft : .call
            if sharing && account.signed && call.prefillDotTurn {
                draft = call.dotTask
                context = call.dotDraft
                sourceLabel = context.isEmpty ? String(iris:"No context") : String(iris:"Latest turn")
            }
            if sourceLabel.isEmpty { selection = "none" }
            started = true
        }
        .onChange(of:account.signedScope) { _,_ in
            draft = ""
            context = ""
            editedContexts.removeAll()
            sourceLabel = ""
            photo = false
            share = nil
            call.discardHandoff()
        }
        .onChange(of:shortcut) { _,_ in saved = false }
        .onDisappear {
            call.stopDotCamera()
            if share == nil { call.discardHandoff() }
        }
        .sheet(item:$share) { item in ActivityShare(items:item.items) }
    }

    @ViewBuilder private var connection: some View {
        if configured && !expanding {
            Text("Quick call").font(.display(29,relativeTo:.title))
            Text("ChatGPT · " + prefs.dotShortcut).font(.subheadline).foregroundStyle(Color.subtleInk)
            Button { call.requestDotCall() } label: {
                ActionLabel(label:prefs.callLabel,icon:"arrow.up.right")
            }.buttonStyle(SoftPress()).disabled(call.openingDot).accessibilityIdentifier("dotCall")
            Toggle(commandLabel,isOn:$prefs.voiceDot)
                .tint(Color.ink).accessibilityIdentifier("voiceDot")
            if prefs.voiceDot {
                Text("Only while Iris is listening in the foreground. No chat or photos are included.")
                    .font(.footnote).foregroundStyle(Color.subtleInk)
            }
            Text("Your ChatGPT shortcut determines which Dot you call.")
                .font(.footnote).foregroundStyle(Color.subtleInk)
            Button("Change shortcut") { expanding = true }
                .font(.subheadline).frame(minHeight:44)
            if saved { Text("Saved without calling.").foregroundStyle(Color.subtleInk).font(.footnote) }
        } else {
            Text(configured ? String(iris:"Change call shortcut") : String(iris:"Set up once")).font(.display(27,relativeTo:.title))
            if !expanding || !configured {
                VStack(alignment:.leading,spacing:13) {
                    step("01",String(iris:"In Shortcuts, add ChatGPT’s Open your dot or Call dot action."))
                    step("02",String(iris:"Choose your Dot and Call mode if prompted."))
                    step("03",String(iris:"Name it “Call Dot”, save and return."))
                }
                Button {
                    openURL(URL(string:"shortcuts://create-shortcut")!) { ok in
                        if !ok { error = String(iris:"Install Apple Shortcuts first.") }
                    }
                } label: { ActionLabel(label:String(iris:"Create shortcut"),icon:"arrow.up.right") }
                .buttonStyle(SoftPress()).accessibilityIdentifier("createShortcut")
            }
            if !expanding {
                Button("I have a shortcut") { expanding = true }.frame(minHeight:44)
                    .accessibilityIdentifier("dotCall")
            }
            if expanding {
                TextField("Shortcut name",text:$shortcut)
                    .autocorrectionDisabled().focused($editing).padding(.vertical,9)
                    .overlay(alignment:.bottom) { Hairline() }.accessibilityIdentifier("shortcutName")
            }
            Button {
                guard DotLink.run(shortcut) != nil else { return }
                let label = shortcut.trimmingCharacters(in:.whitespacesAndNewlines)
                if prefs.dotShortcut != label { prefs.voiceDot = false }
                prefs.dotShortcut = label
                prefs.dotConfigured = true
                saved = true
                editing = false
                error = nil
                call.dotSetupSaved()
                expanding = false
            } label: {
                Text(expanding ? String(iris:"Save name") : String(iris:"I’ve made “Call Dot”"))
                    .font(.body.weight(.semibold)).frame(minHeight:44)
            }.disabled(DotLink.run(shortcut) == nil).accessibilityIdentifier("saveDot")
            Text("Saving won’t place a call. Use only your own call shortcut.")
                .font(.footnote).foregroundStyle(Color.subtleInk)
            if configured {
                Button("Cancel changes") {
                    shortcut = prefs.dotShortcut
                    expanding = false
                }.frame(minHeight:44)
            }
        }
        if let issue = error ?? call.dotError { Notice(text:issue) }
    }
    private var commandLabel:String {
        if prefs.english { return String(iris:"Say “Call my Dot” to call") }
        return String(format:String(iris:"Say “%@” to call"),"呼叫" + prefs.dotName)
    }

    private func step(_ n:String,_ line:String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:14) {
            Text(n).font(.caption.monospacedDigit()).foregroundStyle(Color.rust)
            Text(line).font(.subheadline).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }
    }

    // Only explicit selection brings more than the current turn into a
    // draft. Keep the instruction and edits independent of the reference.
    private func choose(_ key:String, _ label:String, text:String) {
        editedContexts[selection] = context
        context = editedContexts[key] ?? text
        selection = key
        sourceLabel = label
        photo = false
        showFullImage = false
        editing = false
    }

    private var message:String {
        DotLink.message(task:draft,context:context,english:prefs.english)
    }

    @ViewBuilder private var references:some View {
        if account.signed && !call.dotDraft.isEmpty {
            HStack {
                Menu {
                    Button("No context") { choose("none",String(iris:"No context"),text:"") }
                    Button("Latest turn") { choose("current",String(iris:"Latest turn"),text:call.dotDraft) }
                    if call.dotIsCurrentTurn && call.dialogue.turns.count > 1 {
                        Button("Up to 3 turns") {
                            let recent = call.dialogue.turns.suffix(3).map {
                                DotLink.draft(for:$0,english:prefs.english)
                            }.joined(separator:"\n\n")
                            choose("recent",String(iris:"Up to 3 turns"),text:recent)
                        }
                    }
                    if !call.dotIsCurrentTurn || call.dialogue.turns.count > 1 {
                        ForEach(call.dialogue.turns.reversed()) { turn in
                            Button(String(turn.question.prefix(42))) {
                                choose(turn.id.uuidString,String(iris:"Selected turn"),text:DotLink.draft(for:turn,english:prefs.english))
                            }
                        }
                    }
                } label: {
                    HStack(spacing:6) {
                        Text(sourceLabel.isEmpty ? String(iris:"No context") : sourceLabel)
                        Image(systemName:"chevron.down").font(.caption2)
                    }.font(.subheadline).frame(minHeight:44)
                }.accessibilityIdentifier("dotContext")
                Spacer()
                if !context.isEmpty {
                    Button("Remove") { choose("none",String(iris:"No context"),text:"") }
                        .font(.footnote).frame(minHeight:44).accessibilityIdentifier("removeContext")
                }
            }
            if selection != "none" && !sourceLabel.isEmpty {
                TextField("Conversation excerpt",text:$context,axis:.vertical)
                    .lineLimit(1...).focused($editing).font(.subheadline).lineSpacing(4)
                    .foregroundStyle(Color.subtleInk).accessibilityIdentifier("dotQuote")
            }
        }
    }

    @ViewBuilder private var editor: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("What should Dot do?").font(.display(25,relativeTo:.title))
                .fixedSize(horizontal:false,vertical:true)
            TextField("Add a task or share the excerpt",text:$draft,axis:.vertical)
                .focused($editing).lineLimit(2...).font(.body).lineSpacing(5)
                .padding(.vertical,5).accessibilityIdentifier("dotDraft")
            Hairline()
            references
        }
        camera
        if call.dotCamera == nil {
            VStack(alignment:.leading,spacing:10) {
                Button {
                    editing = false
                    var items: [Any] = []
                    if !message.isEmpty { items.append(message) }
                    if photo, let image = call.handoffImage { items.append(image) }
                    if !items.isEmpty { share = ShareParcel(items:items) }
                } label: { ActionLabel(label:String(iris:"Open share sheet"),icon:"arrow.up.right") }
                    .buttonStyle(SoftPress()).disabled(!canShare).accessibilityIdentifier("shareDot")
                BridgeAction(text:message,withPhoto:photo) { tab = .replies }
                Text("Choose your Dot and confirm before sending.")
                    .font(.footnote).foregroundStyle(Color.subtleInk).lineSpacing(3)
                    .accessibilityIdentifier("dotReviewHint")
            }
        }
    }

    @ViewBuilder private var camera: some View {
        if call.dotCamera != nil {
            LiveLens().frame(maxWidth:540)
            HStack {
                TextTool(title:String(iris:"Stop preview")) { call.stopDotCamera() }
                Spacer()
                TextTool(title:String(iris:"Use this frame"),icon:"arrow.right") { _ = call.takeDotPicture(); photo = false }
                    .disabled(!video.hasView).opacity(video.hasView ? 1 : 0.4)
                    .accessibilityIdentifier("takeDotPicture")
            }
            Text("Local preview stops after 45 seconds. Nothing is saved to Photos.").font(.caption).foregroundStyle(Color.subtleInk)
        } else if let image = call.handoffImage {
            VStack(alignment:.leading,spacing:8) {
                HStack(alignment:.center,spacing:16) {
                    Button { showFullImage.toggle() } label: {
                        Image(uiImage:image).resizable().scaledToFit().frame(width:55,height:80)
                    }.accessibilityLabel("Preview photo").accessibilityIdentifier("dotPreview")
                    VStack(alignment:.leading,spacing:0) {
                        Toggle("Include this photo",isOn:$photo).accessibilityIdentifier("dotPhoto")
                            .tint(Color.ink).font(.subheadline)
                        Button("Remove photo") {
                            photo = false
                            showFullImage = false
                            call.removeHandoffImage()
                        }.font(.footnote).foregroundStyle(Color.subtleInk).frame(minHeight:44)
                    }
                }
                if showFullImage {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:390)
                        .accessibilityLabel("Optional photo").accessibilityIdentifier("dotFullPhoto")
                        .onTapGesture { showFullImage = false }
                }
            }
        } else {
            HStack(spacing:22) {
                ForEach([VisionSource.glasses,.phone]) { mode in
                    TextTool(title:mode == .glasses ? (video.retryGlasses ? String(iris:"Reconnect") : String(iris:"Use glasses")) : String(iris:"Use phone"),icon:"arrow.up.right") {
                        editing = false
                        photo = false
                        call.beginDotCamera(mode)
                    }.accessibilityIdentifier("dotCamera-" + mode.rawValue)
                }
            }
        }
        if let error = call.dotError {
            Notice(text:error)
            if !video.registered {
                NavigationLink(value:Screen.glasses) { Text("Connect glasses camera") }.font(.subheadline).frame(minHeight:44)
            }
        }
    }
    private var canShare: Bool {
        call.dotCamera == nil && (!message.isEmpty || (photo && call.handoffImage != nil))
    }

}

struct ShareParcel: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityShare: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems:items,applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}
