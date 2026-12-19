import Foundation
import Security
import SwiftUI
import CryptoKit

struct Profile: Codable, Identifiable {
    let id: String // issued OAuth client ID
    let subject: String
    var label: String
    var tokens: SessionTokens?
    var preferred: String?
    var manualChoice: InferenceChoice?
    var measuredChoice: InferenceChoice?
}

struct SavedLogins: Codable {
    var host = "urn:uuid:" + UUID().uuidString.lowercased()
    var profiles: [Profile] = []
    var active: String?
    var seenWelcome = false
}

enum Vault {
    static func archiveKey(_ scope:String) throws -> SymmetricKey {
        var base = key
        base[kSecAttrAccount as String] = "archive-v1-" + scope
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&value)
        if status == errSecItemNotFound {
            let key = SymmetricKey(size:.bits256)
            base[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            base[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            let added = SecItemAdd(base as CFDictionary,nil)
            guard added == errSecSuccess else { throw problem(added) }
            return key
        }
        guard status == errSecSuccess, let data = value as? Data, data.count == 32 else { throw problem(status) }
        return SymmetricKey(data:data)
    }
    static func problem(_ status: OSStatus) -> AppIssue {
        switch status {
        case errSecInteractionNotAllowed, errSecAuthFailed:
            return AppIssue(String(iris:"Keychain is locked. Unlock your iPhone and try again."))
        case errSecMissingEntitlement:
            return AppIssue(String(iris:"This build cannot access Keychain. Check signing and reinstall Iris."))
        default:
            return AppIssue(String(format:String(iris:"Keychain is unavailable (%lld). Try again later."),Int64(status)))
        }
    }
    static let key: [String:Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Iris") + ".account",
        kSecAttrAccount as String: "local-v1",
        kSecAttrSynchronizable as String: false
    ]
    static func load() throws -> SavedLogins {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            let empty = SavedLogins()
            try save(empty)
            return empty
        }
        guard status == errSecSuccess, let data = result as? Data else { throw problem(status) }
        return try JSONDecoder().decode(SavedLogins.self, from: data)
    }
    static func save(_ record: SavedLogins) throws {
        let value = try JSONEncoder().encode(record)
        let fields: [String:Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(key.merging(fields) { _,new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw problem(status) }
    }
}

@MainActor
final class Account: ObservableObject {
    struct Row: Identifiable {
        let id: String
        var label: String
        var active: Bool
        var hasSession: Bool
    }
    @Published private(set) var rows: [Row] = []
    @Published private(set) var models: [ChatModel] = []
    @Published private(set) var chosen: ChatModel?
    @Published private(set) var selection: InferenceChoice?
    @Published private(set) var automatic = true
    var measured: InferenceChoice? { saved.profiles.first { $0.id == saved.active }?.measuredChoice }

    @Published private(set) var busy: String?
    @Published private(set) var plan = false
    @Published var notice: String?
    @Published var welcome = false
    @Published var signed = false
    @Published var connectionCheck: String?
    private var saved = SavedLogins()
    private var canSave = false
    #if DEBUG && targetEnvironment(simulator)
    private var inMemoryOnly = false
    #endif
    private var renewing: Task<SessionTokens,Error>?
    private var revision = UUID()
    private var browser: BrowserLogin?
    private var service = ChatService()
    private(set) var signedScope: String?
    var didChangeScope: ((String?, String?, Bool) -> Void)?
    var allowsLiveContext:Bool {
        #if DEBUG && targetEnvironment(simulator)
        return !inMemoryOnly
        #else
        return true
        #endif
    }
    var isWaiting: Bool { browser != nil }
    var ready: Bool { plan && chosen != nil && busy == nil }
    var activeID: String? { saved.active }
    var activeLabel: String { rows.first(where: \.active)?.label ?? String(iris:"Disconnected") }
    var lastID: String? { rows.first(where: \.active)?.id ?? rows.first?.id }
    func archive() throws -> SessionArchive {
        guard let scope = signedScope else {
            throw AppIssue(String(iris:"Sign in to manage conversations on this iPhone."))
        }
        let parent = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        return try SessionArchive(parent:parent.appendingPathComponent("Saved",isDirectory:true),scope:scope,
                                  key:Vault.archiveKey(scope))
    }

    init(localTest: ChatService? = nil, expiredFixture: Bool = false) {
        #if DEBUG && targetEnvironment(simulator)
        if localTest != nil || ProcessInfo.processInfo.arguments.contains("--local-ui-fixture") {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PreviewTransport.self]
            service = localTest ?? ChatService(session:URLSession(configuration:config))
            inMemoryOnly = true
            let reply = TokenReply(access_token:"simulator-fixture", refresh_token:expiredFixture ? "rotate" : nil, id_token:nil, expires_in:expiredFixture ? 1 : 3600,
                                   scope:PlanConfig.grant,token_type:"Bearer",earliest_refresh_at:nil)
            saved.profiles = [Profile(id:"sim",subject:"sim",label:String(iris:"Local test"),tokens:try? SessionTokens(reply))]
            saved.active = "sim"
            publish()
            return
        }
        #endif
        do {
            saved = try Vault.load()
            canSave = true
            publish()
        } catch { notice = AppIssue.readable(error) }
    }

    private func publish(expired: Bool = false) {
        let profile = saved.profiles.first { $0.id == saved.active }
        rows = saved.profiles.enumerated().map { offset, record in
            Row(id: record.id, label: record.label + " · \(offset + 1)", active: record.id == saved.active, hasSession: record.tokens != nil)
        }
        signed = profile?.tokens != nil
        plan = profile?.tokens?.plan ?? false
        let old = signedScope
        signedScope = profile.flatMap { item in
            item.tokens == nil ? nil : SessionArchive.scope(client:item.id,subject:item.subject)
        }
        if old != signedScope { didChangeScope?(old,signedScope,expired) }
    }
    private func invalidate(_ index: Int) throws {
        saved.profiles[index].tokens = nil
        models = []
        chosen = nil
        selection = nil
        automatic = true
        connectionCheck = nil
        publish(expired:true)
        notice = String(iris:"Your ChatGPT access expired. Sign in again.")
        try commit(saved)
    }
    #if DEBUG && targetEnvironment(simulator)
    func expireFixture() throws {
        guard inMemoryOnly, let index = saved.profiles.firstIndex(where:{ $0.id == saved.active }) else { return }
        try invalidate(index)
    }
    func switchFixture(_ client: String, subject: String) throws {
        guard inMemoryOnly else { return }
        let reply = TokenReply(access_token:"simulator-fixture",refresh_token:nil,id_token:nil,expires_in:3600,
                               scope:PlanConfig.grant,token_type:"Bearer",earliest_refresh_at:nil)
        var next = saved
        next.profiles.removeAll { $0.id == client }
        next.profiles.append(Profile(id:client,subject:subject,label:String(iris:"Local test"),tokens:try SessionTokens(reply)))
        next.active = client
        try commit(next)
        resetContext()
    }
    #endif
    private func commit(_ next: SavedLogins) throws {
        #if DEBUG && targetEnvironment(simulator)
        if inMemoryOnly { saved = next; publish(); return }
        #endif
        guard canSave else { throw AppIssue(String(iris:"Unlock your iPhone to access Keychain, then try again.")) }
        try Vault.save(next)
        saved = next
        publish()
    }

    func authorize(existing id: String? = nil, consent: Bool = false) async {
        guard busy == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        if inMemoryOnly {
            notice = String(iris:"This demo runs locally. Launch Iris normally to sign in.")
            return
        }
        #endif
        busy = String(iris:"Waiting for ChatGPT")
        notice = nil
        defer { busy = nil; browser = nil }
        do {
            if !canSave { saved = try Vault.load(); canSave = true; publish() }
            let expected = saved.profiles.first { $0.id == id }
            let login = BrowserLogin()
            browser = login
            let (attempt, grant) = try await login.start(host: saved.host, client: expected?.id, consent: consent)
            browser = nil
            busy = String(iris:"Verifying sign-in")
            let reply = try await service.token(fields: attempt.exchange(grant))
            guard let idToken = reply.id_token else { throw AppIssue(String(iris:"No credentials received. Sign in again.")) }
            let identity = try await service.verify(idToken, client: grant.client, nonce: attempt.nonce)
            let existing = saved.profiles.first { $0.id == grant.client }
            guard existing == nil || existing?.subject == identity.subject else {
                throw AppIssue(String(iris:"This is a different account. Choose Add account."))
            }
            let credentials = try SessionTokens(reply)
            var next = saved
            let label = identity.email ?? existing?.label ?? "ChatGPT"
            let new = Profile(id: grant.client, subject: identity.subject, label: label, tokens: credentials, preferred: existing?.preferred, manualChoice:existing?.manualChoice, measuredChoice:existing?.measuredChoice)
            if let index = next.profiles.firstIndex(where: { $0.id == new.id }) { next.profiles[index] = new }
            else { next.profiles.append(new) }
            next.active = new.id
            let first = !next.seenWelcome && credentials.plan
            if first { next.seenWelcome = true }
            try commit(next)
            resetContext()
            if first { welcome = true }
            guard credentials.plan else {
                notice = String(iris:"Signed in. Grant plan access in ChatGPT settings to start asking questions.")
                return
            }
            try await fetchModels()
        } catch is CancellationError {
            notice = nil
        } catch { notice = AppIssue.readable(error) }
    }

    func cancelLogin() { browser?.stop() }

    private func resetContext() {
        revision = UUID()
        renewing?.cancel()
        renewing = nil
        chosen = nil
        selection = nil
        automatic = true
        models = []
        connectionCheck = nil
    }

    func disconnect(_ id: String) async {
        guard busy == nil, let index = saved.profiles.firstIndex(where: { $0.id == id }) else { return }
        busy = String(iris:"Signing out")
        notice = nil
        defer { busy = nil }
        if let renewing { _ = try? await renewing.value }
        let refresh = saved.profiles[index].tokens?.refresh
        var next = saved
        next.profiles[index].tokens = nil
        if id == saved.active { next.active = nil }
        do {
            try commit(next)
            if next.active == nil { resetContext() }
            if let refresh, !(await service.revoke(refresh, client: id)) {
                notice = String(iris:"Signed out on this iPhone. To confirm revocation, disconnect Iris in ChatGPT usage settings.")
            }
        } catch { notice = AppIssue.readable(error) }
    }

    func discover() async {
        guard busy == nil, plan else { return }
        notice = nil
        defer { busy = nil }
        do { try await fetchModels() }
        catch { notice = AppIssue.readable(error) }
    }

    private func fetchModels() async throws {
        busy = String(iris:"Checking available models")
        let access = try await credential()
        let list = try await service.models(access: access)
        models = list
        applyChoice()
    }

    private func applyChoice() {
        let profile = saved.profiles.first { $0.id == saved.active }
        if let manual = profile?.manualChoice, ModelChoice.applicable(manual,to:models,vision:false) {
            selection = manual
            automatic = false
        } else {
            // Build 6 migrates the old, unspecified-effort policy to automatic.
            // Keep the original slug in the profile but use only explicit new overrides.
            selection = ModelChoice.best(models,measured:profile?.measuredChoice)
            automatic = true
        }
        chosen = models.first { $0.id == selection?.model }
    }
    func select(_ item:ChatModel) {
        guard models.contains(item) else { return }
        changeChoice(ModelChoice.nominal(item))
    }
    func changeChoice(_ choice:InferenceChoice?) {
        guard busy == nil, let index = saved.profiles.firstIndex(where:{$0.id == saved.active}) else { return }
        if let choice, !ModelChoice.applicable(choice,to:models,vision:false) { return }
        var next = saved
        next.profiles[index].manualChoice = choice
        do { try commit(next); applyChoice(); connectionCheck = nil }
        catch { notice = AppIssue.readable(error) }
    }

    private func credential() async throws -> String {
        guard let index = saved.profiles.firstIndex(where: { $0.id == saved.active }),
              let tokens = saved.profiles[index].tokens, tokens.plan else {
            throw AppIssue(String(iris:"Grant access to your ChatGPT plan first."))
        }
        if !tokens.needsRefresh(Date()), tokens.until > Date() { return tokens.access }
        if let renewing { return try await renewing.value.access }
        guard let refresh = tokens.refresh else { throw AppIssue(String(iris:"Sign in to ChatGPT again."),pause:true) }
        let id = saved.profiles[index].id
        let stamp = revision
        // Let a rotating refresh finish even when the wearer cancels a question.
        let job = Task { @MainActor [service] in
            let reply: TokenReply
            do {
                reply = try await service.token(fields: [
                    "client_id": id, "refresh_token": refresh, "resource": PlanConfig.resource, "grant_type": "refresh_token"
                ])
            } catch is SessionInvalidated {
                if self.revision == stamp, self.saved.active == id {
                    try self.invalidate(index)
                }
                throw AppIssue(String(iris:"Your ChatGPT access expired. Sign in again."),pause:true)
            }
            if let idToken = reply.id_token {
                let identity = try await service.verify(idToken,client:id,nonce:nil)
                guard self.saved.profiles.first(where: { $0.id == id })?.subject == identity.subject else {
                    throw AppIssue(String(iris:"The account has changed. Reconnect ChatGPT."),pause:true)
                }
            }
            guard self.revision == stamp, self.saved.active == id else { throw CancellationError() }
            let token = try SessionTokens(reply, previous: tokens)
            var next = self.saved
            next.profiles[index].tokens = token
            try self.commit(next)
            guard token.plan else { throw AppIssue(String(iris:"Access to your ChatGPT plan was revoked."),pause:true) }
            return token
        }
        renewing = job
        defer { if revision == stamp { renewing = nil } }
        return try await job.value.access
    }

    func answer(_ question: Question, allowPosition:@MainActor () -> Bool = { false },
                delta: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        guard let model = chosen else { throw AppIssue(String(iris:"Connect ChatGPT and choose a model in Settings.")) }
        if !model.canSee && question.source != .voice { throw AppIssue(String(iris:"This model accepts text only. Choose one that supports images.")) }
        let choice = selection
        let stamp = revision
        let access = try await credential()
        try Task.checkCancellation()
        guard stamp == revision, choice == selection else { throw CancellationError() }
        // Token refresh can take the app across a permission or foreground change.
        if question.historical && question.pictures.contains(where: {
            !(0...30).contains(ProcessInfo.processInfo.systemUptime - $0.time)
        }) {
            throw AppIssue(String(iris:"No earlier view is available. Nothing was sent."))
        }
        var outgoing = question
        if outgoing.scene?.usedLocation == true && !allowPosition() { outgoing.scene = nil }
        return try await service.answer(outgoing, model: model.slug, access: access,effort:choice?.effort) { text in
            await delta(text)
        }
    }

    func fieldTrial(progress:(String)->Void) async -> String {
        let defaults = UserDefaults.standard
        let url = URL.cachesDirectory.appendingPathComponent("FieldTrial6.json")
        let budget = "iris.field.v6.count"
        var attempts = defaults.integer(forKey:budget)
        guard attempts == 0 else { return String(iris:"The comparison has already run. No more requests will be sent.") }
        var samples=[FieldTrial]()
        var picked:InferenceChoice?
        var status = String(iris:"The comparison hasn’t started.")
        defer {
            let report = FieldTrialReport(samples:samples,attempts:attempts,selected:picked,status:status)
            if let data = try? JSONEncoder().encode(report) { try? data.write(to:url,options:[.atomic,.completeFileProtection]) }
        }
        guard plan,signed,let active = activeID else {
            status = String(iris:"Plan access required. No test sent.")
            return status
        }
        await discover()
        guard activeID == active else {
            status = String(iris:"Account changed. No test sent.")
            return status
        }
        guard ready else {
            // discover() exposes only the application's user-facing error.
            // Never copy transport details or account identifiers into the report.
            status = String(iris:"Couldn’t load available models.") + (notice ?? String(iris:"Refresh the model list in Settings."))
            return status
        }
        guard automatic else {
            status = String(iris:"Your manual selection is unchanged. Choose Automatic for glasses to compare models.")
            return status
        }
        let choices = FieldCheck.candidates(models)
        guard choices.count == 2 else { status = String(iris:"Fewer than two options available. Keeping automatic selection."); return status }
        let stamp = revision
        do {
            let testCases = try [FieldCheck.make(0),FieldCheck.make(1)]
            let access = try await credential()
            for (i,task) in [(0,0),(1,0),(1,1),(0,1)] {
                try Task.checkCancellation()
                guard UIApplication.shared.applicationState == .active else {
                    status = String(iris:"Iris left the foreground. Comparison stopped.")
                    return status
                }
                guard stamp == revision, activeID == active, plan else {
                    status = String(iris:"Account or plan access changed. Comparison stopped.")
                    return status
                }
                guard attempts < FieldCheck.limit else {
                    status = String(iris:"Request limit reached. Comparison stopped.")
                    return status
                }
                let choice = choices[i]
                attempts += 1
                defaults.set(attempts,forKey:budget)
                progress(String(format:String(iris:"First text and vision accuracy · %lld / 4"),Int64(attempts)))
                let timer = FieldClock()
                let answer = try await service.answer(testCases[task],model:choice.model,access:access,effort:choice.effort) { fragment in
                    await timer.observe(fragment)
                }
                samples.append(FieldTrial(choice:choice,test:task,first:timer.first ?? 0,total:timer.elapsed,
                                          passed:FieldCheck.correct(answer,test:task),shortAnswer:String(answer.prefix(80))))
            }
            try Task.checkCancellation()
            if let best = FieldCheck.winner(samples,choices:choices), activeID == active, stamp == revision,
               let index = saved.profiles.firstIndex(where:{ $0.id == active }) {
                var next = saved
                next.profiles[index].measuredChoice = best
                try commit(next)
                applyChoice()
                picked = best
                status = String(iris:"Selected ") + best.label
            } else { status = String(iris:"No option got every answer right. Keeping automatic selection.") }
        } catch { status = FieldCheck.failure(error,taskCancelled:Task.isCancelled) }
        return status
    }

    func checkPicture() async {
        guard ready else { return }
        busy = String(iris:"Checking vision")
        notice = nil
        defer { busy = nil }
        let number = String(Int.random(in: 1000...9999))
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 220, height: 120)).jpegData(withCompressionQuality: 0.9) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 220, height: 120))
            (number as NSString).draw(at: CGPoint(x: 22, y: 17), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 68, weight: .bold), .foregroundColor: UIColor.black
            ])
        }
        let sample = Snapshot(jpeg: jpeg, time: 0, source: .phone)
        let item = Question(text: String(iris:"Reply with only the four digits shown in the image."), source: .phone, pictures: [sample],
                            history: [], now: 0, concise: true)
        do {
            let answer = try await answer(item) { _ in }
            connectionCheck = answer.filter(\.isNumber) == number ? String(iris:"Vision test passed") : String(iris:"Connected, but the digits didn’t match. Try another model.")
        } catch { connectionCheck = AppIssue.readable(error) }
    }
}
