import AVFoundation
import SwiftUI

/// Optional local, silent validation after a development installation.
/// A fixed synthetic sentence goes through the real model and offline time
/// stretcher. No microphone, camera, authentication or network session.
@MainActor final class SerenaCheck: ObservableObject {
    @Published private(set) var status = String(iris:"Verifying the voice pack…")
    @Published private(set) var done = false
    private var started = false
    private let ticket = SpeechTicket()
    private var deadline: Task<Void,Never>?
    private var startedAt: Double = 0
    private var generationAt: Double = 0
    private var first: Double?
    private var buffered = 0.0
    private var samples = [Float]()
    private var seconds: Double { ProcessInfo.processInfo.systemUptime }

    func run() async {
        guard !started, !done else { return }
        started = true
        startedAt = seconds
        do {
            try await SerenaWorker.shared.prepare(ticket:ticket)
            guard !done else { return }
            guard !ticket.cancelled else { finish(error:.stopped); return }
            status = String(iris:"Generating a local sample…")
            generationAt = seconds
            deadline = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(35)) } catch { return }
                self?.finish(error:.stalled)
            }
            let ticket = ticket
            SerenaWorker.shared.enqueue("要走到前面的地铁站还得拐两个弯，你要我接着说吗？",ticket:ticket) { [weak self] event in
                if case let .audio(chunk) = event { ticket.release(chunk.count) }
                guard let self, !self.done, !ticket.cancelled else { return }
                switch event {
                case .audio(let chunk):
                    let elapsed = self.seconds - self.generationAt
                    if self.first == nil { self.first = elapsed }
                    self.buffered = max(self.buffered,elapsed-Double(self.samples.count)/24000/1.25)
                    self.samples.append(contentsOf:chunk)
                case .finished: self.finish(error:nil)
                case .failure(let failure): self.finish(error:failure)
                }
            }
        } catch { finish(error:(error as? SerenaFailure) ?? .unavailable) }
    }
    func cancel() { if started && !done { finish(error:.stopped) } }
    private func finish(error:SerenaFailure?) {
        guard !done else { return }
        deadline?.cancel()
        ticket.cancel()
        var failure = error
        var result: [String:Any] = [
            "build":Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "elapsed":seconds-startedAt
        ]
        if let id = CommandLine.arguments.first(where:{ $0.hasPrefix("--probe-id=") }),
           let value = UUID(uuidString:String(id.dropFirst("--probe-id=".count))) {
            result["probe"] = value.uuidString
        }
        let shortcut = Bundle.main.object(forInfoDictionaryKey:"IrisDotShortcut") as? String ?? ""
        result["dotPreset"] = !shortcut.contains("$(") && DotLink.run(shortcut) != nil
        if failure == nil {
            do {
                guard let first, samples.count>4800 else { throw SerenaFailure.empty }
                result["loaded"] = generationAt-startedAt
                result["first"] = first
                result["initialBuffer"] = buffered
                result["sourceDuration"] = Double(samples.count)/24000
                let output = try rendered(samples)
                result["duration"] = Double(output.count)/24000
                let url = URL.cachesDirectory.appendingPathComponent("SerenaCheck.f32")
                try output.withUnsafeBytes { try Data($0).write(to:url,options:[.atomic,.completeFileProtection]) }
                status = String(iris:"02 Serena ready · 1.25×")
            } catch {
                failure = (error as? SerenaFailure) ?? .stopped
            }
        }
        if let failure { status = failure.explanation }
        result["ok"] = failure == nil
        result["status"] = status
        if let data = try? JSONSerialization.data(withJSONObject:result,options:.sortedKeys) {
            try? data.write(to:URL.cachesDirectory.appendingPathComponent("SerenaCheck.json"),options:[.atomic,.completeFileProtection])
        }
        samples.removeAll()
        done = true
        SerenaWorker.shared.unload()
    }

    private func rendered(_ samples:[Float]) throws -> [Float] {
        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1),
              let out = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:480) else { throw SerenaFailure.unavailable }
        try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:480)
        let output = try SerenaOutput(engine:engine,speed:.brisk)
        engine.prepare()
        try engine.start()
        defer { output.reset(); engine.stop() }
        for offset in stride(from:0,to:samples.count,by:24000) {
            guard output.schedule(Array(samples[offset..<min(offset+24000,samples.count)]),completion:{}) else {
                throw SerenaFailure.stopped
            }
        }
        var waveform = [Float]()
        for _ in 0..<(samples.count/600+14) {
            if try engine.renderOffline(480,to:out) == .success, let channel = out.floatChannelData?[0] {
                waveform.append(contentsOf:UnsafeBufferPointer(start:channel,count:Int(out.frameLength)))
            }
        }
        guard waveform.allSatisfy({$0.isFinite}), waveform.contains(where:{abs($0)>0.015}) else {
            throw SerenaFailure.empty
        }
        return waveform
    }
}

struct SerenaCheckView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var check = SerenaCheck()
    let open: ()->Void
    var body: some View {
        VStack(alignment:.leading,spacing:22) {
            Wordmark()
            BookRule()
            Spacer()
            Text(check.status).font(.title2)
            Text("Silent local check. Uses a preset sentence with no mic, camera or GPT.")
                .font(.subheadline).foregroundStyle(Color.subtleInk)
            Spacer()
            if check.done {
                Button(action:open) { ActionLabel(label:String(iris:"Open Iris")) }.buttonStyle(SoftPress())
            } else { ProgressView() }
        }.padding(28).foregroundStyle(Color.ink).background(Color.paper)
            .task(id:phase) {
                if phase == .active { await check.run() }
                else if phase == .background { check.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                check.cancel()
            }
    }
}
