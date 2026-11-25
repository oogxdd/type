import Foundation
import TypeCoreBindings

public enum CaptureFailure: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

public struct DesktopConnection: Sendable {
    private struct Pairing: Codable {
        let ticket: String
        let remote_url: String
        var branch: String?
        var name: String?
    }
    private struct Status: Decodable {
        let local_remote_url: String
        let paired: Bool
        let pair_error: String?
    }
    public init(root: URL, captureOnly: Bool = false) {
        self.root = root
        self.captureOnly = captureOnly
    }
    private let captureOnly: Bool
    let root: URL
    private var configuration: URL { root.appendingPathComponent("desktop.json") }
    public var configured: Bool { FileManager.default.fileExists(atPath: configuration.path) }

    public var desktopName: String? {
        guard let data = try? Data(contentsOf: configuration),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data) else { return nil }
        return pairing.name ?? URLComponents(string: pairing.remote_url)?.host
    }

    struct Invitation {
        let ticket: String
        let remote: String
        let branch: String
        let fingerprint: String?
        let desktop: String
    }

    func invitation(from link: String) -> Invitation? {
        guard let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.host == "sync", url.scheme == "type2" || (captureOnly && url.scheme == "typecapture") else { return nil }
        func value(_ key: String) -> String? {
            guard let value = url.queryItems?.first(where: { $0.name == key })?.value, !value.isEmpty else { return nil }
            return value
        }
        guard let ticket = value("irohTicket"), let remote = value("remote"),
              let ssh = URLComponents(string: remote), ssh.scheme == "ssh",
              let host = ssh.host, !host.isEmpty, !ssh.path.isEmpty else { return nil }
        return Invitation(ticket: ticket, remote: remote, branch: value("branch") ?? "main",
                          fingerprint: value("hostKeySha256"), desktop: value("name") ?? host)
    }

    public func pair(_ link: String, authorize: ((String, String, String?, String) async throws -> Void)? = nil) async throws {
        guard let invite = invitation(from: link), var ssh = URLComponents(string: invite.remote) else {
            throw CaptureFailure.message("Use the phone pairing code in desktop Settings → Sync.")
        }
        if authorize != nil && invite.fingerprint == nil {
            throw CaptureFailure.message("Get a fresh pairing code from the desktop.")
        }
        let status = try await connect(Pairing(ticket: invite.ticket, remote_url: invite.remote))
        guard status.paired else { throw CaptureFailure.message(status.pair_error ?? "Desktop did not confirm pairing.") }
        try await authorize?(status.local_remote_url, invite.branch, invite.fingerprint, invite.ticket)
        ssh.user = nil
        ssh.password = nil
        guard let saved = ssh.string else { throw CaptureFailure.message("Invalid desktop address.") }
        try JSONEncoder().encode(Pairing(ticket: invite.ticket, remote_url: saved, branch: invite.branch, name: invite.desktop)).write(to: configuration, options: .atomic)
    }

    @discardableResult public func prepare() async throws -> (remote: String, branch: String) {
        let pairing = try JSONDecoder().decode(Pairing.self, from: Data(contentsOf: configuration))
        return (try await connect(pairing).local_remote_url, pairing.branch ?? "main")
    }

    private func connect(_ pairing: Pairing) async throws -> Status {
        let json = try JSONEncoder().encode(pairing)
        let result = try await startIrohSyncClient(argsJson: String(decoding: json, as: UTF8.self))
        return try JSONDecoder().decode(Status.self, from: Data(result.utf8))
    }

}
