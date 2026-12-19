import Foundation
import MWDATCore

/// Returning from Meta AI, even through our URL scheme, is not a grant.
/// Only DAT can confirm it. Never retain the callback URL or its query.
struct GlassesRegistration {
    private(set) var state: RegistrationState = .unavailable
    private(set) var attempt: UUID?
    private var failureKey:String?
    private var failure:String? { failureKey.map { String(iris:$0) } }
    private static let notConfirmed = "Glasses access wasn’t granted. If Meta AI says the app can’t connect, check your linked account and Developer Mode below."
    var problem: String? {
        if checkOnly { return String(iris:"Meta is waiting for approval. Finish in Meta AI, then check here again. If it stalls, save the chat and reopen Iris.") }
        return failure
    }
    var granted: Bool { state == .registered }
    var pending: Bool { attempt != nil || state == .registering }
    var checkOnly: Bool { state == .registering && attempt == nil }

    mutating func observe(_ value: RegistrationState) {
        let wasWaiting = checkOnly
        state = value
        if granted {
            attempt = nil
            failureKey = nil
        } else if wasWaiting && !pending && failure == nil {
            failureKey = Self.notConfirmed
        }
    }

    mutating func begin() -> UUID? {
        guard !pending, !granted else { return nil }
        let token = UUID()
        attempt = token
        failureKey = nil
        return token
    }

    mutating func returned(_ value: RegistrationState, for token: UUID?) {
        guard token == attempt, pending else { return }
        observe(value)
        guard !granted else { return }
        attempt = nil
        if failure == nil { failureKey = Self.notConfirmed }
    }

    mutating func failed(_ error: RegistrationError, for token: UUID) {
        guard token == attempt, !granted else { return }
        attempt = nil
        switch error {
        case .metaAINotInstalled: failureKey = "Install Meta AI on this iPhone and pair your glasses."
        case .networkUnavailable: failureKey = "No internet. Check your iPhone’s connection."
        case .configurationInvalid: failureKey = "Glasses setup failed. Note your app version and use Voice or Phone for now."
        case .unauthorized: failureKey = "Meta declined access. Check developer verification, your linked account and Developer Mode."
        case .alreadyRegistered: failureKey = "Iris is registered. Waiting for device confirmation."
        case .unknown: failureKey = "Check that your glasses are connected in Meta AI, then follow the three steps below."
        @unknown default: failureKey = "Couldn’t request access. Check your Meta AI version and glasses connection."
        }
    }

}
