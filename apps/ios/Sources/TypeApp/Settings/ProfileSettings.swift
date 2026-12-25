import Foundation
import MobileWorkspace
import TypeCoreBindings

/// The active working folder's settings and this device's app config, as
/// core's `get_profiles` returns them. Both are changed as untyped JSON on
/// purpose: every field this app does not know is sent back as core gave it.
enum ProfileSettings {
    static func active() async throws -> (id: String, settings: [String: Any]) {
        let (id, settings, _) = try await read()
        return (id, settings)
    }

    /// Change the folder's settings, which sync with the notes.
    static func update(_ change: @Sendable (inout [String: Any]) -> Void) async throws {
        var (id, settings) = try await active()
        change(&settings)
        try await save(settings, id: id)
    }

    /// Change the folder's settings (synced) or, when `config` is written,
    /// this device's app config (never synced). Only what changed is saved.
    static func updateWithConfig(
        _ change: @Sendable (inout [String: Any], inout [String: Any]?) -> Void
    ) async throws {
        let (id, before, original) = try await read()
        guard let original else { throw unreadable }
        var settings = before
        var config: [String: Any]? = original
        change(&settings, &config)
        if let config, !NSDictionary(dictionary: config).isEqual(to: original) {
            let data = try JSONSerialization.data(withJSONObject: ["config": config])
            _ = try await updateAppConfig(argsJson: String(decoding: data, as: UTF8.self))
        }
        if !NSDictionary(dictionary: settings).isEqual(to: before) { try await save(settings, id: id) }
    }

    private static var unreadable: CaptureFailure { .message("Could not read working folder settings.") }

    private static func read() async throws -> (id: String, settings: [String: Any], config: [String: Any]?) {
        let snapshot = try await getProfiles()
        guard let object = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
              let id = object["active_profile_id"] as? String,
              let profiles = object["profiles"] as? [[String: Any]],
              let settings = profiles.first(where: { $0["id"] as? String == id })?["settings"] as? [String: Any] else {
            throw unreadable
        }
        return (id, settings, object["app_config"] as? [String: Any])
    }

    private static func save(_ settings: [String: Any], id: String) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["profile_id": id, "settings": settings])
        _ = try await updateProfileSettings(argsJson: String(decoding: data, as: UTF8.self))
    }
}
