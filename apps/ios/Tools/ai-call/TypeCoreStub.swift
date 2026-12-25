import Foundation

// Stands in for the Rust core: the notes folder in AI_CALL_NOTES (a scratch
// copy that main.swift makes), and the few note functions the call uses, with
// the core's behaviour: front matter kept, a checked write refused when the
// body is no longer the one that was read.

public struct CoreStubError: LocalizedError {
    public let errorDescription: String?
}

private var root: URL {
    URL(fileURLWithPath: ProcessInfo.processInfo.environment["AI_CALL_NOTES"] ?? "", isDirectory: true)
}

/// For tests: runs once before the next checked write, as a sync would.
nonisolated(unsafe) public var beforeNextWrite: (() -> Void)?

public func getProfiles() async throws -> String {
    let profile = ProcessInfo.processInfo.environment["AI_CALL_PROFILE"] ?? "tool"
    let object: [String: Any] = ["active_profile_id": profile, "profiles": [["id": profile, "notes_root": root.path]]]
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func split(_ raw: String) -> (header: String, body: String) {
    guard raw.hasPrefix("---\n"), let end = raw.range(of: "\n---\n", range: raw.index(raw.startIndex, offsetBy: 3)..<raw.endIndex)
    else { return ("", raw) }
    let body = raw[end.upperBound...]
    return (String(raw[raw.index(raw.startIndex, offsetBy: 4)..<end.lowerBound]), String(body.hasPrefix("\n") ? body.dropFirst() : body))
}

public func createNote(argsJson: String) async throws -> String {
    struct Args: Decodable { let folder_path: String; let content: String; let timestamp_ms: Int64? }
    let args = try JSONDecoder().decode(Args.self, from: Data(argsJson.utf8))
    let now = args.timestamp_ms ?? Int64(Date.now.timeIntervalSince1970 * 1_000)
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "UTC")
    format.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
    let stamp = format.string(from: Date(timeIntervalSince1970: Double(now / 1_000)))
    let words = args.content.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-").prefix(56)
    let folder = root.appendingPathComponent(args.folder_path)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var name = "\(stamp)-\(words).md", number = 2
    while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
        name = "\(stamp)-\(words)-\(number).md"
        number += 1
    }
    let text = "---\nid: \(UUID().uuidString.lowercased())\ncreated_ms: \(now)\nupdated_ms: \(now)\n---\n\n\(args.content)"
    try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
    return String(decoding: try JSONEncoder().encode(["path": "\(args.folder_path)/\(name)"]), as: UTF8.self)
}

public func readNoteForEditing(path: String) async throws -> String? {
    let url = root.appendingPathComponent(path)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return split(try String(contentsOf: url, encoding: .utf8)).body
}

public func writeNoteChecked(path: String, content: String, baseline: String) async throws {
    beforeNextWrite?()
    beforeNextWrite = nil
    let url = root.appendingPathComponent(path)
    let (header, body) = split(try String(contentsOf: url, encoding: .utf8))
    guard body == baseline else {
        throw CoreStubError(errorDescription: "This note changed outside the editor. Your draft is still here.")
    }
    let lines = header.split(separator: "\n").map {
        $0.hasPrefix("updated_ms:") ? "updated_ms: \(Int64(Date.now.timeIntervalSince1970 * 1_000))" : String($0)
    }
    try Data("---\n\(lines.joined(separator: "\n"))\n---\n\n\(content)".utf8).write(to: url)
}
