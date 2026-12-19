import SwiftUI

/// The same view is hosted above a conversation and above the active sheet.
/// Pairing is confirmed only by an explicit user gesture.
struct AwarePairing: View {
    @EnvironmentObject private var video: VisualInput
    @Environment(\.scenePhase) private var phase
    var body: some View {
        if let prompt = video.link.prompt {
            ZStack {
                Color.paper.ignoresSafeArea()
                if phase == .active {
                    ScrollView {
                        VStack(alignment:.leading,spacing:19) {
                            Wordmark()
                            BookRule()
                            Text("Pair glasses").font(.display(30,relativeTo:.title))
                            Text("Set up Wi-Fi Aware once to stay on your usual Wi-Fi while using the glasses camera.")
                                .font(.subheadline).lineSpacing(4).foregroundStyle(Color.subtleInk)
                            Hairline()
                            VStack(spacing:9) {
                                Text("Enter this code when iOS asks").font(.subheadline)
                                Text(prompt.code).font(.system(size:43,weight:.semibold,design:.monospaced))
                                    .lineLimit(1).minimumScaleFactor(0.48)
                                    .privacySensitive().accessibilityIdentifier("awareCode")
                            }.padding(.vertical,12).frame(maxWidth:.infinity)
                            Hairline()
                            if prompt.choice == nil {
                                Button { video.answerPairing(.confirm,id:prompt.id) } label: {
                                    ActionLabel(label:String(iris:"Continue pairing"))
                                }.buttonStyle(SoftPress()).accessibilityIdentifier("confirmAware")
                                Button("Use glasses hotspot") { video.answerPairing(.hotspot,id:prompt.id) }
                                    .frame(maxWidth:.infinity,minHeight:44).accessibilityIdentifier("useHotspot")
                            } else {
                                HStack(spacing:12) {
                                    ProgressView()
                                    Text(prompt.choice == .confirm ? String(iris:"Waiting for pairing…") : String(iris:"Switching to glasses hotspot…"))
                                }.frame(maxWidth:.infinity,minHeight:54)
                            }
                            Text("Choose within 60 seconds. If pairing times out or fails, iPhone may ask to join the glasses hotspot. Dictation pauses during pairing.")
                                .font(.footnote).foregroundStyle(Color.subtleInk).lineSpacing(3)
                            Button("Stop preview") { video.abortPairing(id:prompt.id) }
                                .foregroundStyle(Color.danger).frame(maxWidth:.infinity,minHeight:44)
                                .accessibilityIdentifier("stopAware")
                        }.frame(maxWidth:470).padding(26).frame(maxWidth:.infinity)
                    }
                } else { Wordmark() }
            }.foregroundStyle(Color.ink).accessibilityAddTraits(.isModal)
        }
    }
}
