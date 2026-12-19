import Foundation
import CryptoKit
import Security

extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }
    init?(url64 raw: String) {
        var normal = raw.replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        normal += String(repeating: "=", count: (4 - normal.count % 4) % 4)
        self.init(base64Encoded: normal)
    }
}

enum PlanConfig {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let authorize = issuer + "/api/accounts/authorize"
    static let token = issuer + "/api/accounts/oauth/token"
    static let revoke = issuer + "/api/accounts/oauth/revoke"
    static let keys = issuer + "/.well-known/jwks.json"
    static let dynamic = "dynamic_agent_client"
    static let grant = "chatgpt.tokens.use.direct"
    static let scope = "openid profile email offline_access resource.invoke " + grant
    static let callback = "/auth/callback"
    static let usage = URL(string: "https://chatgpt.com/settings/usage")!
    static func form(_ values: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.~")
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return values.sorted { $0.key < $1.key }.map { encode($0.key) + "=" + encode($0.value) }.joined(separator: "&")
    }
    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AppIssue(String(iris:"Couldn’t start secure sign-in. Reopen Iris."))
        }
        return Data(bytes).url64
    }
}

struct LoginAttempt: Sendable {
    let state: String
    let nonce: String
    let verifier: String
    let port: UInt16
    let hostID: String
    let registered: String?
    var redirect: String { "http://127.0.0.1:\(port)" + PlanConfig.callback }
    var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).url64 }

    init(hostID: String, port: UInt16, registered: String? = nil) throws {
        state = try PlanConfig.random()
        nonce = try PlanConfig.random()
        verifier = try PlanConfig.random()
        self.hostID = hostID
        self.port = port
        self.registered = registered
    }

    func url(consent: Bool = false) throws -> URL {
        var query = [
            "client_id": registered ?? PlanConfig.dynamic,
            "ext_agent_host_id": hostID, "redirect_uri": redirect, "response_type": "code",
            "state": state, "nonce": nonce, "code_challenge": challenge, "code_challenge_method": "S256",
            "scope": PlanConfig.scope, "resource": PlanConfig.resource
        ]
        if registered == nil { query["agent_name_hint"] = "Iris" }
        if consent { query["prompt"] = "consent" }
        guard let result = URL(string: PlanConfig.authorize + "?" + PlanConfig.form(query)) else {
            throw AppIssue(String(iris:"Couldn’t create a sign-in request."))
        }
        return result
    }

    // Ignore unrelated requests without consuming a login attempt. Only a matching
    // state can terminate the pending session, including on access_denied.
    func validate(_ request: String) -> Result<CodeGrant, AppIssue>? {
        let lines = request.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let fields = first.split(separator: " ")
        guard fields.count == 3, fields[0] == "GET", fields[2].hasPrefix("HTTP/1."),
              fields[1].hasPrefix(PlanConfig.callback + "?"),
              lines.filter({ $0.lowercased().hasPrefix("host:") }).map({ $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }) == ["127.0.0.1:\(port)"],
              let parsed = URLComponents(string: String(fields[1])), parsed.fragment == nil,
              let items = parsed.queryItems, Set(items.map(\.name)).count == items.count else { return nil }
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard query["state"] == state else { return nil }
        if let iss = query["iss"], iss != PlanConfig.issuer { return .failure(AppIssue(String(iris:"Unexpected sign-in source."))) }
        if query["error"] != nil { return .failure(AppIssue(String(iris:"ChatGPT authorization was interrupted. Try again."))) }
        guard let client = query["client_id"] ?? registered, !client.isEmpty, client.count < 512,
              client != PlanConfig.dynamic, registered == nil || registered == client,
              let code = query["code"], !code.isEmpty else {
            return .failure(AppIssue(String(iris:"No valid authorization received. Sign in again.")))
        }
        return .success(CodeGrant(client: client, code: code))
    }

    func exchange(_ grant: CodeGrant) -> [String:String] {
        ["client_id": grant.client, "code": grant.code, "code_verifier": verifier, "resource": PlanConfig.resource,
         "grant_type": "authorization_code", "redirect_uri": redirect]
    }
}

struct CodeGrant: Sendable, Equatable {
    let client: String
    let code: String
}

struct Identity: Sendable, Equatable {
    let subject: String
    let email: String?
}

struct OpenID {
    struct SetOfKeys: Decodable, Sendable {
        let keys: [RSA]
        struct RSA: Decodable, Sendable {
            let kid: String
            let kty: String
            let n: String?
            let e: String?
            let use: String?
            let alg: String?
        }
    }

    private static func der(_ tag: UInt8, _ payload: Data) -> Data {
        var length = payload.count
        var octets: [UInt8] = []
        while length > 0 { octets.insert(UInt8(length & 255), at: 0); length >>= 8 }
        let size = payload.count < 128 ? [UInt8(payload.count)] : [UInt8(128 + octets.count)] + octets
        return Data([tag] + size) + payload
    }
    private static func integer(_ data: Data) -> Data {
        der(0x02, (data.first ?? 0) >= 128 ? Data([0]) + data : data)
    }

