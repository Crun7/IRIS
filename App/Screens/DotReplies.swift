import SwiftUI

struct DotReplies:View {
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var account:Account
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var reader:LocalReader
    @EnvironmentObject private var inbox:DotInbox
    @State private var entry = ""
    @State private var clearing = false
    @State private var retrying = false
    @FocusState private var editing:Bool

    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            if let status = inbox.status {
                Text(status).font(.display(24,relativeTo:.title2))
                    .accessibilityIdentifier("bridgeStatus")
                if let topic = inbox.taskSummary {
                    Text(topic).lineLimit(3).font(.subheadline).foregroundStyle(Color.subtleInk)
                }
                if case .progress(let update) = inbox.phase {
                    Text(update).font(.body).lineSpacing(4).textSelection(.enabled)
                }
                if !inbox.isFinal {
                    HStack {
                        if inbox.running {
                            ProgressView().tint(Color.ink)
                            Button("Stop checking") { inbox.pause() }.frame(minHeight:44)
                        } else if inbox.knownRequest {
                            Button("Check for a reply") { inbox.refresh() }.frame(minHeight:44)
                        } else {
                            Button("Review retry") { retrying = true }.frame(minHeight:44)
                        }
                    }
                    Text("Checks run for about a minute in the foreground. Stopping checks does not cancel the task.")
                        .font(.footnote).foregroundStyle(Color.subtleInk)
                }
            }
            if !inbox.reply.isEmpty {
                if !inbox.hasTask { Text("Text you brought in").font(.display(25,relativeTo:.title2)) }
                Text(inbox.reply).font(.body).lineSpacing(5).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("replyText")
                Hairline()
                if reader.reading {
                    Button { reader.stop() } label: { ActionLabel(label:String(iris:"Stop reading")) }
                        .accessibilityIdentifier("stopReading")
                } else if reader.needsSpeakerConsent {
                    Text("No headphones detected. Connect them or play this text out loud.")
                        .font(.footnote).foregroundStyle(Color.rust)
                    Button { reader.read(inbox.reply,prefs:prefs,allowSpeaker:true) } label: {
                        ActionLabel(label:String(iris:"Play on iPhone speaker"))
                    }.accessibilityIdentifier("readOnPhone")
                } else {
                    Button { reader.read(inbox.reply,prefs:prefs) } label: {
                        ActionLabel(label:String(iris:"Read through headphones"))
                    }.accessibilityIdentifier("readReply")
                }
                if let issue = reader.issue { Notice(text:issue) }
                if account.ready && inbox.reply.count <= 8000 {
                    Button("Attach to my next GPT question") { call.attachReply() }
                        .font(.subheadline.weight(.medium)).frame(minHeight:44)
                        .accessibilityIdentifier("attachReply")
                } else if account.ready {
                    Text("Select a shorter excerpt to ask GPT about it.").font(.footnote)
                }
                Text("Reading stays on this iPhone. Attaching shares this text with GPT once when you ask.")
                    .font(.footnote).foregroundStyle(Color.subtleInk)
            } else if !inbox.hasTask {
                Text("Bring back a reply").font(.display(25,relativeTo:.title2))
                Text("Copy text in ChatGPT, then paste it here. Iris cannot verify who wrote it.")
                    .font(.subheadline).foregroundStyle(Color.subtleInk).lineSpacing(4)
                TextField("Paste or type an excerpt",text:$entry,axis:.vertical)
                    .lineLimit(2...8).focused($editing).font(.body)
                    .padding(.bottom,12).overlay(alignment:.bottom) { Hairline() }
                    .accessibilityIdentifier("incomingText")
                Button {
                    editing = false
                    inbox.importText(entry)
                    if !inbox.reply.isEmpty { entry = "" }
                } label: { ActionLabel(label:String(iris:"Review on this iPhone")) }
                .disabled(entry.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("useIncoming")
            }
            if let issue = inbox.issue { Notice(text:issue) }
            if inbox.hasTask || !inbox.reply.isEmpty {
                Button("Clear from Iris",role:.destructive) { clearing = true }
                    .font(.subheadline).foregroundStyle(Color.danger).frame(minHeight:44).accessibilityIdentifier("forgetReply")
            }
            if account.signed && account.allowsLiveContext {
                BridgeSettings()
            }
        }
        .buttonStyle(SoftPress())
        .onAppear { inbox.acknowledge() }
        .onDisappear { reader.stop() }
        .alert("Clear this item?",isPresented:$clearing) {
            Button("Clear",role:.destructive) { inbox.clear() }
            Button("Cancel",role:.cancel) {}
        } message: { Text("This removes the local text and stops checking. It won’t recall a sent task.") }
        .alert("Retry this task?",isPresented:$retrying) {
            Button("Retry same task") { inbox.refresh(allowRetry:true) }
            Button("Cancel",role:.cancel) {}
        } message: { Text("The bridge may already have the text. Retrying uses the same task key.") }
    }
}

