import Foundation

// Stands in for the Rust core: the notes folder in AI_CALL_NOTES (the made-up
// notes next to this file by default).
public func getProfiles() async throws -> String {
    let root = ProcessInfo.processInfo.environment["AI_CALL_NOTES"] ?? ""
    let object: [String: Any] = ["active_profile_id": "tool", "profiles": [["id": "tool", "notes_root": root]]]
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}
