import SwiftUI

/// All commands live behind one quiet control. Active tasks have a visible,
/// cancellable state in the conversation rather than a second settings page.
struct WearTools:View {
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var sight:LiveTools
    @EnvironmentObject private var inbox:DotInbox
    @EnvironmentObject private var reader:LocalReader
    @State private var editing = false
    @State private var target = ""

    var body:some View {
        Menu {
            Section {
                Button("New topic") { call.switchTopic() }.accessibilityIdentifier("newTopic")
                if !call.parked.isEmpty {
                    Button("Previous topic") { call.perform(.previousTopic) }.accessibilityIdentifier("previousTopic")
                }
                if reader.reading {
                    Button("Stop reading") { reader.stop() }
                } else if call.lastReply != nil {
                    Button("Repeat last answer") { call.perform(.replay) }.accessibilityIdentifier("repeatAnswer")
                }
            }
            if call.source != .voice {
                Section {
                    Toggle("Recall · 30 s on device",isOn:Binding(get:{prefs.recentView},set:{call.perform(.recall($0))}))
                        .accessibilityIdentifier("toggleRecall")
                    if sight.watch != nil {
                        Button("Stop looking") { call.perform(.stopFinding) }
                    } else {
                        Button("Look for text…") {
                            target = ""
                            call.editTarget(true)
                            editing = true
                        }.disabled(!call.live).accessibilityIdentifier("startLooking")
                    }
                }
            }
            Section {
                Button("Dot replies") { call.openReplies() }.accessibilityIdentifier("openReplies")
            }
        } label: {
            HStack(spacing:3) {
                ForEach(0..<3,id:\.self) { _ in Circle().fill(Color.ink).frame(width:3.8,height:3.8) }
            }.frame(width:44,height:44).contentShape(Rectangle())
        }
        .accessibilityLabel("Conversation tools").accessibilityIdentifier("wearTools")
        .disabled(!call.canChangeTopic)
        .alert("Look for printed text",isPresented:$editing) {
            TextField("Exit 7, B12, platform 3…",text:$target).accessibilityIdentifier("searchTarget")
            Button("Start looking") {
                call.editTarget(false)
                call.perform(.find(cleaned))
            }.disabled(!valid)
            Button("Cancel",role:.cancel) { call.editTarget(false) }
        } message: {
            Text("Two minutes, on device. Check signs yourself before acting.")
        }
        .onChange(of:editing) { _,value in if !value { call.editTarget(false) } }
        .onDisappear { call.editTarget(false) }
    }
    private var cleaned:String { target.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var valid:Bool { (1...48).contains(cleaned.count) && !SpeechGate.normalized(cleaned).isEmpty }
}

struct WearStatus:View {
    @EnvironmentObject private var call:ConversationSession
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var sight:LiveTools
    @EnvironmentObject private var reader:LocalReader
    @EnvironmentObject private var inbox:DotInbox

    var body:some View {
        Group {
            if !sight.recalledSeconds.isEmpty {
                let ages = sight.recalledSeconds.map(String.init).joined(separator:" / ")
                Text(String(format:String(iris:"Earlier view · %@ s ago"),ages)).foregroundStyle(Color.rust)
                    .accessibilityIdentifier("recallBadge")
            }
            if inbox.readyNotice {
                Button { call.openReplies() } label: {
                    HStack {
                        Circle().fill(Color.rust).frame(width:6,height:6)
                        Text("Review returned text")
                        FineArrow(up:true)
                    }.frame(minHeight:44)
                }.accessibilityIdentifier("replyNotice")
            }
            if reader.reading {
                Button("Stop reading") { reader.stop() }.frame(minHeight:44)
            } else if reader.needsSpeakerConsent {
                HStack {
                    Button("Play on iPhone speaker") { call.replay(allowSpeaker:true) }.frame(minHeight:44)
                    Spacer()
                    Button("Cancel") { reader.stop() }.frame(minHeight:44)
                }
            } else if let issue = reader.issue { Notice(text:issue) }
        }.font(.footnote).foregroundStyle(Color.subtleInk)
    }
}

struct PendingQuote:View {
    @EnvironmentObject private var call:ConversationSession
    var body:some View {
        if let quote = call.selectedQuote {
            HStack(spacing:14) {
                Rectangle().fill(Color.rust).frame(width:1,height:32)
                VStack(alignment:.leading,spacing:3) {
                    Text("Text attached to next question").font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rust).accessibilityIdentifier("attachedQuote")
                    Text(quote).font(.caption).lineLimit(1).foregroundStyle(Color.subtleInk)
                }
                Spacer(minLength:0)
                Button("Remove") { call.removeQuote() }
                    .font(.subheadline).frame(minHeight:44)
                    .accessibilityIdentifier("dropQuote")
            }
        }
    }
}
