import SwiftUI

/// Device checks read left to right: glasses, phone, then voice.
enum Study {
    case opening, listening, field, plane, before, after
    static func forSource(_ source:VisionSource) -> Self {
        switch source {
        case .voice: return .listening
        case .glasses: return .field
        case .phone: return .plane
        }
    }
    var legend:(String,String) {
        switch self {
        case .opening: return ("01",String(iris:"Convergence"))
        case .listening: return ("03",String(iris:"Voiceprint"))
        case .field: return ("01",String(iris:"Parallax"))
        case .plane: return ("02",String(iris:"Focus"))
        case .before: return ("05a",String(iris:"Displacement"))
        case .after: return ("05b",String(iris:"Displacement"))
        }
    }
}

struct LineStudy: View {
    var study:Study = .opening
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width/360,size.height/228)
            guard unit > 0 else { return }
            context.withCGContext { pen in
                pen.saveGState()
                pen.translateBy(x:(size.width-360*unit)/2,y:(size.height-228*unit)/2)
                pen.scaleBy(x:unit,y:unit)
                let plate = OpticalDrawing(pen:pen)
                switch study {
                case .opening: plate.projection()
                case .listening: plate.sound()
                case .field: plate.parallax()
                case .plane: plate.focus()
                case .before,.after: plate.parallax(moved:study == .after,simple:true)
                }
                pen.restoreGState()
            }
        }.aspectRatio(360.0/228.0,contentMode:.fit).accessibilityHidden(true)
    }
}

struct FigureLegend: View {
    let study:Study
    var body:some View {
        HStack(alignment:.center,spacing:12) {
            Text("FIG. " + study.legend.0)
                .font(.system(size:10,weight:.medium,design:.monospaced)).tracking(0.8)
            Hairline()
            Text(study.legend.1).font(.display(12,relativeTo:.caption)).tracking(1.4)
        }.foregroundStyle(Color.subtleInk).fixedSize(horizontal:false,vertical:true)
            .accessibilityElement(children:.combine)
    }
}

struct BookRule: View {
    var body:some View {
        VStack(spacing:2.5) { Hairline(strong:true); Hairline() }
    }
}

/// A small directional line, used only when a control moves to the next step.
struct FineArrow: View {
    var up = false
    var body: some View {
        Canvas { context,size in
            var p = Path()
            let mid = size.height/2
            p.move(to:CGPoint(x:1,y:mid)); p.addLine(to:CGPoint(x:size.width-1,y:mid))
            p.move(to:CGPoint(x:size.width-6,y:mid-4)); p.addLine(to:CGPoint(x:size.width-1,y:mid))
            p.addLine(to:CGPoint(x:size.width-6,y:mid+4))
            context.stroke(p,with:.foreground,style:StrokeStyle(lineWidth:0.7,lineCap:.round,lineJoin:.round))
        }.frame(width:up ? 15 : 22,height:13).rotationEffect(.degrees(up ? -42 : 0)).accessibilityHidden(true)
    }
}
