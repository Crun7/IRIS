import AVFoundation
import CoreImage
import VideoToolbox
import UIKit

struct Picture: @unchecked Sendable {
    let sample: Snapshot
    let preview: UIImage
    let size: CGSize
}

/// Decoding compressed HEVC needs the intermediate frames, even though only a
/// few frames become JPEGs. Failed decoding never refreshes an old timestamp.
final class FrameSampler: @unchecked Sendable {
    private let lock = NSLock()
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let snapshots = DispatchQueue(label:"iris.snapshot",qos:.userInitiated)
    private let encoding = DispatchSemaphore(value:1)
    let preview = PreviewFeed()
    private var decoder: VTDecompressionSession?
    private var lastTime = -Double.infinity
    private var awaitingSync = true
    private var failed = 0
    private let source: VisionSource
    /// Set only at construction. Live takes pixel buffers directly: no JPEG,
    /// no GPU, and a software decoder that survives the app going to the
    /// background (iOS tears down hardware decoders there; Meta DAT #142).
    private let live: (@Sendable (PreviewFrame) -> Void)?
    private let send: @Sendable (Picture) -> Void

    init(source: VisionSource, live: (@Sendable (PreviewFrame) -> Void)? = nil, send: @escaping @Sendable (Picture) -> Void) {
        self.source = source
        self.live = live
        self.send = send
    }
    deinit { if let decoder { VTDecompressionSessionInvalidate(decoder) } }

    func accept(_ buffer: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        autoreleasepool {
            guard let pixels = buffer.imageBuffer ?? unpack(buffer) else { return }
            let frame = PreviewFrame(pixels:pixels,time:now)
            preview.offer(frame)
            if let live { live(frame); return }
            // Never queue behind a slow JPEG encode, nor hold the decoder lock
            // while resizing. High-rate frames are local display only.
            guard now - lastTime > 0.42, encoding.wait(timeout:.now()) == .success else { return }
            lastTime = now
            snapshots.async { [self] in
                defer { encoding.signal() }
                encode(frame)
            }
        }
    }

    private func encode(_ frame: PreviewFrame) {
        autoreleasepool {
            let raw = CIImage(cvPixelBuffer: frame.pixels)
            let ratio = min(1, 1190 / max(raw.extent.width, raw.extent.height, 1))
            let image = raw.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
            guard let cg = ci.createCGImage(image, from: image.extent.integral) else { return }
            let preview = UIImage(cgImage: cg)
            guard let bytes = preview.jpegData(compressionQuality: 0.74), bytes.count < 1_500_000 else { return }
            send(Picture(sample: Snapshot(jpeg: bytes, time: frame.time, source: source), preview: preview, size:raw.extent.size))
        }
    }

    private func unpack(_ buffer: CMSampleBuffer) -> CVImageBuffer? {
        guard let format = buffer.formatDescription, buffer.dataBuffer != nil else { return nil }
        if let current = decoder, !VTDecompressionSessionCanAcceptFormatDescription(current, formatDescription: format) {
            resetDecoder()
        }
        if decoder == nil {
            #if targetEnvironment(simulator)
            let hardware = false
            #else
            let hardware = live == nil
            #endif
            let options = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: hardware] as CFDictionary
            let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                         kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: options,
                                               imageBufferAttributes: attrs, outputCallback: nil,
                                               decompressionSessionOut: &decoder) == noErr else { return nil }
        }
        guard let decoder else { return nil }
        if awaitingSync, !isSync(buffer) { return nil }
        // Empty flags select synchronous decode. Never enable async decode here.
        nonisolated(unsafe) var image: CVImageBuffer?
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: buffer, flags: [], infoFlagsOut: nil) {
            status, _, output, _, _ in
            if status == noErr { image = output }
        }
        if status == noErr, image != nil {
            failed = 0
            awaitingSync = false
            return image
        }
        failed += 1
        if failed >= 3 || status == kVTInvalidSessionErr { resetDecoder() }
        return nil
    }

    private func resetDecoder() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        failed = 0
        awaitingSync = true
    }

    private func isSync(_ buffer: CMSampleBuffer) -> Bool {
        guard let data = buffer.dataBuffer else { return false }
        var offset = 0
        let end = CMBlockBufferGetDataLength(data)
        while offset + 5 <= end {
            var n: UInt32 = 0
            var flag: UInt8 = 0
            guard CMBlockBufferCopyDataBytes(data, atOffset: offset, dataLength: 4, destination: &n) == noErr,
                  CMBlockBufferCopyDataBytes(data, atOffset: offset + 4, dataLength: 1, destination: &flag) == noErr else { return false }
            let size = Int(n.bigEndian)
            guard size > 0, offset + 4 + size <= end else { return false }
            if (16...21).contains((flag >> 1) & 63) { return true }
            offset += size + 4
        }
        return false
    }
}
