import Foundation
import Security

/// Optional client for a user-owned uezo/dots-bridge 0.6 installation.
/// This credential is unrelated to the user's ChatGPT plan authorization.
struct RelayAccess:Codable,Equatable,Sendable {
    let origin:URL
    let key:String
    let channel:String
    let subscription:String

    init(site:String, key:String, channel:String, subscription:String = "") throws {
        let url = site.trimmingCharacters(in:.whitespacesAndNewlines)
        let channel = channel.trimmingCharacters(in:.whitespacesAndNewlines)
        let token = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let endpoint = URLComponents(string:url), endpoint.scheme?.lowercased() == "https",
              let host = endpoint.host, !host.isEmpty, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil, ["","/"].contains(endpoint.path),
              let origin = endpoint.url, !url.contains("\\"),
              (1...2048).contains(token.utf8.count),
              token.utf8.allSatisfy({(33...126).contains($0)}),
              channel.range(of:#"^[A-Za-z0-9_.-]{1,128}$"#,options:.regularExpression) != nil else {
            throw AppIssue(String(iris:"Enter only the HTTPS origin, your bridge key and a channel."))
        }
        self.origin = origin
        self.key = token
        self.channel = channel
        self.subscription = subscription
    }
    var label:String { origin.absoluteString+" · "+channel }
}

struct RelayTicket:Sendable {
    let id:UUID
    let text:String
    var request:String?
    var sequence = 0
    init(_ text:String) { self.id = UUID(); self.text = text }
    var identifier:String { id.uuidString.lowercased() }
}

enum RelayVault {
    private static func query(_ scope:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Iris")+".dot-bridge.v1",
         kSecAttrAccount as String:scope, kSecAttrSynchronizable as String:false]
    }
    static func read(_ scope:String) -> RelayAccess? {
        var query = query(scope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess, let data = result as? Data,
              let value = try? JSONDecoder().decode(RelayAccess.self,from:data), !value.subscription.isEmpty else { return nil }
        return try? RelayAccess(site:value.origin.absoluteString,key:value.key,channel:value.channel,subscription:value.subscription)
    }
    static func write(_ access:RelayAccess?, scope:String) throws {
        let lookup = query(scope)
        let status:OSStatus
        if let access {
            let fields:[String:Any] = [
                kSecValueData as String:try JSONEncoder().encode(access),
                kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            let changed = SecItemUpdate(lookup as CFDictionary,fields as CFDictionary)
            status = changed == errSecItemNotFound ?
                SecItemAdd(lookup.merging(fields){ _,new in new } as CFDictionary,nil) : changed
        } else {
            status = SecItemDelete(lookup as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else { throw AppIssue(String(iris:"Couldn’t update bridge access. Unlock this iPhone and try again.")) }
    }
}

enum RelayPhase:Equatable,Sendable {
    case queued, accepted, progress(String), reply(String), cancelled, expired, failed
    var terminal:Bool {
        switch self {
        case .reply,.cancelled,.expired,.failed: true
        default: false
        }
    }
}

private final class RelaySessionDelegate:NSObject,URLSessionTaskDelegate,Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?)->Void) {
        completionHandler(nil)
    }
}

struct DotRelay:Sendable {
    private let session:URLSession
    private let policy = RelaySessionDelegate()
    init(configuration:URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        session = URLSession(configuration:configuration)
    }

