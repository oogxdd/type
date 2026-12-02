import Foundation

/// What to do about a sync error, in a sentence (`getSyncHint` in
/// packages/shared/src/format.ts, same wording).
public enum SyncHint {
    public static func hint(for error: String?) -> String? {
        guard let error else { return nil }
        let text = error.lowercased()
        func has(_ part: String) -> Bool { text.contains(part) }
        if has("local changes detected") { return "Pull blocked. Push local changes first." }
        if has("merge commit") { return "Diverged history. Resolve on desktop, then pull on mobile." }
        if has("merge conflicts") { return "Merge conflict detected. Resolve on desktop, then sync again." }
        if has("non-fast-forward") { return "Remote is newer. Pull first, then push again." }
        if has("could not reach the computer over iroh") || has("could not reach the computer over the direct connection") {
            return "Keep Type open on the Mac and retry. If it persists, copy sync diagnostics from Sync settings on both devices."
        }
        if has("credentials") { return "Authentication failed. Verify username and token." }
        if ["timed out", "connection refused", "no route to host", "network is unreachable", "is unreachable"].contains(where: has) {
            if ["local network", "same wi-fi", "hotspot"].contains(where: has) {
                return "The computer was not reachable. Keep Type open on the desktop, stay on the same Wi-Fi or hotspot, and allow Local Network access in iOS Settings."
            }
            return "The remote was not reachable. Check the network connection and remote URL."
        }
        if ["host key changed", "host key could not be verified", "unknown remote ssh hostkey"].contains(where: has) {
            return "The desktop identity could not be verified. Restart the desktop sync server and scan the new QR code."
        }
        if has("old git:// local sync") {
            return "This connection is from an older app version. Scan the new QR code in desktop Settings → Sync."
        }
        if has("rejected this device's key") { return "Pairing needed. Scan the QR code in desktop Settings → Sync." }
        if has("not initialized") { return "Repository is not connected yet." }
        return "Sync failed. Verify settings and retry."
    }
}
