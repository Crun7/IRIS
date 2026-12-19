import Foundation
import WebRTC
import IrisH264

/// WebRTC's own H.264 encoder uses VideoToolbox and drops every frame once the
/// app is inactive, and iOS tears down hardware codecs in the background. Live
/// must keep sending the glasses view with the phone locked, so it encodes on
/// the CPU at a small size and frame rate instead. Same path in the foreground
/// and the background, so what is tested is what runs in a pocket.
final class SoftwareH264Factory: NSObject, RTCVideoEncoderFactory {
    static let info = RTCVideoCodecInfo(name: kRTCVideoCodecH264Name, parameters: [
        "profile-level-id": "42e01f", "level-asymmetry-allowed": "1", "packetization-mode": "1"
    ])
    let stats = EncoderStats()

    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        info.name == kRTCVideoCodecH264Name ? SoftwareH264Encoder(stats: stats) : nil
    }
    func supportedCodecs() -> [RTCVideoCodecInfo] { [Self.info] }
}

/// Counters read by the call screen and the self-test.
final class EncoderStats: @unchecked Sendable {
    private let lock = NSLock()
    private var _frames = 0, _keys = 0, _bytes = 0, _failures = 0
    private var _size = CGSize.zero
    private var _encodeMS = 0.0
    var frames: Int { lock.withLock { _frames } }
    var keys: Int { lock.withLock { _keys } }
    var bytes: Int { lock.withLock { _bytes } }
    var failures: Int { lock.withLock { _failures } }
    var size: CGSize { lock.withLock { _size } }
    /// Exponential average of the CPU time for one frame.
    var encodeMS: Double { lock.withLock { _encodeMS } }
    func record(bytes: Int, key: Bool, size: CGSize, ms: Double) {
        lock.withLock {
            _frames += 1; _bytes += bytes; if key { _keys += 1 }
            _size = size
            _encodeMS = _encodeMS == 0 ? ms : _encodeMS * 0.9 + ms * 0.1
        }
    }
    func failed() { lock.withLock { _failures += 1 } }
}

final class SoftwareH264Encoder: NSObject, RTCVideoEncoder {
    private var callback: RTCVideoEncoderCallback?
    private var encoder: OpaquePointer?
    private var width: Int32 = 0, height: Int32 = 0
    private var kbps: Int32 = 700, fps: Int32 = 6
    private let stats: EncoderStats
    private let scratch = AlignedI420()

    init(stats: EncoderStats) { self.stats = stats }
    deinit { if let encoder { iris_h264_destroy(encoder) } }

    func setCallback(_ callback: RTCVideoEncoderCallback?) { self.callback = callback }

    func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int {
        kbps = Int32(clamping: max(150, min(1500, Int(settings.startBitrate))))
        fps = Int32(clamping: max(1, min(15, Int(settings.maxFramerate))))
        return 0
    }

    func release() -> Int {
        if let encoder { iris_h264_destroy(encoder) }
        encoder = nil
        width = 0; height = 0
        return 0
    }

