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
    public init(root: URL) { self.root = root }
    let root: URL
    private var configuration: URL { root.appendingPathComponent("desktop.json") }
    public var configured: Bool { FileManager.default.fileExists(atPath: configuration.path) }

    public var desktopName: String? {
        guard let data = try? Data(contentsOf: configuration),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data) else { return nil }
        return pairing.name ?? URLComponents(string: pairing.remote_url)?.host
    }

    public func pair(_ link: String, authorize: ((String, String, String?, String) async throws -> Void)? = nil) async throws {
        let url = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines))
        let items = url?.queryItems ?? []
        guard url?.scheme == "type2", url?.host == "sync",
              let ticket = items.first(where: { $0.name == "irohTicket" })?.value,
              let remote = items.first(where: { $0.name == "remote" })?.value,
              var ssh = URLComponents(string: remote), ssh.scheme == "ssh" else {
            throw CaptureFailure.message("Copy the phone pairing link from Type desktop Settings → Sync.")
        }
        let status = try await connect(Pairing(ticket: ticket, remote_url: remote))
        guard status.paired else { throw CaptureFailure.message(status.pair_error ?? "Desktop did not confirm pairing.") }
        let branch = items.first(where: { $0.name == "branch" })?.value ?? "main"
        let name = items.first(where: { $0.name == "name" })?.value
        try await authorize?(status.local_remote_url, branch, items.first(where: { $0.name == "hostKeySha256" })?.value, ticket)
        ssh.user = nil
        ssh.password = nil
        guard let saved = ssh.string else { throw CaptureFailure.message("Invalid desktop address.") }
        try JSONEncoder().encode(Pairing(ticket: ticket, remote_url: saved, branch: branch, name: name)).write(to: configuration, options: .atomic)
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
