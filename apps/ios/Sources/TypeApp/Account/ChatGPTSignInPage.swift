import AuthenticationServices
import Foundation
import Network
import os
import UIKit

// What `ChatGPTAccount.signIn` puts around OpenAI's sign-in page: the system
// sheet that shows it and the loopback listener its answer comes to.

/// The loopback callback: a one-shot HTTP listener on 127.0.0.1 that the
/// sign-in page redirects to, as OpenAI's flow for local apps requires.
final class LoopbackCallback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.digital.type.swift.chatgpt-callback")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URLComponents, Error>?
    private var result: Result<URLComponents, Error>?
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    /// Port 1455 as in OpenAI's examples, or any free one (only the port may vary).
    static func start() async throws -> LoopbackCallback {
        for port in [NWEndpoint.Port(rawValue: 1455)!, .any] {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            parameters.acceptLocalOnly = true
            parameters.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: parameters) else { continue }
            if let started = try? await ready(listener) { return started }
        }
        throw ChatGPTAccount.Failure(message: "Could not listen for the sign-in answer on this phone.")
    }

    private static func ready(_ listener: NWListener) async throws -> LoopbackCallback {
        let queue = DispatchQueue(label: "com.digital.type.swift.chatgpt-listener")
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ result: Result<UInt16, Error>) {
                guard resumed.withLock({ done in
                    defer { done = true }
                    return !done
                }) else { return }
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(listener.port?.rawValue ?? 0))
                case .failed(let error): finish(.failure(error))
                case .cancelled: finish(.failure(ChatGPTAccount.Failure(message: "Listener cancelled.")))
                default: break
                }
            }
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }
        let callback = LoopbackCallback(listener: listener, port: port)
        listener.newConnectionHandler = { [weak callback] connection in callback?.accept(connection) }
        return callback
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init)
            guard let target, target.hasPrefix("/auth/callback"),
                  let components = URLComponents(string: "http://127.0.0.1\(target)") else {
                Self.respond(connection, status: "404 Not Found", body: "")
                return
            }
            Self.respond(connection, status: "200 OK", body: """
                <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
                <body style="font:17px -apple-system;padding:40px;text-align:center">
                Готово. Можно вернуться в Type Swift.</body>
                """)
            self?.finish(.success(components))
        }
    }

    private static func respond(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    func callback() async throws -> URLComponents {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func finish(_ outcome: Result<URLComponents, Error>) {
        lock.lock()
        guard result == nil else { return lock.unlock() }
        result = outcome
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: outcome)
    }

    /// The user closed the sign-in sheet.
    func cancel() { finish(.failure(ChatGPTAccount.Failure(message: "ChatGPT sign-in was cancelled."))) }

    func stop() { listener.cancel() }
}

/// The system sign-in sheet (`ASWebAuthenticationSession`, which OpenAI asks
/// for on iOS). Its callback never fires: the answer goes to the loopback
/// listener, and the sheet is closed from here.
@MainActor final class SignInSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var closing = false

    func open(_ url: URL, onCancel: @escaping @Sendable () -> Void) {
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "typeswift-chatgpt") { [weak self] _, _ in
            Task { @MainActor in
                if self?.closing != true { onCancel() }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        if !session.start() { onCancel() }
    }

    func close() {
        closing = true
        session?.cancel()
        session = nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                ?? ASPresentationAnchor()
        }
    }
}
