import AVFoundation

/// All AVCaptureSession state and callbacks live on a single serial queue.
final class PhoneCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "iris.phone.frames", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var sampler: FrameSampler?
    func start(sample: FrameSampler, failure: @Sendable @escaping () -> Void) {
        queue.async { [self] in
            stopSession()
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device) else { failure(); return }
            let capture = AVCaptureSession()
            capture.automaticallyConfiguresApplicationAudioSession = false
            let video = AVCaptureVideoDataOutput()
            video.alwaysDiscardsLateVideoFrames = true
            video.setSampleBufferDelegate(self, queue: queue)
            capture.beginConfiguration()
            capture.sessionPreset = .hd1280x720
            guard capture.canAddInput(input) else { capture.commitConfiguration(); failure(); return }
            capture.addInput(input)
            guard capture.canAddOutput(video) else { capture.commitConfiguration(); failure(); return }
            capture.addOutput(video)
            let native = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            if video.availableVideoPixelFormatTypes.contains(native) {
                video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: native]
            }
            if let connection = video.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            capture.commitConfiguration()
            self.sampler = sample
            self.session = capture
            capture.startRunning()
            if !capture.isRunning { failure() }
        }
    }
    func stop() { queue.async { [self] in stopSession() } }
    private func stopSession() {
        session?.stopRunning()
        session = nil
        sampler = nil
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        sampler?.accept(sampleBuffer)
    }
}
