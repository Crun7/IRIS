import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The first plate, reduced to its axis, graduated circle and inverted rays.
// The heavier strokes compensate for the 60-point Home Screen grid.
let context = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ red:CGFloat,_ green:CGFloat,_ blue:CGFloat) -> CGColor {
    .init(red:red/255,green:green/255,blue:blue/255,alpha:1)
}
context.setFillColor(rgb(247,244,234))
context.fill(CGRect(x:0,y:0,width:1024,height:1024))
context.setStrokeColor(rgb(29,27,23))
context.setLineCap(.butt)
let x:CGFloat=368, y:CGFloat=512, f:CGFloat=699, b:CGFloat=919
func line(_ a:CGFloat,_ b:CGFloat,_ c:CGFloat,_ d:CGFloat,_ width:CGFloat) {
    context.setLineWidth(width); context.move(to:CGPoint(x:a,y:b))
    context.addLine(to:CGPoint(x:c,y:d)); context.strokePath()
}
func rim(_ radius:CGFloat,_ width:CGFloat) {
    context.setLineWidth(width)
    context.strokeEllipse(in:CGRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius))
}
rim(263,17)
rim(228,8)
for i in 0..<60 {
    let angle=CGFloat(i)*CGFloat.pi/30
    let big=i.isMultiple(of:5)
    let r:CGFloat = big ? 225 : 244
    line(x+r*cos(angle),y+r*sin(angle),x+263*cos(angle),y+263*sin(angle),big ? 9 : 6)
}
line(60,y,957,y,7)
line(x,y-194,x,y+194,17)
line(b,y-146,b,y+146,16)
for h:CGFloat in [-180,-90,90,180] {
    line(x,y+h,b,y-h*(b-f)/(f-x),abs(h)>100 ? 15 : 6)
}
context.setFillColor(rgb(156,59,34))
context.fillEllipse(in:CGRect(x:f-36,y:y-36,width:72,height:72))
let path=URL(fileURLWithPath:"Resources/Assets.xcassets/AppIcon.appiconset/Iris.png")
let dest=CGImageDestinationCreateWithURL(path as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(dest,context.makeImage()!,nil)
precondition(CGImageDestinationFinalize(dest))
