import SwiftUI

struct SessionShelf: View {
    @EnvironmentObject private var call: ConversationSession
    @Environment(\.dismiss) private var dismiss
    @State private var saved = [Checkpoint]()
    @State private var result: String?
    @State private var showingSaved = false
    @State private var title = ""
    @State private var naming = false
    @State private var selected: Checkpoint?
    @State private var toDelete: Checkpoint?
    @State private var filter = ""
    @State private var unreadable = 0

    private var unsaved: Bool { call.hasUnsavedTurns }
    var body: some View {
        VStack(spacing:15) {
            HStack(spacing:31) {
                PageTab(label:String(iris:"This chat"),active:!showingSaved) { showingSaved = false; result = nil }
                PageTab(label:String(format:String(iris:"Saved   %lld"),Int64(saved.count)),active:showingSaved) { showingSaved = true; result = nil }
                Spacer()
            }.padding(.horizontal,27)
            if let result { Text(result).font(.footnote).foregroundStyle(Color.rust).padding(.horizontal,18) }
            if showingSaved { archives } else { current }
        }
        .padding(.top,12).background(Color.paper).navigationTitle("Chats and history")
        .onAppear {
            reload()
            showingSaved = call.dialogue.turns.isEmpty && call.parked.isEmpty && !call.waiting && !call.incomplete
        }
        .alert(call.savedSession == nil ? String(iris:"Save this chat") : String(iris:"Update saved copy"),isPresented:$naming) {
            TextField("Title",text:$title)
            Button("Save") { save() }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Text only. Save again to include later messages.") }
        .alert("Delete this copy?",isPresented:Binding(get:{toDelete != nil},set:{ if !$0 { toDelete = nil } }),presenting:toDelete) { item in
            Button("Delete",role:.destructive) {
                do { try call.deleteSession(item.id); reload(); result = String(iris:"Deleted from this iPhone") }
                catch { result = String(iris:"Couldn’t delete the copy. Try again.") }
            }
            Button("Cancel",role:.cancel) {}
        } message: { item in Text(String(format:String(iris:"The saved copy of “%@” will be deleted."),item.title)) }
        .alert("Switch chats?",isPresented:Binding(get:{selected != nil},set:{ if !$0 { selected = nil } }),presenting:selected) { item in
            Button("Discard changes and switch",role:.destructive) { resume(item) }
            Button("Cancel",role:.cancel) {}
        } message: { item in Text(String(format:String(iris:"Switching to “%@” will discard unsaved changes."),item.title)) }
    }

    private var current: some View {
        VStack(spacing:12) {
            if call.dialogue.turns.isEmpty && !call.waiting && !call.incomplete {
                empty(String(iris:"No completed replies yet"),String(iris:"After chatting with GPT you can save the conversation here."))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:15) {
                        ForEach(call.dialogue.transcript) { item in
                            VStack(alignment:.leading, spacing:11) {
                                Text(item.kind).font(.caption).foregroundStyle(Color.subtleInk)
                                Text(item.question).font(.body).textSelection(.enabled)
                                Text(item.answer).lineSpacing(6).foregroundStyle(Color.subtleInk).textSelection(.enabled)
                            }.panel()
                        }
                        if call.waiting || call.incomplete {
                            VStack(alignment:.leading,spacing:11) {
                                Text(call.waiting ? String(iris:"Answering · Mic and camera off") : String(iris:"Incomplete · Excluded from saved chats"))
                                    .font(.caption).foregroundStyle(Color.rust)
                                Text(call.question).textSelection(.enabled)
                                if !call.response.isEmpty { Text(call.response).lineSpacing(6).textSelection(.enabled) }
                            }.panel()
                        }
                    }.padding(.horizontal,27)
                }
            }
            VStack(spacing:12) {
                if !call.dialogue.turns.isEmpty && !call.waiting {
                    Text(String(format:String(iris:"Turns · %lld. All text is saved. Only the last 8 turns are used when you resume."),Int64(call.dialogue.transcript.count)))
                        .font(.footnote).foregroundStyle(Color.subtleInk).lineSpacing(3).frame(maxWidth:.infinity,alignment:.leading)
                    Button {
                        title = call.savedSession?.title ?? String((call.dialogue.transcript.first?.question ?? "").prefix(22))
                        naming = true
                    } label: { ActionLabel(label:call.savedSession == nil ? String(iris:"Save on this iPhone") : String(iris:"Update saved copy"),icon:"lock") }
                        .accessibilityIdentifier("saveSession")
                }
                if !call.parked.isEmpty {
                    Menu {
                        ForEach(call.parked.reversed()) { topic in
                            Button(topic.record.title) { call.switchTopic(to:topic.id) }
                        }
                    } label: {
                        HStack {
                            Text(String(format:String(iris:"Temporary topics · %lld"),Int64(call.parked.count)))
                            Spacer()
                            Image(systemName:"chevron.down").font(.caption)
                        }.frame(minHeight:44)
                    }.disabled(call.waiting).accessibilityIdentifier("openTopics")
                }
                Button {
                    if call.dialogue.turns.isEmpty { dismiss() } else { call.switchTopic() }
                } label: { Text("New topic").frame(minHeight:44) }
                    .disabled(call.waiting).accessibilityIdentifier("newSession")
            }.padding(.horizontal,27)
        }.buttonStyle(SoftPress())
    }

    private func empty(_ title:String,_ detail:String) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(title).font(.display(23,relativeTo:.title2))
            Text(detail).font(.subheadline).foregroundStyle(Color.subtleInk).lineSpacing(5)
        }.padding(.horizontal,27).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }

    private var archives: some View {
        let entries = saved.filter { item in
            filter.isEmpty || item.title.localizedCaseInsensitiveContains(filter)
            || item.lines.contains { $0.question.localizedCaseInsensitiveContains(filter) || $0.answer.localizedCaseInsensitiveContains(filter) }
        }
        return VStack(spacing:8) {
            if !saved.isEmpty {
                HStack {
                    TextField("Search titles or messages",text:$filter)
                    if !filter.isEmpty { Button("Clear") { filter = "" }.font(.caption) }
                }.padding(.vertical,13).overlay(alignment:.bottom) { Hairline() }.padding(.horizontal,27)
            }
            if entries.isEmpty {
                empty(filter.isEmpty ? String(iris:"No saved chats") : String(iris:"No matching chats"),
                      filter.isEmpty ? String(iris:"Saved text is encrypted by account on this iPhone.") : String(iris:"Try another title or phrase."))
            } else {
                List(entries) { item in
                    Button { if unsaved { selected = item } else { resume(item) } } label: {
                        VStack(alignment:.leading,spacing:8) {
                            Text(item.title).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(Color.ink)
                            Text(item.lines.last?.answer ?? "").font(.subheadline).foregroundStyle(Color.subtleInk).lineLimit(2)
                            HStack {
                                Text(item.updated, format:.dateTime.month().day().hour().minute())
                                Text(String(format:String(iris:"· %lld turns"),Int64(item.lines.count)))
                                Spacer()
                                Text("Continue")
                                FineArrow()
                            }.font(.caption).foregroundStyle(Color.subtleInk)
                        }.padding(.vertical,12).contentShape(Rectangle())
                    }
                    .disabled(call.waiting).accessibilityIdentifier("loadSession")
                    .rowBackground()
                    .swipeActions { Button("Delete",role:.destructive) { toDelete = item } }
                    .contextMenu { Button("Delete saved copy",role:.destructive) { toDelete = item } }
                }.paperList()
            }
            if unreadable > 0 { Text(String(format:String(iris:"Unreadable items · %lld. Original files are untouched."),Int64(unreadable))).font(.caption).foregroundStyle(Color.danger) }
            if !saved.isEmpty { Text("Swipe left to delete. Saved copies remain after sign-out.")
                .font(.caption).foregroundStyle(Color.subtleInk).padding(12)
            }
        }
    }

    private func save() {
        do { try call.saveSession(title:title); reload(); result = String(iris:"Saved, encrypted and verified"); showingSaved = true }
        catch { result = String(iris:"Couldn’t save. Unlock your iPhone or check available storage.") }
    }
    private func reload() {
        do { (saved,unreadable) = try call.account.archive().list() }
        catch { result = String(iris:"Can’t read local chats. Unlock your iPhone and try again.") }
    }
    private func resume(_ item: Checkpoint) {
        do { try call.restoreSession(item.id); dismiss() }
        catch { result = String(iris:"Couldn’t open this chat. Your current chat is intact.") }
    }
}
