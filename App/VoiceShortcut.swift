import AppIntents
import SwiftUI

@MainActor
final class VoiceLaunch: ObservableObject {
    static let shared = VoiceLaunch()
    @Published private(set) var requested: Date?
    struct Incoming:Identifiable { let id = UUID(); let text:String }
    @Published var incoming:Incoming?
    func request() { requested = Date() }
    func clear() { requested = nil }
}

struct StartIris: AppIntent {
    static var title: LocalizedStringResource = "Start a voice chat"
    static var description = IntentDescription("Open Iris for a voice chat with GPT. The camera stays off.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor
    func perform() async throws -> some IntentResult {
        VoiceLaunch.shared.request()
        return .result()
    }
}

struct IrisIntents: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:StartIris(),
                    phrases:["Start a chat with \(.applicationName)","Talk to \(.applicationName)","Ask \(.applicationName) a question"],
                    shortTitle:"Start a voice chat",systemImageName:"waveform")
    }
    static var shortcutTileColor: ShortcutTileColor { .teal }
}

/// A user can choose Shortcut Input from a text share sheet. Import only
/// opens a local review. It must never start capture, speak, or send a turn.
struct BringTextToIris:AppIntent {
    static var title:LocalizedStringResource = "Review text in Iris"
    static var description = IntentDescription("Open selected text for private review. No recording or sending.")
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun:Bool { true }
    @available(iOS 26.0,*)
    static var supportedModes:IntentModes { .foreground(.immediate) }
    @Parameter(title:"Selected text",inputConnectionBehavior:.connectToPreviousIntentResult) var text:String
    @MainActor func perform() async throws -> some IntentResult {
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...64000).contains(value.count) else { throw AppIssue(String(iris:"Select up to 64,000 characters.")) }
        VoiceLaunch.shared.incoming = .init(text:value)
        return .result()
    }
}
