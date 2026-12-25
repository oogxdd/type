// The paper as a sheet over the panels: which panel it uncovers, and where it
// stands while a finger or the settling animation moves it.

import SwiftUI

/// The panel under the paper: the menu (swipe right) or sync (swipe left).
/// On a saved note, swiping left reveals quick actions instead of sync.
enum SheetSide { case menu, sync, actions }

extension Animation {
    /// Panels, pushed folders and the page's controls. Matches the React
    /// Native shell: 220 ms Reanimated `withTiming` (quadratic ease-in-out)
    /// for buttons and released swipes alike.
    static func panel(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.455, 0.03, 0.515, 0.955, duration: 0.22)
    }
}

/// Where the sheet stands while a swipe or a settle owns it: the finger's
/// position, then eased frame by frame to the open panel's. At rest the
/// workspace's panel state places it instead.
///
/// The position and its side live here together, not as a distance from the
/// workspace's base: `Slide` sees this object's changes in the same pass,
/// but a new base only once the workspace re-renders, sometimes a frame
/// later. A distance applied to the old base put the sheet on the far side
/// for that frame, and the panel animation then ran from there.
///
/// Observed only by `Slide` (and `settling`, which changes twice per settle,
/// by the gesture).
@Observable @MainActor final class SheetDrag: NSObject {
    /// Whether `raw` and `showing` place the sheet (a swipe or a settle).
    private(set) var active = false
    /// The sheet's position before its side's clamp (`SheetGeometry.visual`).
    private(set) var raw: CGFloat = 0
    private(set) var showing: SheetSide = .menu
    private(set) var settling = false
    @ObservationIgnored private(set) var width: CGFloat = 0
    @ObservationIgnored private(set) var strip: CGFloat = 0
    @ObservationIgnored private var origin: CGFloat = 0
    @ObservationIgnored private var from: CGFloat = 0
    @ObservationIgnored private var target: CGFloat = 0
    @ObservationIgnored private var began: CFTimeInterval = 0
    @ObservationIgnored private var link: CADisplayLink?
    /// React Native's 220 ms `withTiming`.
    static let duration: CFTimeInterval = 0.22

    /// Layout, for changes made outside the canvas (buttons, swipe release).
    func measure(width: CGFloat, strip: CGFloat) {
        self.width = width
        self.strip = strip
    }

    /// The position for a panel state: this one's while active.
    func position(base: CGFloat) -> CGFloat { active ? raw : base }

    /// A swipe takes the sheet from where it stands, settling or not. At
    /// rest it starts from the panel state's `base`.
    func grab(base: CGFloat, showing: SheetSide) {
        stop()
        if !active {
            raw = base
            if self.showing != showing { self.showing = showing }
            active = true
        }
        origin = raw
    }

    func follow(_ distance: CGFloat) { raw = origin + distance }

    /// Eases the sheet from `start` to the new panel state's `base`.
    func settle(from start: CGFloat, to base: CGFloat, showing: SheetSide, animated: Bool) {
        stop()
        if self.showing != showing { self.showing = showing }
        target = base
        guard animated, abs(start - base) > 0.5 else {
            raw = base
            active = false
            return
        }
        raw = start
        from = start
        if !active { active = true }
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        settling = true
    }

    private func stop() {
        link?.invalidate()
        link = nil
        if settling { settling = false }
    }

    @objc private func step(_ link: CADisplayLink) {
        let t = min(1, (link.targetTimestamp - began) / Self.duration)
        // Quadratic ease-in-out, Reanimated's default `withTiming` curve.
        let eased = t < 0.5 ? 2 * t * t : 1 - (2 - 2 * t) * (2 - 2 * t) / 2
        raw = target + (from - target) * (1 - eased)
        if t >= 1 {
            raw = target
            stop()
            active = false
        }
    }
}
