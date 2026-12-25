// The record button's experiments (Settings → Additional appearance): its idle
// look, icon size, how the mic returns after Stop and how a save is confirmed.
// `RecordingControl` draws them.

import SwiftUI

/// Experimental idle looks for the record button, chosen from the menu.
/// Recording (red stop square) and the saved check are shared by all.
enum RecordButtonStyle: String, CaseIterable, Identifiable {
    case redDot, grayDot, mic, outline
    static let storageKey = "recordButtonStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .redDot: "Red dot"
        case .grayDot: "Gray dot"
        case .mic: "Mic"
        case .outline: "Outline"
        }
    }
    var glyph: Bool { self == .mic || self == .outline }
}

/// Experimental mic glyph sizes for the Mic and Outline looks.
enum MicIconSize: String, CaseIterable, Identifiable {
    case large, medium, small
    static let storageKey = "micIconSize"
    var id: String { rawValue }
    var title: String { self == .large ? "Large" : self == .medium ? "Medium" : "Small" }
    var points: CGFloat { self == .large ? 24 : self == .medium ? 20 : 17 }
}

/// Experimental ways the mic returns after Stop (start stays as it is).
enum StopTransition: String, CaseIterable, Identifiable {
    /// The reverse of start: the square shrinks while the mic fades in.
    case mirror
    /// The square shrinks first; the mic fades in after a beat.
    /// Beat / fade: 0.16 / 0.18 s, 0.13 / 0.165 s (medium), 0.10 / 0.15 s (fast).
    case sequential, sequentialMedium, sequentialFast
    /// The mic grows in from slightly smaller while the square shrinks.
    case grow
    /// Nothing changes size: the square fades out as the mic fades in.
    case crossfade
    static let storageKey = "stopTransition"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mirror: "Mirror"
        case .sequential: "Sequential"
        case .sequentialMedium: "Seq. medium"
        case .sequentialFast: "Seq. fast"
        case .grow: "Grow"
        case .crossfade: "Crossfade"
        }
    }

    /// When, after Stop, the mic (and "Recording saved") start to appear,
    /// and how long they take to fade in.
    var beat: Double {
        switch self {
        case .sequential: 0.16
        case .sequentialMedium: 0.13
        case .sequentialFast: 0.10
        case .mirror, .grow, .crossfade: 0
        }
    }
    var fade: Double {
        switch self {
        case .sequential: 0.18
        case .sequentialMedium: 0.165
        case .sequentialFast: 0.15
        case .mirror, .grow, .crossfade: 0.2
        }
    }

    /// Insertion of the mic glyph after Stop; removal at start stays a fade.
    var micTransition: AnyTransition {
        let appear: AnyTransition
        switch self {
        case .mirror, .crossfade:
            return .opacity
        case .grow:
            appear = .scale(scale: 0.6).combined(with: .opacity)
        case .sequential, .sequentialMedium, .sequentialFast:
            appear = .opacity.animation(.easeOut(duration: fade).delay(beat))
        }
        return .asymmetric(insertion: appear, removal: .opacity)
    }

    /// The stop square grows in at start in every variant; at Stop it
    /// shrinks away, or fades in place in Crossfade.
    var squareTransition: AnyTransition {
        .asymmetric(insertion: .scale(scale: 0.01),
                    removal: self == .crossfade ? .opacity : .scale(scale: 0.01))
    }
}

/// How Stop confirms that the take was written.
enum SavedFeedback: String, CaseIterable, Identifiable {
    /// The button turns green with a check, then returns.
    case check
    /// The button keeps two states; "Recording saved" shows to its left.
    case label
    static let storageKey = "savedFeedback"
    var id: String { rawValue }
    var title: String { self == .check ? "Check" : "Label" }
}
