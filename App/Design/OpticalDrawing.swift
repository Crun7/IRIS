import Foundation
import CoreGraphics
import CoreText

/// A family of geometric plates drawn at screen resolution. All measurements
/// are in a 360 × 228 drawing space. The positive Y axis points down the page.
struct OpticalDrawing {
    let pen: CGContext
    private let black = CGColor(red:0.112,green:0.105,blue:0.084,alpha:1)
    private let red = CGColor(red:0.67,green:0.238,blue:0.127,alpha:1)
    private func style(_ width:CGFloat, _ tint:CGFloat, _ dash:[CGFloat]) {
        pen.setStrokeColor(black)
        pen.setLineWidth(width)
        pen.setLineCap(.butt)
        pen.setLineJoin(.round)
        pen.setLineDash(phase:0,lengths:dash)
        pen.setAlpha(tint)
    }
    private func pt(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
    private func line(_ a:CGFloat,_ b:CGFloat,_ c:CGFloat,_ d:CGFloat,_ width:CGFloat=0.53,
                      _ tint:CGFloat=1,_ dash:[CGFloat]=[]) {
        style(width,tint,dash)
        pen.move(to:pt(a,b)); pen.addLine(to:pt(c,d))
        pen.strokePath()
    }
    private func path(_ points:[CGPoint],_ width:CGFloat=0.5,_ tint:CGFloat=1,_ dash:[CGFloat]=[]) {
        style(width,tint,dash)
        pen.addLines(between:points)
        pen.strokePath()
    }
    private func arc(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ a:CGFloat,_ b:CGFloat,
                     _ width:CGFloat=0.53,_ tint:CGFloat=1,_ dash:[CGFloat]=[]) {
        style(width,tint,dash)
        pen.addArc(center:pt(x,y),radius:radius,startAngle:a * .pi/180,endAngle:b * .pi/180,clockwise:false)
        pen.strokePath()
    }
    private func point(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat=1.45,accent:Bool=false) {
        pen.setAlpha(1)
        pen.setFillColor(accent ? red : black)
        pen.fillEllipse(in:CGRect(x:x-r,y:y-r,width:r*2,height:r*2))
    }
    private func sign(_ text:String,_ x:CGFloat,_ y:CGFloat, _ size:CGFloat=11,number:Bool=false) {
        let face = CTFontCreateWithName((number ? "TimesNewRomanPSMT" : "TimesNewRomanPS-ItalicMT") as CFString,size,nil)
        let attr = NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):face,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):black
        ])
        let row = CTLineCreateWithAttributedString(attr)
        let advance = CGFloat(CTLineGetTypographicBounds(row,nil,nil,nil))
        pen.saveGState()
        pen.setAlpha(number ? 0.88 : 1)
        pen.translateBy(x:x,y:y)
        pen.scaleBy(x:1,y:-1)
        pen.textMatrix = .identity
        pen.textPosition = pt(-advance/2,0)
        CTLineDraw(row,pen)
        pen.restoreGState()
    }
    private func ticks(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ start:Int,_ end:Int,step:Int=2) {
        for degree in stride(from:start,through:end,by:step) {
            let theta = CGFloat(degree) * .pi/180
            let long = degree.isMultiple(of:10)
            let r = radius - (long ? 7.0 : (degree.isMultiple(of:5) ? 5.0 : 3.3))
            line(x+r*cos(theta),y+r*sin(theta),x+radius*cos(theta),y+radius*sin(theta),long ? 0.68 : 0.36,long ? 1 : 0.90)
        }
    }
    private func registration(_ x:CGFloat,_ y:CGFloat, _ d:CGFloat = 3.1) {
        line(x-d,y,x+d,y,0.45)
        line(x,y-d,x,y+d,0.45)
    }
    private func hatching(x:CGFloat,y:CGFloat,w:CGFloat,h:CGFloat,spacing:CGFloat=2.25) {
        for i in stride(from:CGFloat(0),through:h-w,by:spacing) {
            line(x,y+i+w,x+w,y+i,0.37,0.84)
        }
    }
    // Two conjugate points, observed through a common aperture. Each ray and
    // its inverted extension are collinear, including the faint construction rays.
    func projection() {
        let x:CGFloat=116, y:CGFloat=114, f:CGFloat=232, b:CGFloat=323
        let k = (b-f)/(f-x)
        arc(x,y,91,0,360,0.86)
        arc(x,y,88.2,0,360,0.43)
        arc(x,y,79,0,360,0.55)
        ticks(x,y,88,0,358)
        arc(x,y,73,32,151,0.42,0.80,[1,2])
        arc(x,y,73,206,328,0.42,0.80,[1,2])
        for degree in [30,60,90,120,150] {
            let angle = CGFloat(degree) * .pi/180
            sign(String(degree), x-100*cos(angle),y-100*sin(angle)+2.5,8.9,number:true)
        }
        line(4,y,356,y,0.38,0.88,[10,2.5,1,2.5])
        line(x,18,x,216,0.40,0.75,[2,2])
        line(x-66,y-36,x+66,y+36,0.36,0.68,[2,2])
        line(x-66,y+36,x+66,y-36,0.36,0.68,[2,2])
        line(x-40,y-67,x+40,y+67,0.34,0.54)
        line(x-40,y+67,x+40,y-67,0.34,0.54)
        line(x,49,x,179,1.1)
        // Engraved section behind the vertical datum.
        hatching(x:x-4,y:49,w:4,h:130)
        line(x-4,49,x-4,179,0.36)
        for offset:CGFloat in [-65,-42,-21,21,42,65] {
            let primary = abs(offset)==65
            line(x,y+offset,b,y-offset*k,primary ? 0.86 : 0.37,primary ? 1 : 0.72)
            if primary {
                line(42,y+offset,x,y+offset,0.35,0.68,[2.8,2.2])
                line(b,y-offset*k,349,y-offset*(349-f)/(f-x),0.37,0.76,[2.5,2.5])
                point(x,y+offset,1.7)
                point(b,y-offset*k,1.5)
                line(x-6.4,y+offset,x+4,y+offset,0.7)
            }
        }
        arc(f,y,32,150.7,209.3,0.52)
        arc(f,y,36,150.7,209.3,0.38)
        arc(f,y,57,-29.3,29.3,0.6)
        arc(f,y,62,-29.3,29.3,0.33)
        ticks(f,y,61,-28,28,step:4)
        line(f,53,f,175,0.39,0.85,[2.5,3])
        line(f-4,62,f+4,62,0.64);line(f-4,166,f+4,166,0.64)
        line(b,45,b,183,0.86)
        line(b+4,45,b+4,183,0.41)
        hatching(x:b,y:45,w:4,h:138)
        line(257,y-65*k,b+14,y-65*k,0.36,0.74,[2,2])
        line(257,y+65*k,b+14,y+65*k,0.36,0.74,[2,2])
        line(258,187,339,187,0.38,0.8)
        for i in 0...20 {
            let p=258+CGFloat(i)*4.05
            line(p,187,p,i.isMultiple(of:5) ? 181 : 184,0.43,0.93)
        }
        registration(12,y,3.6)
        registration(348,y,3.6)
        point(x,y,2)
        point(f,y,3.85,accent:true)
        sign("A",106,45);sign("B",106,189)
        sign("O",104,109)
        sign("F",241,108,12)
        sign("B′",336,58);sign("A′",336,178)
        pen.setAlpha(1)
    }

    // Three tangent semicircles, one and a half cycles. A single time axis
    // relates each crest, trough and zero crossing to the same subdivisions.
    func sound() {
        let cy:CGFloat = 111
        let axis:CGFloat = 194
        let spans:[(x:CGFloat,r:CGFloat,up:Bool)] = [(95,70,true),(215,50,false),(300,35,true)]
        line(5,cy,355,cy,0.6)
        for (index,lobe) in spans.enumerated() {
            let (x,r,up) = lobe
            let side:CGFloat = up ? -1 : 1
            let a:CGFloat = up ? 180 : 0
            for fraction:CGFloat in [0.84,0.60] {
                arc(x,cy,r*fraction,a+9,a+171,0.42,0.74,[2,2])
            }
            arc(x,cy,r,a,a+180,0.72)
            let n = [10,8,6][index]
            for i in 0...n {
                let amplitude = r*(0.16+0.84*CGFloat(i)/CGFloat(n))
                let curve = (0...136).map { sample -> CGPoint in
                    let u = CGFloat(sample)/136
                    return pt(x-r+2*r*u,cy+side*amplitude*sin(u * .pi))
                }
                path(curve,i == n ? 0.98 : (i == 0 ? 0.48 : 0.34),i == n ? 1 : 0.78)
            }
            let apex = cy+side*r
            if up {
                line(x,apex-4,x,axis,0.38,0.76,[2.4,2.4])
                sign(index == 0 ? "a" : "c",x,apex-8)
            } else {
                line(x,cy-42,x,apex+4,0.38,0.76,[2.4,2.4])
                line(x,apex+19,x,axis,0.38,0.76,[2.4,2.4])
                sign("b",x,apex+15)
            }
            point(x,cy,1.35)
        }
        for x:CGFloat in [25,165,265,335] {
            line(x,cy-56,x,axis,0.38,0.76,[2.4,2.4])
            if x != 165 { point(x,cy,1.45) }
        }
        line(9,cy,25,cy-49,0.35,0.63,[2,2])
        line(25,cy-49,25,cy,0.52)
        line(335,cy-28,351,cy,0.35,0.63,[2,2])
        line(335,cy,335,cy-28,0.52)
        sign("A",16,cy+14)
        sign("B",344,cy+14)
        sign("O",174,cy-6)
        point(165,cy,3.5,accent:true)
        registration(9,cy)
        registration(351,cy)
        line(18,axis,343,axis,0.56)
        let landmarks:[CGFloat] = [25,95,165,215,265,300,335]
        for i in 0...62 {
            let x = 25+CGFloat(i)*5
            let major = landmarks.contains(x)
            let height:CGFloat = major ? 7 : (i.isMultiple(of:5) ? 5 : 2.7)
            line(x,axis,x,axis-height,major ? 0.64 : 0.38,major ? 1 : 0.85)
        }
        path([pt(338,axis-2.2),pt(343,axis),pt(338,axis+2.2)],0.55)
        sign("t",350,axis+3)
        pen.setAlpha(1)
    }

    /// The two ends of the same optical path, drawn in a 360 x 144 space.
    func correspondence() {
        let y:CGFloat = 72
        line(9,y,351,y,0.57,0.95)
        for side:CGFloat in [-1,1] {
            let x = 180+side*56
            let center = x-side*97
            let angle:CGFloat = side < 0 ? 180 : 0
            arc(center,y,110,angle-31,angle+31,0.93)
            arc(center,y,106,angle-31,angle+31,0.44)
            line(x,12,x,132,0.48,0.73,[2.2,2.8])
            line(x-4,12,x+4,12,0.8)
            line(x-4,132,x+4,132,0.8)
            let focal = 180+side*138
            arc(focal,y,10,0,360,0.54)
            arc(focal,y,14,angle-70,angle+70,0.46,0.82)
            line(focal,y-19,focal,y+19,0.44,0.84,[2,2])
            point(focal,y,2.65)
        }
        for offset in -5...5 where offset != 0 {
            let h = CGFloat(offset)*10.6
            let x = 221 - sqrt(110*110-h*h)
            let weight:CGFloat = abs(offset)==5 ? 0.79 : 0.43
            path([pt(42,y),pt(x,y+h),pt(360-x,y-h),pt(318,y)],weight,abs(offset)==5 ? 1 : 0.82)
        }
        point(180,y,3.9,accent:true)
        pen.setAlpha(1)
    }

    // Angular separation from the same baseline, with two nested fields.
    func parallax(moved:Bool=false,simple:Bool=false) {
        let x:CGFloat=180,y:CGFloat=111
        for s:CGFloat in [-1,1] {
            let cx=x+s*48
            arc(cx,y,82,0,360,0.69)
            let from = s<0 ? 103 : -77
            arc(cx,y,89,CGFloat(from),CGFloat(from+154),0.44)
            ticks(cx,y,89,from+1,from+153)
            line(cx,20,cx,200,0.38,0.7,[2.6,2.6])
            sign(s<0 ? "A" : "B",cx,17)
            registration(cx,y,4)
        }
        line(16,y,344,y,0.44,0.89)
        for j in -7...7 {
            let dx=CGFloat(j)*3.6
            let dy=sqrt(82*82 - pow(abs(dx)+48,2))
            if !simple { line(x+dx,y-dy,x+dx,y+dy,0.32,0.58) }
        }
        if !simple {
            for s:CGFloat in [-1,1] {
                let edge=x+s*146
                line(edge,66,x,177.48,0.63)
                line(edge,156,x,44.52,0.63)
                line(edge,66,edge,156,0.56)
                registration(edge,66); registration(edge,156)
            }
            point(x,44.52,1.7)
            point(x,177.48,1.7)
            sign("P",190,39);sign("P′",192,191)
        }
        let px=simple ? (moved ? 228.0 : 132.0) : 180.0
        point(px,y,3.7,accent:true)
        if !simple { sign("F",190,106) }
        pen.setAlpha(1)
    }

    // A converging bundle at a compound lens.
    func focus() {
        let x:CGFloat=162,y:CGFloat=114
        line(6,y,354,y,0.41,0.80,[9,3,1.5,3])
        line(x,10,x,218,0.43,0.78,[3,2.2])
        for i in 0...10 {
            let h:CGFloat=35 - CGFloat(i)*2.75
            let r=(82*82+h*h)/(2*h)
            let half=asin(82/r)*180/CGFloat.pi
            arc(x+r-h,y,r,180-half,180+half,i==0 ? 0.96 : 0.35,i==0 ? 1 : 0.76)
            if i<3 {
                arc(x-r+h,y,r,-half,half,i==0 ? 0.96 : 0.42)
            }
        }
        for j in -3...3 where j != 0 {
            let height=CGFloat(j)*21
            let sx=x+sqrt(113.557*113.557-height*height)-78.557
            let weight:CGFloat = abs(j)==3 ? 0.86 : 0.44
            line(24,y+height,sx,y+height,weight)
            line(sx,y+height,283,y,weight)
            line(283,y,344,y-height*61/(283-sx),0.40,0.85,[2.5,2.5])
            line(51,y+height-2.8,58,y+height,0.54)
            line(51,y+height+2.8,58,y+height,0.54)
        }
        arc(283,y,59,147,213,0.5)
        arc(283,y,66,147,213,0.42)
        ticks(283,y,66,148,212,step:2)
        line(283,49,283,180,0.38,0.78,[3,2])
        registration(283,49);registration(283,180)
        sign("F",294,107);sign("O",151,108)
        sign("a",153,24);sign("b",153,210)
        point(283,y,3.8,accent:true)
        pen.setAlpha(1)
    }
}

