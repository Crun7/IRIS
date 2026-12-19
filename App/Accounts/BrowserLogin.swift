import AuthenticationServices
import Network
import UIKit

@MainActor
private final class LoginAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    let window: UIWindow
    init(_ window: UIWindow) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}

/// Ephemeral, loopback-only HTTP endpoint for the personal local client flow.
/// The browser stays presented over our foreground app until the one-time callback.
@MainActor
final class BrowserLogin: NSObject {
    private var browser: ASWebAuthenticationSession?
    private var listener: NWListener?
    private var sockets: [ObjectIdentifier: NWConnection] = [:]
    private var timeout: Task<Void, Never>?
    private var complete: ((Result<(LoginAttempt, CodeGrant), Error>) -> Void)?
    private var pending: LoginAttempt?
    private var anchor: LoginAnchor?

    func start(host: String, client: String?, consent: Bool,
               opened: (@MainActor @Sendable (LoginAttempt) -> Void)? = nil) async throws -> (LoginAttempt, CodeGrant) {
        if opened == nil {
            let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
            guard let window else { throw AppIssue(String(iris:"Return to Iris to sign in again.")) }
            anchor = LoginAnchor(window)
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        self.listener = server
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                complete = { continuation.resume(with: $0) }
                server.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in self?.handle(connection) }
                }
                server.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.complete != nil else { return }
                        switch state {
                        case .ready:
                            guard self.pending == nil, let port = self.listener?.port else { return }
                            do {
                                let attempt = try LoginAttempt(hostID: host, port: port.rawValue, registered: client)
                                self.pending = attempt
                                if let opened { opened(attempt); return }
                                let page = ASWebAuthenticationSession(url: try attempt.url(consent: consent), callbackURLScheme: nil) {
                                    [weak self] _, _ in
                                    Task { @MainActor in self?.stop() }
                                }
                                page.presentationContextProvider = self.anchor
                                self.browser = page
                                if !page.start() { self.finish(.failure(AppIssue(String(iris:"Couldn’t open your browser. Try again.")))) }
                            } catch { self.finish(.failure(error)) }
                        case .failed, .waiting:
                            self.finish(.failure(AppIssue(String(iris:"Couldn’t start the sign-in callback. Check your network and retry."))))
                        default: break
                        }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finish(.failure(AppIssue(String(iris:"Sign-in timed out. Try again."))))
                }
                server.start(queue: .main)
            }
        } onCancel: { Task { @MainActor [weak self] in self?.stop() } }
    }

    func stop() { finish(.failure(CancellationError())) }

    private func handle(_ connection: NWConnection) {
        guard complete != nil, pending != nil, sockets.count < 6,
              case .hostPort(let host, _) = connection.endpoint,
              case .ipv4(let address) = host, address == .loopback else { connection.cancel(); return }
        sockets[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, data: Data())
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(4))
            if let connection { self?.close(connection) }
        }
    }
    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, eof, error in
            Task { @MainActor in
                guard let self, let attempt = self.pending, let chunk, error == nil else {
                    connection.cancel()
                    return
                }
                var bytes = data
                bytes.append(chunk)
                guard bytes.count <= 32768 else { self.close(connection); return }
                guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                    if eof { self.close(connection) } else { self.receive(connection, data: bytes) }
                    return
                }
                let head = String(decoding: bytes[..<end.lowerBound], as: UTF8.self)
                let result = attempt.validate(head)
                let status = result == nil ? "400 Bad Request" : "200 OK"
                let message = result == nil ? "Invalid request." : String(iris:"Sign-in received. Return to Iris.")
                let response = "HTTP/1.1 \(status)\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(message.utf8.count)\r\n\r\n\(message)"
                if result != nil { self.pending = nil; self.listener?.cancel() }
                connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                    Task { @MainActor in
                        self?.close(connection)
                        if let result { self?.finish(result.map { (attempt,$0) }.mapError { $0 as Error }) }
                    }
                })
            }
        }
    }

    private func close(_ connection: NWConnection) {
        sockets.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
    private func finish(_ result: Result<(LoginAttempt, CodeGrant), Error>) {
        guard let completion = complete else { return }
        complete = nil
        pending = nil
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        for socket in sockets.values { socket.cancel() }
        sockets.removeAll()
        browser?.cancel()
        browser = nil
        anchor = nil
        completion(result)
    }
}
