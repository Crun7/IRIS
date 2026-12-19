import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Render the production drawing code at a fixed scale without a simulator.
/// Pass an output directory. No captured frames or private configuration.
@main struct OpticalProof {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let folder = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let proofs:[(String,Int,Int,[Int])] = [
            ("optical-studies",2,2,[0,1,2,3]),
            ("iris13-inputs",3,1,[1,2,3]),
            ("iris13-voiceprint",1,1,[3])
        ]
        for (name,columns,rows,order) in proofs {
            let scale:CGFloat = columns == 3 ? 1.5 : 2
            let width = Int(380*scale)*columns
            let height = Int(250*scale)*rows
            guard let c = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
            c.setFillColor(CGColor(red:0.975,green:0.968,blue:0.94,alpha:1))
            c.fill(CGRect(x:0,y:0,width:width,height:height))
            c.translateBy(x:0,y:CGFloat(height))
            c.scaleBy(x:scale,y:-scale)
            for (i,mark) in order.enumerated() {
                c.saveGState()
                let art = OpticalDrawing(pen:c)
                c.translateBy(x:CGFloat(380*(i%columns)+10),y:CGFloat(250*(i/columns)+11))
                switch mark {
                case 0: art.projection()
                case 1: art.parallax()
                case 2: art.focus()
                default: art.sound()
                }
                c.restoreGState()
            }
            let url = folder.appendingPathComponent(name+".png")
            guard let image = c.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { exit(1) }
            CGImageDestinationAddImage(dest,image,nil)
            guard CGImageDestinationFinalize(dest) else { exit(1) }
        }
    }
}
