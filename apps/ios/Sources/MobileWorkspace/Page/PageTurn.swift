// What the paper needs to know about the open page, and the state of the
// transition that replaces it: a page filed by pulling up, or the previous or
// next note opened by pulling past an end.

import Foundation

/// The page in the editor, as the app describes it.
struct PageContent {
    let id: UUID
    /// A saved note opened by browsing rather than the page being written:
    /// no Record or placeholder, the date on top and the player under it.
    let viewing: Bool
    let date: Date?
    /// The page being written already has a take.
    let attached: Bool
    /// The page's finished take, if any, for the player.
    let audio: URL?
    /// A saved note can still have a transcript when its audio is off-device.
    let audioUnavailable: String?
}

/// The pages a pull leads to. Each closure returns false if the page stayed.
struct PageNeighbors {
    /// Files this page and starts a blank one.
    let new: () async -> Bool
    /// Opens the note before the current one (pull down from the top).
    let previous: (() async -> Bool)?
    let hasPrevious: Bool
    /// While browsing back, the note after this one (a short pull up).
    let next: (() async -> Bool)?
    let hasNext: Bool
}

/// The transition's state. A value, not an observable object: each
/// `withAnimation` in `PaperPage` then carries the opacities it set, in the
/// same update as the owner's new page. Follows React Native's "pause"
/// fresh-note transition.
struct PageTurn {
    /// The page is being filed; a blank one replaces it.
    var filing = false
    /// The previous or next note is being opened.
    var browsing = false
    var steppingForward = false
    /// The page last filed: its successor takes the keyboard and keeps the
    /// controls as they were.
    var filedPage: UUID?
    var oldOpacity = 1.0
    /// The blank page's placeholder (and Record, when it was hidden) fade in
    /// on this; it may keep fading after the editor has been handed over.
    var freshOpacity = 1.0
    var recordFades = false
    var hintOpacity = 1.0
    var stripOpacity = 1.0
    var topHintOpacity = 1.0

    /// A pull, filing or browsing transition owns the page.
    var active: Bool { filing || browsing }
}