/// Small marginal drawings use the same ink, construction lines, arcs and
/// focal point as the full-size plates. Draw in a 24-point coordinate space.
enum SettingMark:CaseIterable {
    case language, sound, dialogue, glasses, phone, account, dot, place
}

extension OpticalDrawing {
    func setting(_ mark:SettingMark) {
        pen.saveGState()
        defer { pen.restoreGState() }
        let stroke:CGFloat = 1.32
        switch mark {
        case .language:
            arc(12,12,9,0,360,stroke)
            style(1.02,1,[])
            pen.strokeEllipse(in:CGRect(x:8,y:3,width:8,height:18))
            line(2.8,12,21.2,12,1.04)
            line(5.2,6.5,18.8,6.5,0.70,0.74)
            line(5.2,17.5,18.8,17.5,0.70,0.74)
        case .sound:
            // Same tangent semicircles as plate 03, optically sized for 24 pt.
            arc(6.2,13,4.9,180,360,stroke)
            arc(14.6,13,3.5,0,180,stroke)
            arc(20.5,13,2.4,180,360,stroke)
        case .dialogue:
            // Unclosed arcs leave room for the two opposing speech tails.
            arc(9.3,9.8,7,151,474,stroke)
            path([pt(3.15,13.12),pt(2.5,17.8),pt(6.46,16.19)],stroke)
            arc(15.2,14.6,6.65,-70,27,stroke)
            path([pt(21.13,17.62),pt(21.9,21.8),pt(18.02,20.63)],stroke)
            arc(15.2,14.6,6.65,65,154,stroke)
            for x in [6.4,9.3,12.2] { point(x,9.8,0.87) }
        case .glasses:
            line(0.7,9,23.3,9,0.68,0.65,[1.5,1.2])
            for x:CGFloat in [6.15,17.85] {
                arc(x,12.7,4.65,0,360,stroke)
                arc(x,12.7,3.02,195,263,0.82,0.82)
            }
            arc(12,12.2,1.42,195,345,stroke)
            line(0.45,10.55,2.05,10.55,1.55)
            line(21.95,10.55,23.55,10.55,1.55)
        case .phone:
            style(stroke,1,[])
            pen.addPath(CGPath(roundedRect:CGRect(x:5.8,y:1.8,width:12.4,height:20.4),
                               cornerWidth:2.5,cornerHeight:2.5,transform:nil))
            pen.strokePath()
            line(9.7,4.2,14.3,4.2,1.12)
            arc(12,11.8,3.25,0,360,1.02)
            line(9.3,19.8,14.7,19.8,1.04)
        case .account:
            // Portrait inside a calibrated aperture.
            arc(12,12,9,0,360,stroke)
            arc(12,9.6,3.02,0,360,1.16)
            arc(12,21,6.4,202,338,1.16)
            line(12,1,12,4.8,0.85)
            line(1,12,4.7,12,0.85)
            line(19.3,12,23,12,0.85)
        case .dot:
            arc(12,12,8.9,0,360,1.24)
            arc(12,12,5.85,137,314,0.85,0.8,[1.85,1.35])
            line(0.8,12,8,12,0.9)
            line(16,12,23.2,12,0.9)
            point(12,12,2.74,accent:true)
        case .place:
            arc(12,9.8,7.1,146,394,stroke)
            path([pt(6.11,13.77),pt(12,21.25),pt(17.89,13.77)],stroke)
            arc(12,9.8,2.64,0,360,1.12)
            line(12,0.6,12,5.55,0.8)
            line(4.7,21.25,19.3,21.25,0.8,0.78)
        }
    }
}
