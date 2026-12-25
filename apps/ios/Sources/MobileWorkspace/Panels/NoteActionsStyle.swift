// How a saved note's quick actions appear: the experiments picked in Settings →
// Additional appearance → Note actions. `QuickActions` draws them.

import Foundation

/// Experiment: how quick actions appear on a saved note, combined with
/// "Note shifts left" (`shiftKey`).
///
/// Owner's ranking so far (2026-11-26):
/// 1. Overlay flat + shift — the default.
/// 2. Overlay without shift.
/// 3. Overlay flat without shift — so-so, kept as a fallback.
/// Narrow (with or without shift) is out of the running.
enum NoteActionsStyle: String, CaseIterable, Identifiable {
    /// The note narrows from the right; its left edge stays put.
    case narrow
    /// The actions slide in over the note's right edge, with a shadow.
    case overlay
    /// The same, on the tinted background of Narrow and without a shadow.
    case overlayFlat
    static let storageKey = "noteActionsStyle"
    static let shiftKey = "noteActionsShift"
    static let fullHeightKey = "noteActionsFullHeight"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .narrow: "Narrow"
        case .overlay: "Overlay"
        case .overlayFlat: "Overlay flat"
        }
    }
}

/// Experiment: the quick actions strip's width (share of the screen, capped).
enum NoteActionsWidth: String, CaseIterable, Identifiable {
    /// 30%, at most 136 pt (~117 pt on a 390 pt iPhone).
    case standard
    /// 36%, at most 164 pt (~140 pt).
    case wider
    /// 44%, at most 200 pt (~172 pt).
    case widest
    static let storageKey = "noteActionsWidth"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .wider: "Wider"
        case .widest: "Widest"
        }
    }
    var fraction: CGFloat {
        switch self {
        case .standard: 0.30
        case .wider: 0.36
        case .widest: 0.44
        }
    }
    var limit: CGFloat {
        switch self {
        case .standard: 136
        case .wider: 164
        case .widest: 200
        }
    }
}
