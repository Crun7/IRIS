import Foundation
import Vision
import UIKit

/// Only the small, already-sampled stills enter this path. Drop additional
/// work while OCR is busy instead of backing up the camera or preview.
@MainActor final class SceneSamples {
    private let queue = DispatchQueue(label:"iris.vision.samples",qos:.utility)
    private var working = false

    func offer(_ picture:Picture, target:String?, signature:Bool,
               receive:@escaping @MainActor @Sendable (Snapshot,ViewSignature,[String]?) -> Void) -> Bool {
        guard !working, (target != nil || signature), let image = picture.preview.cgImage else { return false }
        working = true
        let frame = picture.sample
        queue.async { [weak self] in
            autoreleasepool {
                let summary = signature ? Self.summarize(image) : ViewSignature(luma:[])
                let lines = target.flatMap { Self.readText(image,target:$0) }
                Task { @MainActor in
                    self?.working = false
                    receive(frame,summary,lines)
                }
            }
        }
        return true
    }

    nonisolated static func summarize(_ image:CGImage) -> ViewSignature {
        let width = 16, height = 24
        var bytes = [UInt8](repeating:0,count:width*height)
        let ok = bytes.withUnsafeMutableBytes { target -> Bool in
            guard let canvas = CGContext(data:target.baseAddress,width:width,height:height,
                                         bitsPerComponent:8,bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            canvas.interpolationQuality = .medium
            canvas.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        return ViewSignature(luma:ok ? bytes : [])
    }

    nonisolated static func readText(_ image:CGImage,target:String) -> [String]? {
        let han = target.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
        let first = detect(image,chinese:han)
        if first?.contains(where:{SignText.matches(target,line:$0)}) == true { return first }
        // With Chinese first, a real “Way out →” sign was read as “Way out之”
        // at confidence 0.3. Prefer a second script pass to a lower threshold.
        if SignText.crossLanguage(target) || first == nil {
            if let second = detect(image,chinese:!han) { return (first ?? []) + second }
        }
        return first
    }

    private nonisolated static func detect(_ image:CGImage,chinese:Bool) -> [String]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.018
        request.recognitionLanguages = chinese ? ["zh-Hans","en-US"] : ["en-US"]
        do {
            try VNImageRequestHandler(cgImage:image,orientation:.up).perform([request])
            return (request.results ?? []).prefix(48).compactMap { observation in
                guard let line = observation.topCandidates(1).first, line.confidence >= 0.65 else { return nil }
                return String(line.string.prefix(250))
            }
        } catch {
            // nil distinguishes an unavailable detector from an empty frame.
            return nil
        }
    }
}
