import SwiftUI

struct DemoView: View {
    @EnvironmentObject private var session: ConversationSession
    @Environment(\.dynamicTypeSize) private var size
    private var index: Int { min(3, session.demoStep ?? 0) }
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 630 && geo.size.height > 390 && !size.isAccessibilitySize
            let small = geo.size.height < 710
            VStack(alignment:.leading,spacing:0) {
                HStack {
                    Wordmark()
                    Spacer()
                    TextTool(title:String(iris:"Exit demo")) { session.end() }.accessibilityIdentifier("exitDemo")
                }.padding(.bottom,10)
                BookRule()
                if wide {
                    HStack(spacing:40) {
                        drawing.frame(width:geo.size.width * 0.425)
                        VStack(alignment:.leading,spacing:22) {
                            Spacer()
                            ScrollView {
                                script.frame(minHeight:max(160,geo.size.height - 310),alignment:.center)
                            }.scrollBounceBehavior(.basedOnSize)
                            navigation
                        }.padding(.vertical,20)
                    }
                } else {
                    ScrollView {
                        VStack(alignment:.leading,spacing:0) {
                            Spacer(minLength:small ? 18 : 40)
                            drawing.frame(maxWidth:.infinity,maxHeight:min(geo.size.height*0.335,300))
                            Spacer().frame(height:small ? 26 : 36)
                            script
                            Spacer(minLength:22)
                        }.frame(minHeight:max(280,geo.size.height-220))
                    }.scrollBounceBehavior(.basedOnSize)
                    navigation
                }
            }.padding(.horizontal,wide ? 42 : 29).padding(.top,14).padding(.bottom,12)
        }
    }
    private var drawing: some View {
        LineStudy(study:index < 2 ? .before : .after)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(index < 2 ? String(iris:"A line crosses two overlapping circles. The dot is in the left one.") : String(iris:"The line and circles are unchanged. The dot moved to the right centre."))
    }
    private var script: some View {
        VStack(alignment:.leading,spacing:19) {
            HStack(spacing:13) {
                Text([String(iris:"Offline demo"),String(iris:"Ask"),String(iris:"Follow up"),String(iris:"Interrupt")][index])
                Hairline()
                Text("0\(index+1)  /  04").font(.system(.caption,design:.monospaced))
            }.font(.footnote).foregroundStyle(Color.subtleInk)
            if index == 0 {
                Text("One small change").font(.display(34)).tracking(2)
                Text("Ask about the scene, then see what changes.")
                    .font(.body).foregroundStyle(Color.subtleInk).lineSpacing(5)
            } else {
                Text(session.question).font(.display(24,relativeTo:.title2)).tracking(0.8)
                    .fixedSize(horizontal:false,vertical:true)
                Text(session.response).font(.body).lineSpacing(7).fixedSize(horizontal:false,vertical:true)
                    .foregroundStyle(Color.subtleInk)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var navigation: some View {
        VStack(alignment:.leading,spacing:15) {
            Button { session.advanceDemo() } label: {
                ActionLabel(label:[String(iris:"Ask Iris"),String(iris:"Change the view"),String(iris:"Interrupt for a shorter answer"),String(iris:"Finish demo")][index])
            }.buttonStyle(SoftPress()).accessibilityIdentifier("nextDemo")
            Text("Sample replies. The mic and camera are off.").font(.footnote).foregroundStyle(Color.subtleInk)
        }
    }
}
