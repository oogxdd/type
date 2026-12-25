// The timings of a page being filed when it is pulled up (`PaperPage.filePage`).

import Foundation

/// Pull-up filing presets, both based on React Native's "pause" transition
/// (`apps/mobile/src/domain/capture-motion.ts`). Device-local preference.
enum FilingTransition: String, CaseIterable, Identifiable {
    /// RN timings; the blank page takes focus once the old text is covered.
    case standard
    /// First half compressed ~0.52x; focus at 200 ms with the placeholder.
    case quick

    static let storageKey = "filingTransition"
    var id: String { rawValue }
    var title: String { self == .standard ? "Standard" : "Quick" }

    struct Fade { var delay: Double; var duration: Double }

    /// Seconds from release. `handoff` saves and focuses the new page; the
    /// placeholder starts at `placeholderStart`, or with the caret if later.
    var hint: Fade { self == .standard ? Fade(delay: 0, duration: 0.179) : Fade(delay: 0, duration: 0.094) }
    var oldText: Fade { self == .standard ? Fade(delay: 0.078, duration: 0.303) : Fade(delay: 0.041, duration: 0.159) }
    var strip: Fade { self == .standard ? Fade(delay: 0.370, duration: 0.078) : Fade(delay: 0.194, duration: 0.041) }
    var handoff: Double { self == .standard ? 0.381 : 0.200 }
    var placeholderStart: Double { self == .standard ? 0.459 : 0.200 }
    var placeholderDuration: Double { 0.314 }
}