    static func check(token: String, keys: SetOfKeys, client: String, nonce: String?,
                      now: Date = Date()) throws -> Identity {
        let invalid = AppIssue(String(iris:"Couldn’t verify your ChatGPT identity. Check the clock and reconnect."))
        let pieces = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard token.utf8.count < 65536, pieces.count == 3,
              let header = Data(url64: pieces[0]),
              let jwt = try? JSONSerialization.jsonObject(with: header) as? [String:Any],
              jwt["alg"] as? String == "RS256", jwt["crit"] == nil,
              let kid = jwt["kid"] as? String, !kid.isEmpty,
              let jwk = keys.keys.first(where: { $0.kid == kid && $0.kty == "RSA" }),
              jwk.use == nil || jwk.use == "sig", jwk.alg == nil || jwk.alg == "RS256",
              let modulus = Data(url64: jwk.n ?? ""), (256...1024).contains(modulus.count),
              let exponent = Data(url64: jwk.e ?? ""), (1...8).contains(exponent.count),
              let signature = Data(url64: pieces[2]) else { throw invalid }
        let rsa = der(0x30, integer(modulus) + integer(exponent))
        let attrs = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        let signed = Data((pieces[0] + "." + pieces[1]).utf8)
        guard let key = SecKeyCreateWithData(rsa as CFData, attrs, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil),
              let data = Data(url64: pieces[1]),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
              claims["iss"] as? String == PlanConfig.issuer,
              nonce == nil || claims["nonce"] as? String == nonce,
              let sub = claims["sub"] as? String, !sub.isEmpty,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970,
              let issued = claims["iat"] as? Double, issued <= now.timeIntervalSince1970 + 60,
              (claims["nbf"] as? Double ?? 0) <= now.timeIntervalSince1970 + 60 else { throw invalid }
        let audience = (claims["aud"] as? [String]) ?? [(claims["aud"] as? String) ?? ""]
        guard audience.contains(client),
              (audience.count == 1 || claims["azp"] as? String == client),
              (claims["azp"] == nil || claims["azp"] as? String == client) else { throw invalid }
        return Identity(subject: sub, email: claims["email"] as? String)
    }
}

struct TokenReply: Decodable, Sendable {
    let access_token: String
    let refresh_token: String?
    let id_token: String?
    let expires_in: TimeInterval
    let scope: String?
    let token_type: String?
    let earliest_refresh_at: Double?
}

extension TokenReply {
    enum Fields: String, CodingKey {
        case access_token, refresh_token, id_token, expires_in, scope, token_type, earliest_refresh_at
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Fields.self)
        access_token = try values.decodeIfPresent(String.self,forKey:.access_token) ?? ""
        refresh_token = try values.decodeIfPresent(String.self,forKey:.refresh_token)
        id_token = try values.decodeIfPresent(String.self,forKey:.id_token)
        scope = try values.decodeIfPresent(String.self,forKey:.scope)
        token_type = try values.decodeIfPresent(String.self,forKey:.token_type)
        expires_in = try values.decodeIfPresent(Double.self,forKey:.expires_in) ?? 0
        let text = try? values.decode(String.self,forKey:.earliest_refresh_at)
        let seconds = (try? values.decode(Double.self,forKey:.earliest_refresh_at))
            ?? text.flatMap(Double.init)
            ?? text.flatMap { ISO8601DateFormatter().date(from:$0)?.timeIntervalSince1970 }
        earliest_refresh_at = seconds.map { $0 > 10_000_000_000 ? $0 / 1000 : $0 }
    }
}

struct SessionTokens: Codable, Sendable {
    var access: String
    var refresh: String?
    var until: Date
    var earliest: Date?
    var plan: Bool

    init(_ reply: TokenReply, previous: SessionTokens? = nil, now: Date = Date()) throws {
        if let scope = reply.scope {
            plan = scope.split(whereSeparator: \.isWhitespace).contains(Substring(PlanConfig.grant))
        } else { plan = previous?.plan ?? false }
        guard !plan || (reply.token_type?.lowercased() == "bearer" && !reply.access_token.isEmpty && reply.expires_in > 0) else {
            throw AppIssue(String(iris:"Invalid sign-in response. Try again."),pause:true)
        }
        access = reply.access_token
        refresh = reply.refresh_token ?? previous?.refresh
        until = now.addingTimeInterval(reply.expires_in)
        earliest = reply.earliest_refresh_at.map { Date(timeIntervalSince1970: $0) }
    }
    func needsRefresh(_ now: Date) -> Bool {
        until.timeIntervalSince(now) < 120 && (earliest ?? .distantPast) <= now
    }
}
