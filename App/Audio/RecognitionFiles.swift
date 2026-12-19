import Foundation
import CryptoKit

struct RecognitionFiles:Sendable {
    let directory:URL
    init(directory:URL = URL.applicationSupportDirectory.appendingPathComponent("Iris-Recognition",isDirectory:true)) {
        self.directory = directory
    }
    func path(for file:RecognitionAsset) -> URL { directory.appendingPathComponent(file.file) }
    func folder(_ model:RecognitionChoice) -> URL {
        directory.appendingPathComponent(model.rawValue,isDirectory:true)
    }
    func present(_ asset:RecognitionAsset) -> Bool {
        guard let info = try? path(for:asset).resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]) else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true && info.fileSize.map(Int64.init) == asset.bytes
    }
    func installed(_ choice:RecognitionChoice) -> Bool { choice.assets.allSatisfy(present) }
    func requiredBytes(_ choice:RecognitionChoice) -> Int64 {
        choice.assets.filter { !present($0) }.reduce(0){$0 + $1.bytes}
    }
    func verified(_ asset:RecognitionAsset, file:URL, cancelled:()->Bool) throws {
        let meta = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true,
              meta.fileSize.map(Int64.init) == asset.bytes else { throw WhisperProblem.model }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var sha = SHA256()
        while let piece = try handle.read(upToCount:1024*1024),!piece.isEmpty {
            if cancelled() { throw CancellationError() }
            sha.update(data:piece)
        }
        guard sha.finalize().map({String(format:"%02x",$0)}).joined() == asset.sha256 else { throw WhisperProblem.model }
    }
    func verify(_ choice:RecognitionChoice,cancelled:()->Bool) throws {
        for asset in choice.assets {
            guard present(asset) else { throw WhisperProblem.model }
            try verified(asset,file:path(for:asset),cancelled:cancelled)
        }
    }

    func remove(_ model:RecognitionChoice) throws {
        guard model != .system else { return }
        let manager = FileManager.default
        let file = model.asset.map(path(for:)) ?? folder(model)
        if manager.fileExists(atPath:file.path) { try manager.removeItem(at:file) }
        if present(.detector) && !RecognitionChoice.allCases.contains(where:{ $0 != .system && installed($0) }) {
            try manager.removeItem(at:path(for:.detector))
        }
    }

    func install(_ choice:RecognitionChoice,progress:@escaping @Sendable (Double)->Void) async throws {
        var folder = directory
        let manager = FileManager.default
        try manager.createDirectory(at:folder,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 900
        let session = URLSession(configuration:config)
        defer { session.finishTasksAndInvalidate() }
        let total = Double(choice.assets.reduce(Int64(0)){$0 + $1.bytes})
        var finished:Int64 = 0
        for file in choice.assets {
            try Task.checkCancellation()
            let local = path(for:file)
            if present(file) {
                do {
                    try verified(file,file:local,cancelled:{Task.isCancelled})
                    finished += file.bytes
                    progress(Double(finished)/total)
                    continue
                } catch is CancellationError { throw CancellationError() }
                catch { /* Recover from a corrupt cache, replacing only after verification. */ }
            }
            let before = finished
            let observer = RecognitionTransfer(limit:file.bytes) { bytes in
                progress(Double(before+bytes)/total)
            }
            let (download,response) = try await session.download(from:file.url,delegate:observer)
            defer { try? manager.removeItem(at:download) }
            guard response.url?.scheme == "https", (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw WhisperProblem.model
            }
            try verified(file,file:download,cancelled:{Task.isCancelled})
            try Task.checkCancellation()
            try manager.createDirectory(at:local.deletingLastPathComponent(),withIntermediateDirectories:true)
            if manager.fileExists(atPath:local.path) {
                _ = try manager.replaceItemAt(local,withItemAt:download)
            } else { try manager.moveItem(at:download,to:local) }
            finished += file.bytes
            progress(Double(finished)/total)
        }
    }
}

private final class RecognitionTransfer:NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let limit:Int64
    private let update:@Sendable (Int64)->Void
    private var observation:NSKeyValueObservation?
    init(limit:Int64,update:@escaping @Sendable(Int64)->Void) { self.limit = limit; self.update = update }
    func urlSession(_ session:URLSession,didCreateTask task:URLSessionTask) {
        let limit = limit, update = update
        observation = task.observe(\.countOfBytesReceived,options:[.new]) { task,_ in
            let bytes = task.countOfBytesReceived
            guard bytes <= limit else { task.cancel(); return }
            update(bytes)
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable(URLRequest?)->Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}
