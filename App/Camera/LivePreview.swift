import AVFoundation
import CoreImage
import SwiftUI

/// The capture and decode callbacks never modify a pixel buffer after handing
/// it off. The producer replaces a single slot, even when the UI is stalled.
struct PreviewFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let time: TimeInterval
}

final class PreviewFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: PreviewFrame?
    private var closed = false
    @MainActor private(set) weak var surface: PreviewSurface?

    func offer(_ frame: PreviewFrame) {
        lock.withLock { if !closed { pending = frame } }
    }
    func consume(at now: TimeInterval) -> PreviewFrame? {
        lock.withLock {
            defer { pending = nil }
            guard let pending, (0...0.5).contains(now - pending.time) else { return nil }
            return pending
        }
    }
    @MainActor func connect(_ view: PreviewSurface) {
        guard !lock.withLock({ closed }) else { return }
        if surface !== view { surface?.disconnect() }
        surface = view
    }
    @MainActor func clear(close: Bool = false) {
        lock.withLock {
            if close { closed = true }
            pending = nil
        }
        if close { surface?.disconnect(); surface = nil }
        else { surface?.clear() }
    }
    @MainActor func still() -> UIImage? { surface?.still() }
}

/// Use a native video surface. No SwiftUI view invalidations, UIImage creation
/// or JPEG compression on the display path. One display link per visible view.
@MainActor
final class PreviewSurface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var screen: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    private var renderer: AVSampleBufferVideoRenderer { screen.sampleBufferRenderer }
    private var ticker: CADisplayLink?
    private weak var feed: PreviewFeed?
    private var format: CMVideoFormatDescription?
    private var submit: ((CMSampleBuffer) -> Bool)?
    private var last: PreviewFrame?
    private var shown = [TimeInterval]()
    private(set) var submitted = 0
    var recentCount: Int {
        let now = ProcessInfo.processInfo.systemUptime
        return shown.filter { now - $0 < 1 }.count
    }

    private final class Tick: NSObject {
        weak var view: PreviewSurface?
        @MainActor @objc func display() { view?.refresh() }
    }
    override init(frame: CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = String(iris:"Camera preview")
        screen.videoGravity = .resizeAspectFill
        screen.masksToBounds = true
        isHidden = true
        let renderer = self.renderer
        if #available(iOS 27.0, *) {
            let sync = AVSampleBufferRenderSynchronizer()
            let receiver = sync.sampleBufferReceiver(adding:renderer)
            submit = { [sync,receiver] sample in
                _ = sync
                let ready = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer:sample)
                switch receiver.enqueueImmediately(ready) {
                case .enqueued: return true
                default: receiver.flush(); return false
                }
            }
        } else {
            submit = { sample in
                if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
                    renderer.flush()
                }
                guard renderer.isReadyForMoreMediaData else { return false }
                renderer.enqueue(sample)
                return true
            }
        }
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) unavailable") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { suspend() } else { start() }
    }
    func setFullFrame(_ full:Bool) {
        let gravity:AVLayerVideoGravity = full ? .resizeAspect : .resizeAspectFill
        if screen.videoGravity != gravity { screen.videoGravity = gravity }
    }
    func bind(_ next: PreviewFeed) {
        if feed !== next {
            disconnect()
            next.connect(self)
            guard next.surface === self else { return }
            feed = next
        }
        start()
    }
    private func start() {
        guard ticker == nil, window != nil, feed != nil else { return }
        let target = Tick()
        target.view = self
        let link = CADisplayLink(target:target,selector:#selector(Tick.display))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:30,maximum:60,preferred:60)
        link.add(to:.main,forMode:.common)
        ticker = link
    }
    private func suspend() {
        ticker?.invalidate()
        ticker = nil
        clear()
    }
    func disconnect() {
        suspend()
        feed = nil
    }
    func clear() {
        isHidden = true
        last = nil
        format = nil
        shown.removeAll(keepingCapacity:true)
        renderer.flush(removingDisplayedImage:true,completionHandler:nil)
    }

    func refresh() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = feed?.consume(at:now) else {
            if let last, now - last.time > 2.5 { clear() }
            return
        }
        do {
            if format?.matchesImageBuffer(frame.pixels) != true {
                format = try CMVideoFormatDescription(imageBuffer:frame.pixels)
            }
            guard let format else { return }
            let timing = CMSampleTimingInfo(duration:.invalid,
                presentationTimeStamp:CMTime(seconds:frame.time,preferredTimescale:60000),decodeTimeStamp:.invalid)
            let sample = try CMSampleBuffer(imageBuffer:frame.pixels,formatDescription:format,sampleTiming:timing)
            sample.sampleAttachments[0][.displayImmediately] = true
            guard submit?(sample) == true else { return }
            last = frame
            isHidden = false
            submitted += 1
            shown.removeAll { now - $0 >= 1 }
            shown.append(now)
        } catch { clear() }
    }
    // Only the explicit Dot action makes a still from the displayed frame.
    func still() -> UIImage? {
        guard !isHidden, let last, ProcessInfo.processInfo.systemUptime - last.time <= 2.5 else { return nil }
        let pixels = renderer.displayedPixelBuffer() ?? last.pixels
        let image = CIImage(cvPixelBuffer:pixels)
        guard let cg = Self.stills.createCGImage(image,from:image.extent) else { return nil }
        return UIImage(cgImage:cg)
    }
    private static let stills = CIContext(options:[.cacheIntermediates:false])
}

struct CameraPreview: UIViewRepresentable {
    let feed: PreviewFeed
    let full: Bool
    func makeUIView(context: Context) -> PreviewSurface { PreviewSurface(frame:.zero) }
    func updateUIView(_ view: PreviewSurface, context: Context) { view.setFullFrame(full); view.bind(feed) }
    static func dismantleUIView(_ view: PreviewSurface, coordinator: ()) { view.disconnect() }
}
