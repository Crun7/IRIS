import Foundation
import Security

/// Where a Live session is created. Media always flows directly between the
/// iPhone and OpenAI; only the one-time SDP exchange goes through here.
enum LiveConnector: Equatable, Sendable {
    /// Your own small relay holds the OpenAI key (recommended for anyone
    /// sharing a build). The phone keeps only a relay token.
    case relay(URL, token: String)
    /// An OpenAI project key stored in this iPhone's Keychain. For a personal
    /// build only: use a restricted project key with a monthly budget.
    case direct(key: String)

    static let openAI = URL(string: "https://api.openai.com/v1/live/sessions")!

    static func load() -> LiveConnector? {
        let store = LiveKeychain()
        if let relay = UserDefaults.standard.string(forKey: "live.relay").flatMap(URL.init(string:)),
           relay.scheme == "https", let token = store.read("relayToken"), !token.isEmpty {
            return .relay(relay, token: token)
        }
        if let key = store.read("apiKey"), Self.plausibleKey(key) { return .direct(key: key) }
        return nil
    }

    static func save(relay: URL, token: String) {
        UserDefaults.standard.set(relay.absoluteString, forKey: "live.relay")
        LiveKeychain().write("relayToken", token)
        LiveKeychain().delete("apiKey")
    }
    static func save(key: String) {
        LiveKeychain().write("apiKey", key)
        UserDefaults.standard.removeObject(forKey: "live.relay")
        LiveKeychain().delete("relayToken")
    }
    static func forget() {
        LiveKeychain().delete("apiKey")
        LiveKeychain().delete("relayToken")
        UserDefaults.standard.removeObject(forKey: "live.relay")
    }

    static func plausibleKey(_ value: String) -> Bool {
        value.hasPrefix("sk-") && (20...512).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }
    static func plausibleRelay(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    var label: String {
        switch self {
        case .relay(let url, _): return url.host ?? "relay"
        case .direct: return String(iris: "API key on this iPhone")
        }
    }

    /// One POST, no retries and no redirects, so a failure never bills twice.
    func exchange(_ body: Data, video: Bool) async throws -> LiveAnswer {
        var request: URLRequest
        switch self {
        case .relay(let url, let token):
            request = URLRequest(url: url)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        case .direct(let key):
            request = URLRequest(url: Self.openAI)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw LiveFailure.network }
        return try LiveAnswer.parse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, video: video)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// This-device-only Keychain items: never synced or restored from a backup.
struct LiveKeychain {
    private let service = "iris.live"
    func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func write(_ account: String, _ value: String) {
        delete(account)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(query as CFDictionary, nil)
    }
    func delete(_ account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}
