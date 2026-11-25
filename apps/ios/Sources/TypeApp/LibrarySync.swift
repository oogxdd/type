import Foundation
import MobileWorkspace
import TypeCoreBindings

/// The full app syncs its working folder through Rust's fetch/merge/push cycle.
struct LibrarySync {
    let connection: DesktopConnection

    func pair(_ link: String) async throws {
        try await connection.pair(link) { remote, branch, fingerprint, ticket in
            guard var url = URLComponents(string: remote), let host = url.host, let fingerprint, !fingerprint.isEmpty else {
                throw CaptureFailure.message("Copy a fresh pairing link with the desktop SSH fingerprint.")
            }
            if try await getSshPublicKey() == nil { _ = try await generateSshKey() }
            url.user = nil
            url.password = nil
            guard let durable = url.string else { throw CaptureFailure.message("Invalid desktop address.") }
            let snapshot = try await getProfiles()
            guard let object = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
                  let id = object["active_profile_id"] as? String,
                  let profiles = object["profiles"] as? [[String: Any]],
                  var settings = profiles.first(where: { $0["id"] as? String == id })?["settings"] as? [String: Any] else {
                throw CaptureFailure.message("Could not read working folder settings.")
            }
            settings["git_trusted_ssh_host"] = host
            settings["git_trusted_ssh_host_key_sha256"] = fingerprint
            settings["git_remote_url"] = durable
            settings["git_iroh_ticket"] = ticket
            settings["git_branch"] = branch
            let data = try JSONSerialization.data(withJSONObject: ["profile_id": id, "settings": settings])
            _ = try await updateProfileSettings(argsJson: String(decoding: data, as: UTF8.self))
            try await setMobileAudioGitExclusion(enabled: true)
            // First SSH auth registers this device's key. Replace the temporary
            // pairing user in origin with the durable URL after that succeeds.
            for address in [remote, durable] {
                _ = try await connectGitRepo(argsJson: gitArgs(address, branch))
            }
        }
    }

    func sync() async throws {
        let (remote, branch) = try await connection.prepare()
        let json = try await gitSyncCycle(argsJson: gitArgs(remote, branch))
        struct Cycle: Decodable { let push_error: String? }
        if let error = try JSONDecoder().decode(Cycle.self, from: Data(json.utf8)).push_error {
            throw CaptureFailure.message(error)
        }
        struct Archive: Decodable { let skipped: Int; let failed: Int; let error: String? }
        let result = try await archiveMobileAudioWithIroh()
        let archive = try JSONDecoder().decode(Archive.self, from: Data(result.utf8))
        if archive.skipped + archive.failed > 0 {
            throw CaptureFailure.message(archive.error ?? "Notes synced. Some recordings are still on this phone.")
        }
    }
}

private func gitArgs(_ remote: String, _ branch: String) throws -> String {
    String(decoding: try JSONEncoder().encode(["remote_url": remote, "branch": branch]), as: UTF8.self)
}
