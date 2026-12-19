import CryptoKit
import Foundation

/// An explicit, text-only checkpoint. Images and account credentials are not
/// Codable through this type; callers must never write the live dialogue to disk.
struct Checkpoint: Identifiable, Codable, Equatable {
    struct Line: Codable, Equatable {
        let question: String
        let answer: String
        let source: VisionSource
        // Older encrypted checkpoints predate the keyboard marker.
        let typed: Bool?
    }
    let id: UUID
    let updated: Date
    let lines: [Line]
    var title: String
    init(id: UUID = UUID(), title: String, dialogue: Dialogue, at date: Date = Date()) {
        self.id = id
        self.updated = date
        self.lines = dialogue.transcript.map { Line(question:$0.question,answer:$0.answer,source:$0.source,typed:$0.typed ? true : nil) }
        let value = title.trimmingCharacters(in:.whitespacesAndNewlines)
        self.title = String((value.isEmpty ? lines.first?.question ?? String(iris:"Untitled chat") : value).prefix(44))
    }
    func restore() -> Dialogue {
        var d = Dialogue()
        for item in lines {
            d.append(Exchange(question:item.question,answer:item.answer,source:item.source,typed:item.typed == true))
        }
        return d
    }
}

struct SessionArchive {
    let folder: URL
    let scope: String
    let key: SymmetricKey

    static func scope(client: String, subject: String) -> String {
        Data(SHA256.hash(data:Data((client + "\u{0}" + subject).utf8))).url64
    }
    init(parent: URL, scope: String, key: SymmetricKey) throws {
        guard scope.count == 43, scope.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw AppIssue(String(iris:"Account not found."))
        }
        var folder = parent.appendingPathComponent(scope, isDirectory:true)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        #if os(iOS)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        #endif
        self.folder = folder
        self.scope = scope
        self.key = key
    }
    private func path(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("sj")
    }
    private func aad(_ id: UUID) -> Data { Data(("iris-checkpoint-v1:" + scope + ":" + id.uuidString).utf8) }

    func save(_ item: Checkpoint) throws {
        guard !item.lines.isEmpty else { throw AppIssue(String(iris:"No chat to save yet.")) }
        let data = try JSONEncoder().encode(item)
        let box = try AES.GCM.seal(data,using:key,authenticating:aad(item.id))
        guard let encrypted = box.combined else { throw AppIssue(String(iris:"Encryption failed.")) }
        #if os(iOS)
        try encrypted.write(to:path(item.id),options:[.atomic,.completeFileProtection])
        #else
        try encrypted.write(to:path(item.id),options:.atomic)
        #endif
        let roundtrip = try load(item.id)
        guard roundtrip == item else { throw AppIssue(String(iris:"Couldn’t verify the saved copy. Try again.")) }
    }
    func load(_ id: UUID) throws -> Checkpoint {
        let ciphertext = try Data(contentsOf:path(id))
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined:ciphertext), using:key, authenticating:aad(id))
        let item = try JSONDecoder().decode(Checkpoint.self,from:data)
        guard item.id == id else { throw AppIssue(String(iris:"Invalid local chat identifier.")) }
        return item
    }
    func list() throws -> (items:[Checkpoint], unreadable:Int) {
        let urls = try FileManager.default.contentsOfDirectory(at:folder, includingPropertiesForKeys:nil)
        var items: [Checkpoint] = []
        var failed = 0
        for file in urls where file.pathExtension == "sj" {
            guard let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent) else { continue }
            do { items.append(try load(id)) } catch { failed += 1 }
        }
        return (items.sorted { $0.updated > $1.updated },failed)
    }
    func delete(_ id: UUID) throws { try FileManager.default.removeItem(at:path(id)) }
}