private struct BridgeSettings:View {
    @EnvironmentObject private var inbox:DotInbox
    @State private var site = ""
    @State private var key = ""
    @State private var channel = "default"
    @State private var expanded = false
    @State private var disconnect = false

    var body:some View {
        DisclosureGroup("Self-hosted bridge",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:13) {
                if let destination = inbox.destination {
                    Text(destination).font(.subheadline).textSelection(.enabled)
                    Button("Disconnect bridge",role:.destructive) { disconnect = true }
                        .frame(minHeight:44)
                } else {
                    Text("Optional. Use your own dots-bridge with one active subscription on the channel. Its server can store the task and reply.")
                    TextField("HTTPS origin",text:$site).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Bridge API key",text:$key).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Channel",text:$channel).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(inbox.running ? String(iris:"Checking…") : String(iris:"Verify and save on this iPhone")) {
                        inbox.configure(site:site,key:key,channel:channel)
                        key = ""
                    }.disabled(inbox.running || site.isEmpty || key.isEmpty || channel.isEmpty)
                        .frame(minHeight:44)
                    Text("Use the bridge key only. Never enter a ChatGPT password or an OpenAI API key.")
                        .foregroundStyle(Color.subtleInk)
                }
            }.font(.footnote).lineSpacing(3).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.vertical,12)
        }.font(.subheadline).tint(.ink)
        .onDisappear { key = "" }
        .alert("Disconnect bridge?",isPresented:$disconnect) {
            Button("Disconnect",role:.destructive) { inbox.disconnect() }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Removes local bridge access and the current result. Remote tasks remain unchanged.") }
    }
}

struct BridgeAction:View {
    @EnvironmentObject private var inbox:DotInbox
    let text:String
    let withPhoto:Bool
    let showReplies:()->Void
    @State private var pending:Review?
    private struct Review:Identifiable {
        let id = UUID()
        let destination:String
        let body:String
    }
    var body:some View {
        if let target = inbox.destination {
            if inbox.hasTask {
                Button("View current bridge task",action:showReplies).frame(minHeight:44)
            } else if withPhoto {
                Text("For photos, use the share sheet. The bridge accepts text only.")
                    .font(.footnote).foregroundStyle(Color.subtleInk)
            } else if !text.isEmpty {
                VStack(alignment:.leading,spacing:8) {
                    Button("Review bridge task") { pending = Review(destination:target,body:text) }
                        .font(.subheadline.weight(.medium)).frame(minHeight:44)
                        .disabled(!inbox.canSend || text.count > 16000)
                    if text.count>16000 { Text("Shorten the task to 16,000 characters.").font(.footnote) }
                }
                .sheet(item:$pending) { review in
                    NavigationStack {
                        ScrollView {
                            VStack(alignment:.leading,spacing:15) {
                                Text(review.destination).font(.subheadline.weight(.medium)).foregroundStyle(Color.rust)
                                Text("This sends the text below to your server. It can store messages and replies.")
                                    .font(.footnote).foregroundStyle(Color.subtleInk)
                                Hairline()
                                Text(review.body).textSelection(.enabled).lineSpacing(4)
                                Hairline()
                                Toggle("Read the reply in my headset if Iris is listening",isOn:$inbox.hearWhenReady)
                                    .tint(Color.ink).font(.subheadline)
                                Button {
                                    guard review.body == text,review.destination == inbox.destination,
                                          !withPhoto,inbox.canSend else { return }
                                    inbox.send(review.body,expected:review.destination)
                                    pending = nil
                                    showReplies()
                                } label: { ActionLabel(label:String(iris:"Send text to bridge")) }
                                .disabled(!inbox.canSend)
                            }.padding(24)
                        }.background(Color.paper).navigationTitle("Review task")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Cancel") { pending = nil } }
                    }
                }
            }
        }
    }
}
