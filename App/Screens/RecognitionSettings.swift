import SwiftUI

/// Download consent and the speech recognizer choice are independent of the
/// voice used for reading answers. Only an installed model is selectable.
struct RecognitionSettings:View {
    @EnvironmentObject private var prefs:Preferences
    @EnvironmentObject private var library:RecognitionLibrary
    @State private var requested:RecognitionChoice?
    @State private var removal:RecognitionChoice?
    @State private var showTest = false
    @State private var showWhisper = false
    private var language:String {
        switch prefs.recognitionLanguage {
        case .mandarin: String(iris:"Mandarin")
        case .cantonese: String(iris:"Cantonese")
        case .english: "English"
        }
    }

    private func amount(_ model:RecognitionChoice) -> String {
        let mb = Int(ceil(Double(library.files.requiredBytes(model))/1_000_000))
        return "\(mb) MB"
    }

    var body:some View {
        List {
            Section {
                row(.system)
                DictationAssets()
                Button { showTest = true } label: {
                    HStack {
                        Text("Test recognition")
                        Spacer()
                        FineArrow().accessibilityHidden(true)
                    }
                }.accessibilityIdentifier("recognitionTest")
                    .disabled(library.fetching != nil)
            } header: {
                Text(language)
            } footer: {
                Text("Testing stays on device. No question is sent.")
            }.rowBackground()
            Section {
                ForEach(prefs.recognitionLanguage.alternatives,id:\.self) { option in row(option) }
                Button { showWhisper.toggle() } label: {
                    HStack {
                        Text("Whisper · Multilingual")
                        Spacer()
                        FineArrow(up:false).rotationEffect(.degrees(showWhisper ? -90:90))
                    }.contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityIdentifier("moreRecognition")
                .accessibilityValue(Text(showWhisper ? String(iris:"Expanded") : String(iris:"Collapsed")))
                if showWhisper {
                    row(.base)
                    row(.small)
                }
            } header: {
                Text("Other on-device models")
            } footer: {
                Text("These models transcribe after a pause. Keep Iris open.")
                    .font(.footnote).lineSpacing(3).padding(.top,6)
            }.rowBackground()
            if let issue = library.issue { Notice(text:issue).rowBackground() }
            let other = RecognitionChoice.allCases.filter {
                !prefs.recognitionLanguage.options.contains($0) && (library.installed.contains($0) || library.fetching == $0)
            }
            if !other.isEmpty {
                Section {
                    ForEach(other,id:\.self) { option in row(option) }
                } header: { Text("Other languages") }.rowBackground()
            }
        }.paperList().navigationTitle("Speech recognition")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented:$showTest) {
                Diagnostics(initial:.voice,checkDictation:true)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .onAppear {
                library.refresh()
                if prefs.recognition.asset != nil || library.fetching?.asset != nil { showWhisper = true }
            }
            .alert("Download and use this model?",isPresented:Binding(get:{ requested != nil },set:{ if !$0 { requested = nil } }),presenting:requested) { model in
                Button("Download and use") { library.download(model,prefs:prefs) }
                Button("Cancel",role:.cancel) {}
            } message: { model in
                Text(String(format:String(iris:"%@ · %@ from Hugging Face, including voice detection if needed. Audio stays on this iPhone."),model.label,amount(model)))
            }
            .alert("Remove local model?",isPresented:Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),presenting:removal) { model in
                Button("Remove",role:.destructive) { library.remove(model,prefs:prefs) }
                Button("Cancel",role:.cancel) {}
            } message: { model in
                Text("Any language using this model will switch back to Apple.")
            }
    }

    private func detail(_ option:RecognitionChoice) -> String {
        switch option {
        case .system: String(iris:"Recommended · Live transcription")
        case .senseVoice: prefs.recognitionLanguage == .cantonese ?
            String(iris:"Cantonese and mixed speech") : String(iris:"Fast · Chinese and English together")
        case .paraformer: String(iris:"Mandarin · Accuracy first")
        case .parakeet: String(iris:"NVIDIA · English conversations")
        case .base: String(iris:"Smaller download")
        case .small: String(iris:"Larger multilingual model")
        }
    }

    @ViewBuilder private func row(_ option:RecognitionChoice) -> some View {
        let here = prefs.recognition == option && library.installed.contains(option)
        let available = library.installed.contains(option)
        let busy = library.fetching == option
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                Button {
                    if available { prefs.recognition = option }
                    else { requested = option }
                } label: {
                    HStack(spacing:10) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(option.label).font(.body.weight(here ? .semibold : .regular))
                            Text(detail(option)).font(.footnote).foregroundStyle(Color.subtleInk)
                        }
                        Spacer(minLength:2)
                        if here {
                            Image(systemName:"checkmark").font(.body.weight(.medium))
                                .foregroundStyle(Color.rust).accessibilityHidden(true)
                        } else if !available && !busy {
                            HStack(spacing:5) {
                                Text(amount(option)).monospacedDigit()
                                Image(systemName:"arrow.down.to.line").accessibilityHidden(true)
                            }.font(.footnote)
                        }
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(SoftPress()).accessibilityAddTraits(here ? .isSelected : [])
                    .accessibilityIdentifier("recognition-"+option.rawValue)
                    .disabled(library.fetching != nil || !prefs.recognitionLanguage.options.contains(option))
                if busy {
                    Button("Cancel") { library.cancel() }.buttonStyle(.plain)
                        .foregroundStyle(Color.danger).font(.footnote).frame(minHeight:44)
                        .accessibilityIdentifier("cancelRecognitionDownload")
                }
            }
            if busy {
                if library.preparing {
                    HStack {
                        ProgressView().tint(Color.rust)
                        Text("Preparing for first use…").font(.footnote)
                    }
                } else {
                    ProgressView(value:library.progress).tint(Color.ink).accessibilityIdentifier("recognitionDownload")
                }
            }
        }
        .padding(.vertical,10)
        .swipeActions {
            if option != .system && available && library.fetching == nil {
                Button("Remove",role:.destructive) { removal = option }
            }
        }
    }
}
