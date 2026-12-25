// Pairing with a desktop and the Iroh tunnel to it, through the Rust core.
// TypeCapture also keeps its pairing here (`desktop.json`); Type stores its
// own in the notes folder's settings.

import Foundation
import TypeCoreBindings

/// Reads pairing links and opens the tunnel they describe.
public struct DesktopConnection: Sendable {
    private struct Pairing: Codable {
        let ticket: String
        let remote_url: String
        var branch: String?
        var name: String?
    }
    /// The Iroh tunnel to the desktop, as core reports it.
    public struct Status: Decodable, Sendable {
        /// The loopback Git remote that tunnels to the desktop.
        public let local_remote_url: String
        /// Whether the desktop authorized this phone for audio transfer.
        /// Notes sync over the tunnel either way.
        public let paired: Bool
        public let pair_error: String?
    }
    /// What pairing achieved: notes always; audio only when the desktop
    /// authorized this phone for it.
    public struct Paired: Sendable {
        public let desktop: String
        public let audio: Bool
        public let audioError: String?
    }
    /// `saves: false` leaves the pairing to the owner (the full app keeps it
    /// in the working folder's settings); `desktop.json` is TypeCapture's.
    public init(root: URL, captureOnly: Bool = false, saves: Bool = true) {
        self.root = root
        self.captureOnly = captureOnly
        self.saves = saves
    }
    private let captureOnly: Bool
    private let saves: Bool
    let root: URL
    private var configuration: URL { root.appendingPathComponent("desktop.json") }
    public var configured: Bool { FileManager.default.fileExists(atPath: configuration.path) }

    var syncDiagnostics: String {
        let historyURL = root.appendingPathComponent("iroh/sync-diagnostics.log")
        let history = (try? String(contentsOf: historyURL, encoding: .utf8)) ?? "No events recorded yet."
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "Type iOS \(version) (\(build))\n\(history)"
    }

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

    @discardableResult
    public func pair(_ link: String, authorize: ((String, String, String?, String) async throws -> Void)? = nil) async throws -> Paired {
        guard let invite = invitation(from: link), var ssh = URLComponents(string: invite.remote) else {
            throw CaptureFailure.message("Use the phone pairing code in desktop Settings → Sync.")
        }
        if authorize != nil && invite.fingerprint == nil {
            throw CaptureFailure.message("Get a fresh pairing code from the desktop.")
        }
        let status = try await connect(Pairing(ticket: invite.ticket, remote_url: invite.remote))
        // Captures travel only over the authorized channel; notes sync over
        // Git through the tunnel even when audio pairing is refused.
        if captureOnly && !status.paired {
            throw CaptureFailure.message(status.pair_error ?? "Desktop did not confirm pairing.")
        }
        try await authorize?(status.local_remote_url, invite.branch, invite.fingerprint, invite.ticket)
        ssh.user = nil
        ssh.password = nil
        guard let saved = ssh.string else { throw CaptureFailure.message("Invalid desktop address.") }
        if saves {
            try JSONEncoder().encode(Pairing(ticket: invite.ticket, remote_url: saved, branch: invite.branch, name: invite.desktop)).write(to: configuration, options: .atomic)
        }
        return Paired(desktop: invite.desktop, audio: status.paired, audioError: status.pair_error)
    }

    /// Start (or reuse) the tunnel for a saved pairing.
    public func start(ticket: String, remote: String) async throws -> Status {
        try await connect(Pairing(ticket: ticket, remote_url: remote))
    }

    /// TypeCapture's saved pairing, read once by the full app to move it
    /// into the working folder's settings.
    public func legacyPairing() -> (ticket: String, remote: String, branch: String, name: String?)? {
        guard let data = try? Data(contentsOf: configuration),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data) else { return nil }
        return (pairing.ticket, pairing.remote_url, pairing.branch ?? "main", pairing.name)
    }

    public func forgetLegacyPairing() {
        try? FileManager.default.removeItem(at: configuration)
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
