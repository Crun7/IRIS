import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ChatModel: Codable, Identifiable, Equatable, Sendable {
    var id: String { slug }
    let slug: String
    let display_name: String
    let visibility: String
    var input_modalities: [String]?
    var efforts: [String]?
    var canSee: Bool { input_modalities?.contains("image") ?? true }
}

struct SessionInvalidated: Error, Sendable {}

struct ChatService: Sendable {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 100
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    let session: URLSession
    init(session: URLSession = ChatService.session) { self.session = session }

    private func form(_ endpoint: String, _ fields: [String:String]) -> URLRequest {
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(PlanConfig.form(fields).utf8)
        return request
    }

    func token(fields: [String:String]) async throws -> TokenReply {
        let (data, response) = try await session.data(for: form(PlanConfig.token,fields))
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            let http = (response as? HTTPURLResponse)?.statusCode ?? 0
            if fields["grant_type"] == "refresh_token", (400...499).contains(http),
               let code = issueCode(data), ["invalid_grant","invalid_refresh_token","token_expired",
                  "refresh_token_expired","refresh_token_invalidated","refresh_token_reused"].contains(code) {
                throw SessionInvalidated()
            }
            if http == 400 {
                throw AppIssue(String(iris:"Sign-in expired or invalid. Reconnect ChatGPT."),pause:true)
            }
            throw AppIssue(String(iris:"ChatGPT sign-in is unavailable. Try again later."))
        }
        return try JSONDecoder().decode(TokenReply.self, from: data)
    }

    func verify(_ idToken: String, client: String, nonce: String?) async throws -> Identity {
        let (data, response) = try await session.data(from: URL(string: PlanConfig.keys)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AppIssue(String(iris:"Couldn’t verify sign-in. Check your connection and retry."))
        }
        let keys = try JSONDecoder().decode(OpenID.SetOfKeys.self, from: data)
        return try OpenID.check(token: idToken, keys: keys, client: client, nonce: nonce)
    }

    func revoke(_ refresh: String, client: String) async -> Bool {
        var request = form(PlanConfig.revoke, ["token": refresh, "client_id": client, "token_type_hint": "refresh_token"])
        request.timeoutInterval = 6
        for attempt in 0...1 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            if let (_, response) = try? await session.data(for: request),
               let status = (response as? HTTPURLResponse)?.statusCode {
                if status == 200 { return true }
                if status < 500 { return false }
            }
        }
        return false
    }

    func models(access: String) async throws -> [ChatModel] {
        var request = URLRequest(url: URL(string: PlanConfig.resource + "/models")!)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppIssue.http(status, code: issueCode(data)) }
        let object = try JSONSerialization.jsonObject(with:data) as? [String:Any]
        let entries = object?["models"] as? [Any] ?? []
        var seen = Set<String>()
        let list = entries.compactMap { value -> ChatModel? in
            guard let model = value as? [String:Any], model["visibility"] as? String == "list",
                  let slug = model["slug"] as? String, (1...200).contains(slug.count),
                  let name = model["display_name"] as? String, (1...200).contains(name.count),
                  seen.insert(slug).inserted else { return nil }
            let capabilities = model["supported_reasoning_levels"] ?? model["supported_reasoning_efforts"]
            let efforts = (capabilities as? [Any])?.compactMap { row -> String? in
                if let name = row as? String { return name }
                let item = row as? [String:Any]
                return item?["effort"] as? String ?? item?["reasoning_effort"] as? String
            }
            return ChatModel(slug:slug, display_name:name, visibility:"list",input_modalities:model["input_modalities"] as? [String],
                             efforts:efforts)
        }
        guard !list.isEmpty else { throw AppIssue(String(iris:"No models are available for this account. Check plan access in ChatGPT.")) }
        return list
    }

    private func issueCode(_ data: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any]
        return (json?["error"] as? [String:Any])?["code"] as? String ?? json?["error"] as? String
    }

    func answer(_ question: Question, model: String, access: String, effort:String? = nil,
                deliver: @Sendable @escaping (String) async -> Void) async throws -> String {
        var request = URLRequest(url: URL(string: PlanConfig.resource + "/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try question.request(model:model,effort:effort)
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { if bytes.task.state == .running { bytes.task.cancel() } }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes {
                if data.count >= 8192 { break }
                data.append(byte)
            }
            if status == 400, let info = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
               let detail = info["error"] as? [String:Any],
               ((detail["param"] as? String)?.contains("reasoning") == true ||
                 (detail["message"] as? String)?.contains("reasoning.effort") == true) {
                throw AppIssue(String(iris:"This model rejected the reasoning level. Select Model default in Settings → ChatGPT."))
            }
            throw AppIssue.http(status, code: issueCode(data))
        }
        var stream = ReplyStream()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let item = try stream.line(line)
            if case .text(let delta) = item { await deliver(delta) }
            if stream.complete { break }
        }
        try Task.checkCancellation()
        return try stream.result()
    }
}
