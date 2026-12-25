import Foundation
import MobileWorkspace
import TypeCoreBindings

/// The paired desktop: its address, the Iroh ticket that reaches it and the
/// branch both sync. Saved in the working folder's settings, as in the React
/// Native app; scanning the QR is `DesktopConnection`'s part.
struct DesktopPairing: Equatable {
    let remote: String
    let ticket: String
    let branch: String

    /// Nil when this folder is not paired.
    static func saved() async throws -> DesktopPairing? {
        let settings = try await ProfileSettings.active().settings
        guard let remote = settings["git_remote_url"] as? String, !remote.isEmpty,
              let ticket = settings["git_iroh_ticket"] as? String, !ticket.isEmpty else { return nil }
        let branch = (settings["git_branch"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main"
        return DesktopPairing(remote: remote, ticket: ticket, branch: branch)
    }

    /// Register this phone's SSH key with the desktop and save the pairing
    /// in the working folder's settings.
    static func authorize(remote: String, branch: String, fingerprint: String?, ticket: String) async throws {
        guard var url = URLComponents(string: remote), let host = url.host, let fingerprint, !fingerprint.isEmpty else {
            throw CaptureFailure.message("Copy a fresh pairing link with the desktop SSH fingerprint.")
        }
        if try await getSshPublicKey() == nil { _ = try await generateSshKey() }
        url.user = nil
        url.password = nil
        guard let durable = url.string else { throw CaptureFailure.message("Invalid desktop address.") }
        try await ProfileSettings.update { settings in
            settings["git_trusted_ssh_host"] = host
            settings["git_trusted_ssh_host_key_sha256"] = fingerprint
            settings["git_remote_url"] = durable
            settings["git_iroh_ticket"] = ticket
            settings["git_branch"] = branch
        }
        try await setMobileAudioGitExclusion(enabled: true)
        // First SSH auth registers this device's key. Replace the temporary
        // pairing user in origin with the durable URL after that succeeds.
        for address in [remote, durable] {
            _ = try await connectGitRepo(argsJson: gitArgs(address, branch))
        }
    }

    struct TunnelStatus: Decodable {
        let connection: String?
        let last_error: String?
    }

    /// Core's `IrohClientStatus`; nil before the tunnel started this session.
    func tunnelStatus() async -> TunnelStatus? {
        guard let json = try? await irohClientStatus(remoteUrl: remote) else { return nil }
        return (try? JSONDecoder().decode(TunnelStatus?.self, from: Data(json.utf8))) ?? nil
    }

    /// Arguments for core's Git calls.
    static func gitArgs(_ remote: String, _ branch: String) throws -> String {
        String(decoding: try JSONEncoder().encode(["remote_url": remote, "branch": branch]), as: UTF8.self)
    }
}
