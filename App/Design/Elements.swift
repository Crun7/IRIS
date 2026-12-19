import SwiftUI

extension Color {
    static let paper = Color(red:0.975,green:0.968,blue:0.940)
    static let vellum = Color(red:0.940,green:0.934,blue:0.907)
    static let ink = Color(red:0.106,green:0.100,blue:0.082)
    static let subtleInk = Color(red:0.310,green:0.299,blue:0.262)
    static let rule = Color(red:0.652,green:0.631,blue:0.562)
    static let rust = Color(red:0.604,green:0.283,blue:0.190)
    static let danger = Color(red:0.678,green:0.176,blue:0.115)
}

extension Font {
    // The registered name is the PostScript name in Google Fonts' source file.
    // The bundled subset has its weight axis pinned at 650.
    static func display(_ size: CGFloat, relativeTo: TextStyle = .largeTitle) -> Font {
        .custom("NotoSerifSC-ExtraLight",size:size,relativeTo:relativeTo)
    }
}

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var strong = false
    var body: some View {
        Rectangle().fill(strong ? Color.ink : Color.rule)
            .frame(height:strong ? 0.74 : max(0.42,1 / scale)).accessibilityHidden(true)
    }
}

struct Wordmark: View {
    var body: some View {
        Text("Iris").font(.display(29,relativeTo:.title)).tracking(-0.4)
            .foregroundStyle(Color.ink).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
    }
}

struct SoftPress: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

struct PageTab: View {
    let label:String
    let active:Bool
    let action:() -> Void
    var body: some View {
        Button(action:action) {
            Text(label).font(.subheadline).tracking(0.55).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(active ? Color.ink : Color.subtleInk)
                .frame(minHeight:44).contentShape(Rectangle())
                .overlay(alignment:.bottom) { if active { Hairline(strong:true) } }
        }.buttonStyle(SoftPress()).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct TextTool: View {
    let title:String
    var icon:String?
    let action:() -> Void
    var body: some View {
        Button(action:action) {
            HStack(spacing:6) {
                Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.84)
                if let icon { FineArrow(up:icon == "arrow.up.right") }
            }
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle()).foregroundStyle(Color.ink)
        }.buttonStyle(SoftPress())
    }
}

struct ActionLabel: View {
    let label:String
    var icon:String?
    var light = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing:15) {
            Text(label).font(.body.weight(.medium)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength:2)
            if !light { FineArrow() }
        }.foregroundStyle(light ? Color.ink : Color.paper)
            .padding(.horizontal,18)
            .frame(maxWidth:.infinity).frame(minHeight:54)
            .background(light ? Color.vellum : Color.ink,in:RoundedRectangle(cornerRadius:4))
            .opacity(enabled ? 1 : 0.46).contentShape(Rectangle())
    }
}

struct Notice: View {
    let text:String
    var body: some View {
        HStack(alignment:.top,spacing:13) {
            Rectangle().fill(Color.rust).frame(width:0.6)
            Text(text).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }.font(.subheadline).lineSpacing(3).foregroundStyle(Color.rust)
            .fixedSize(horizontal:false,vertical:true).padding(.vertical,6)
    }
}

extension View {
    func panel(_ padding:CGFloat = 15) -> some View {
        self.frame(maxWidth:.infinity,alignment:.leading)
            .padding(.vertical,padding)
            .overlay(alignment:.bottom) { Hairline() }
    }
    func rowBackground() -> some View {
        self.listRowBackground(Color.paper).listRowSeparatorTint(.rule)
    }
    func paperList() -> some View {
        self.listStyle(.plain).environment(\.defaultMinListRowHeight,53)
            .scrollContentBackground(.hidden).background(Color.paper)
    }
}

struct LevelMeter: View {
    let level:Float
    var body: some View {
        let amplitude = CGFloat(min(1,max(0,level)))
        Canvas { context,size in
            let mid = size.height/2
            var trace = Path()
            for i in 0...96 {
                let t = CGFloat(i)/96
                let gain = (1-0.48*t) * (0.13+0.87*amplitude)
                let p = CGPoint(x:size.width*t, y:mid - (mid-1)*gain*sin(t*3 * .pi))
                if i == 0 { trace.move(to:p) } else { trace.addLine(to:p) }
            }
            context.stroke(trace,with:.color(.ink),style:StrokeStyle(lineWidth:1.05,lineCap:.round))
        }.frame(height:28)
            .animation(.linear(duration:0.085),value:level)
            .accessibilityElement().accessibilityLabel("Microphone level").accessibilityValue("\(Int(level*100))%")
    }
}

struct ChooseAudio: ViewModifier {
    @EnvironmentObject private var audio: VoiceIO
    func body(content:Content) -> some View {
        content.accessibilityHidden(!audio.choices.isEmpty).overlay {
            if !audio.choices.isEmpty {
                ZStack {
                    Color.ink.opacity(0.30).ignoresSafeArea()
                    VStack(alignment:.leading,spacing:16) {
                        Text(audio.choices.first?.bluetooth == true ? String(iris:"Where should I play audio?") : String(iris:"No Bluetooth glasses"))
                            .font(.title2.weight(.medium))
                        Text(audio.choices.first?.bluetooth == true ? String(iris:"Choose a microphone and speaker. Changing devices pauses the conversation.") : String(iris:"Continue with the iPhone mic and loudspeaker, or cancel and connect your glasses."))
                            .font(.subheadline).lineSpacing(4).foregroundStyle(Color.subtleInk).fixedSize(horizontal:false,vertical:true)
                        ForEach(audio.choices) { item in
                            Button { audio.pickRoute(item.id) } label: {
                                ActionLabel(label:item.name,icon:item.bluetooth ? "headphones" : "speaker.wave.2")
                            }
                        }
                        Button("Cancel") { audio.pickRoute(nil) }.frame(maxWidth:.infinity,minHeight:44)
                    }.padding(24).frame(maxWidth:420)
                        .background(Color.paper)
                        .padding(18).accessibilityAddTraits(.isModal)
                }.buttonStyle(SoftPress())
            }
        }
    }
}
