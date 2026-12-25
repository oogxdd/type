// The error with a ready message for the person, shared by recording, pairing
// and sync in both apps.

import Foundation

public enum CaptureFailure: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}
