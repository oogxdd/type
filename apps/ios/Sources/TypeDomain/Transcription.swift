import Foundation

/// Where a working folder's recordings are transcribed: core's
/// `transcription_mode`, kept in the folder's `.type/settings.json` and so
/// shared with the desktop.
public enum TranscriptionMode: String, Sendable, CaseIterable {
    /// Recordings stay `pending`; the desktop transcribes them after sync.
    case desktop
    /// This phone sends each recording to AssemblyAI right after Stop.
    case assemblyai
    /// Never automatically.
    case off
    /// On-device recognition, chosen in the React Native app. Not available
    /// here yet: on this phone it behaves like `desktop` (recordings stay
    /// pending), and Settings does not offer it.
    case native
    /// A trusted relay transcribes after sync, with the server's AssemblyAI
    /// key, even while the desktop is off. Recordings wait on this phone.
    case server
}

/// This phone's transcription policy: the folder's mode and the device key.
public struct TranscriptionSetup: Equatable, Sendable {
    /// `nil`: not chosen for this folder. Core's fallback would follow the
    /// legacy `mobile_auto_transcription_enabled` flag, which defaults to
    /// AssemblyAI; this phone never uploads on that fallback, so an unset
    /// mode behaves like `desktop` here.
    public var mode: TranscriptionMode?
    /// An AssemblyAI key is in this device's app config.
    public var hasKey: Bool

    public init(mode: TranscriptionMode?, hasKey: Bool) {
        self.mode = mode
        self.hasKey = hasKey
    }

    /// Reads the folder settings from core's `get_profiles` (`transcription_mode`).
    public init(settingsMode: String?, hasKey: Bool) {
        self.init(mode: settingsMode.flatMap(TranscriptionMode.init(rawValue:)), hasKey: hasKey)
    }

    /// Recordings are sent to AssemblyAI from this phone.
    public var transcribesHere: Bool { mode == .assemblyai && hasKey }

    /// The folder transcribes on the phone, but this phone has no key yet.
    public var needsKey: Bool { mode == .assemblyai && !hasKey }

    /// A recording note's state in a few quiet words; `nil` once it has its
    /// transcript. `status` and `error` are core's frontmatter fields.
    public func statusLine(status: String?, error: String?) -> String? {
        switch status ?? "pending" {
        case "completed": return nil
        case "failed": return "Transcription failed"
        case "queued", "processing":
            return error == nil ? "Transcribing…" : "Transcription paused, resumes later"
        default:
            if error != nil && mode == .assemblyai { return "Transcription paused, resumes later" }
            switch mode {
            case .assemblyai: return hasKey ? "Waiting to transcribe" : "Needs an AssemblyAI key"
            case .desktop: return "Waiting for the desktop"
            case .server: return "Waiting for the server"
            case .off: return "Not transcribed"
            case .native, nil: return "Not transcribed yet"
            }
        }
    }

    /// A followed recording has stopped changing for now: it has a result or
    /// a failure, or core left it to resume later (an error on an unfinished
    /// status). Only a job that is running right now is unsettled.
    public static func settled(status: String?, error: String?) -> Bool {
        switch status {
        case "queued", "processing": error != nil
        default: true
        }
    }
}