    private func load(_ path:String, access:RelayAccess, payload:Data? = nil,
                      after:Int? = nil) async throws -> [String:Any] {
        var url = access.origin.appending(path:"api/"+path)
        if let after {
            url.append(queryItems:[URLQueryItem(name:"after",value:String(after)),URLQueryItem(name:"limit",value:"20")])
        }
        var request = URLRequest(url:url)
        request.httpMethod = payload == nil ? "GET" : "POST"
        request.setValue("Bearer "+access.key,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if let payload {
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = payload
        }
        try Task.checkCancellation()
        let (bytes,response) = try await session.bytes(for:request,delegate:policy)
        defer { if bytes.task.state == .running { bytes.task.cancel() } }
        guard let http = response as? HTTPURLResponse, response.url == url,
              http.statusCode == (payload == nil ? 200 : 202), response.expectedContentLength < 524_288 else {
            throw AppIssue(String(iris:"Check your bridge address, key and active subscription."))
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 524_288 else { throw Self.invalid }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw Self.invalid }
        return object
    }

    private static var invalid:AppIssue { AppIssue(String(iris:"Bridge response did not match this task.")) }

    func verify(_ access:RelayAccess) async throws -> RelayAccess {
        let body = try await load("subscriptions",access:access)
        let matches = (body["subscriptions"] as? [[String:Any]])?.filter { ($0["channel"] as? String) == access.channel }
        guard let matches, matches.count == 1, let id = matches[0]["id"] as? String, (1...128).contains(id.utf8.count),
              id.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw AppIssue(String(iris:"Select a channel with exactly one active Dot subscription."))
        }
        return try RelayAccess(site:access.origin.absoluteString,key:access.key,channel:access.channel,subscription:id)
    }

    func check(_ ticket:RelayTicket, access:RelayAccess) async throws -> (RelayTicket,RelayPhase) {
        guard !access.subscription.isEmpty, (1...16_000).contains(ticket.text.count) else { throw Self.invalid }
        var updated = ticket
        let result:[String:Any]
        if let id = ticket.request {
            guard Self.validID(id) else { throw Self.invalid }
            result = try await load("messages/"+id,access:access)
        } else {
            let body:[String:Any] = ["text":ticket.text,"channel":access.channel,"subscription_id":access.subscription,
                "idempotency_key":ticket.identifier,"metadata":["source":"iris","iris_task":ticket.identifier]]
            result = try await load("messages",access:access,payload:JSONSerialization.data(withJSONObject:body))
        }
        guard let id = result["request_id"] as? String, Self.validID(id),
              ticket.request == nil || ticket.request == id, result["channel"] as? String == access.channel,
              result["subscription_id"] as? String == access.subscription,
              (result["metadata"] as? [String:Any])?["iris_task"] as? String == ticket.identifier,
              result["text"] as? String == ticket.text else { throw Self.invalid }
        updated.request = id
        switch result["reply_status"] as? String {
        case "replied":
            guard let text = result["reply"] as? String, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  text.count <= 64_000 else { throw Self.invalid }
            return (updated,.reply(text))
        case "expired": return (updated,.expired)
        case "cancelled": return (updated,.cancelled)
        case "pending": break
        default: throw Self.invalid
        }
        switch result["delivery_status"] as? String {
        case "queued","delivering": return (updated,.queued)
        case "cancelled": return (updated,.cancelled)
        case "failed": return (updated,.failed)
        case "accepted":
            // Once an id is known a later refresh is always GET, never a resend.
            guard ticket.request != nil else { return (updated,.accepted) }
            let body = try await load("messages/"+id+"/responses",access:access,after:ticket.sequence)
            guard let messages = body["messages"] as? [[String:Any]], messages.count <= 20 else { throw Self.invalid }
            var phase:RelayPhase = .accepted
            for item in messages {
                guard let n = item["sequence"] as? Int, n > updated.sequence,
                      item["request_id"] as? String == id,item["channel"] as? String == access.channel,
                      let kind = item["kind"] as? String, ["progress","reply","cancel"].contains(kind),
                      let text = item["text"] as? String else { throw Self.invalid }
                updated.sequence = n
                // Always confirm final / cancelled status on the main resource.
                if kind == "progress", !text.isEmpty { phase = .progress(String(text.prefix(800))) }
            }
            return (updated,phase)
        default: throw Self.invalid
        }
    }

    private static func validID(_ id:String) -> Bool {
        id.range(of:#"^req_[a-zA-Z0-9_-]{1,112}$"#,options:.regularExpression) != nil &&
            id.rangeOfCharacter(from:.controlCharacters) == nil
    }
}
