import Foundation
import Combine

/// One user-initiated transfer at a time. Leaving the picker cannot silently
/// select another engine. Keep the old choice until all files are valid.
@MainActor final class RecognitionLibrary:ObservableObject {
    let files:RecognitionFiles
    @Published private(set) var installed:Set<RecognitionChoice> = [.system]
    @Published private(set) var fetching:RecognitionChoice?
    @Published private(set) var progress:Double = 0
    @Published private(set) var preparing = false
    @Published private(set) var issue:String?
    private var job:Task<Void,Never>?
    private var stamp = UUID()
    init(files:RecognitionFiles = RecognitionFiles()) {
        self.files = files
        refresh()
    }
    func refresh() { installed = Set(RecognitionChoice.allCases.filter(files.installed)) }
    func download(_ choice:RecognitionChoice, prefs:Preferences) {
        let group = prefs.recognitionLanguage
        let language = prefs.language
        guard group.options.contains(choice),choice != .system, job == nil else { return }
        issue = nil
        fetching = choice
        progress = 0
        stamp = UUID()
        let tag=stamp
        let files = files
        job = Task { [weak self,weak prefs] in
            do {
                try await files.install(choice) { [weak self] value in
                    Task { @MainActor in
                        guard let self,self.stamp == tag, self.fetching == choice,
                              value >= self.progress + 0.005 else { return }
                        self.progress = min(1,value)
                    }
                }
                try Task.checkCancellation()
                guard let self, self.stamp == tag else { return }
                self.preparing = true
                // Trigger Core ML's one-time compilation while the user is
                // already waiting on this explicit install, never mid-capture.
                let probe = Task.detached(priority:.utility) {
                    try files.verify(choice,cancelled:{Task.isCancelled})
                    try Task.checkCancellation()
                    _ = try LocalSpeechStream(choice:choice,files:files,language:language,delay:0.95)
                }
                try await withTaskCancellationHandler { try await probe.value } onCancel: { probe.cancel() }
                try Task.checkCancellation()
                guard self.stamp == tag else { return }
                self.refresh()
                if self.installed.contains(choice) { prefs?.selectRecognizer(choice,for:group) }
            } catch {
                guard let self, self.stamp == tag else { return }
                if !Task.isCancelled { self.issue = String(iris:"Download or verification failed. Check your connection and available storage.") }
            }
            if self?.stamp == tag { self?.preparing = false; self?.fetching = nil; self?.job = nil; self?.refresh() }
        }
    }
    func cancel() {
        stamp = UUID()
        preparing = false
        job?.cancel()
        job = nil
        fetching = nil
        progress = 0
        refresh()
    }
    func remove(_ choice:RecognitionChoice, prefs:Preferences) {
        guard job == nil, choice != .system else { return }
        do {
            try files.remove(choice)
            prefs.forgetRecognizer(choice)
            issue = nil
        } catch { issue = String(iris:"Couldn’t remove this voice model. Try again.") }
        refresh()
    }
}