    func encode(_ frame: RTCVideoFrame, codecSpecificInfo info: (any RTCCodecSpecificInfo)?, frameTypes: [NSNumber]) -> Int {
        guard let callback else { return -1 }
        let started = ProcessInfo.processInfo.systemUptime
        let planar = frame.buffer.toI420()
        // The encoder needs multiples of 16. Crop a few pixels evenly instead of scaling.
        let fullW = Int(planar.width), fullH = Int(planar.height)
        let w = fullW & ~15, h = fullH & ~15
        guard w >= 64, h >= 64 else { stats.failed(); NSLog("IrisH264 tiny %dx%d", fullW, fullH); return 0 }
        if encoder == nil || Int32(w) != width || Int32(h) != height {
            if let encoder { iris_h264_destroy(encoder) }
            // A key frame every ~10 s bounds recovery after packet loss.
            encoder = iris_h264_create(Int32(w), Int32(h), max(fps * 10, 20), kbps, fps)
            width = Int32(w); height = Int32(h)
        }
        guard let encoder else { stats.failed(); NSLog("IrisH264 create failed %dx%d kbps %d fps %d", w, h, kbps, fps); return -1 }
        // NEON code needs 8-byte aligned planes and strides: copy the centered
        // crop into owned buffers (about 0.7 MB a frame at 496×896).
        let x = ((fullW - w) / 2) & ~1, y = ((fullH - h) / 2) & ~1
        scratch.prepare(width: w, height: h)
        scratch.copy(planar, x: x, y: y)
        let wantsKey = frameTypes.contains { $0.uintValue == RTCFrameType.videoFrameKey.rawValue }
        var out: UnsafePointer<UInt8>?
        var size: Int32 = 0
        var key: Int32 = 0
        let status = iris_h264_encode(encoder, scratch.y, Int32(w), scratch.u, Int32(w / 2), scratch.v, Int32(w / 2),
                                      wantsKey ? 1 : 0, &out, &size, &key)
        guard status == 0, let out, size > 0 else { stats.failed(); NSLog("IrisH264 encode status %d size %d", status, size); return -1 }
        let image = RTCEncodedImage()
        image.buffer = Data(bytes: out, count: Int(size))
        image.encodedWidth = Int32(w)
        image.encodedHeight = Int32(h)
        image.timeStamp = UInt32(bitPattern: frame.timeStamp)
        image.captureTimeMs = frame.timeStampNs / 1_000_000
        image.frameType = key == 1 ? .videoFrameKey : .videoFrameDelta
        image.rotation = frame.rotation
        image.contentType = .unspecified
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        image.encodeStartMs = Int64(started * 1000)
        image.encodeFinishMs = now
        image.flags = 0
        let codec = RTCCodecSpecificInfoH264()
        codec.packetizationMode = .nonInterleaved
        _ = callback(image, codec)
        stats.record(bytes: Int(size), key: key == 1, size: CGSize(width: w, height: h),
                     ms: (ProcessInfo.processInfo.systemUptime - started) * 1000)
        return 0
    }

    func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 {
        kbps = Int32(clamping: max(150, min(1500, Int(bitrateKbit))))
        fps = Int32(clamping: max(1, min(15, Int(framerate))))
        if let encoder { iris_h264_rate(encoder, kbps, fps) }
        return 0
    }

    func implementationName() -> String { "IrisSoftwareH264" }
    func scalingSettings() -> RTCVideoEncoderQpThresholds? { nil }
    var resolutionAlignment: Int { 16 }
    var applyAlignmentToAllSimulcastLayers: Bool { false }
    var supportsNativeHandle: Bool { false }
}

/// Three 16-byte aligned planes, reused across frames of the same size.
final class AlignedI420 {
    private(set) var y: UnsafeMutablePointer<UInt8>!
    private(set) var u: UnsafeMutablePointer<UInt8>!
    private(set) var v: UnsafeMutablePointer<UInt8>!
    private var width = 0, height = 0

    func prepare(width: Int, height: Int) {
        guard width != self.width || height != self.height else { return }
        release()
        self.width = width; self.height = height
        y = Self.allocate(width * height)
        u = Self.allocate(width * height / 4)
        v = Self.allocate(width * height / 4)
    }

    func copy(_ source: RTCI420BufferProtocol, x: Int, y top: Int) {
        let sy = Int(source.strideY), su = Int(source.strideU), sv = Int(source.strideV)
        for row in 0..<height {
            (y + row * width).update(from: source.dataY + (top + row) * sy + x, count: width)
        }
        let half = width / 2
        for row in 0..<(height / 2) {
            (u + row * half).update(from: source.dataU + (top / 2 + row) * su + x / 2, count: half)
            (v + row * half).update(from: source.dataV + (top / 2 + row) * sv + x / 2, count: half)
        }
    }

    private static func allocate(_ count: Int) -> UnsafeMutablePointer<UInt8> {
        var raw: UnsafeMutableRawPointer?
        posix_memalign(&raw, 16, max(16, count))
        return raw!.bindMemory(to: UInt8.self, capacity: count)
    }
    private func release() {
        free(y); free(u); free(v)
        y = nil; u = nil; v = nil
    }
    deinit { release() }
}
