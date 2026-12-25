// Turns the sheet's position (`SheetDrag`) into the offsets of the layers in
// `PaperWorkspace`: the menu, the sync panel, the dimming, the paper and the
// quick actions.

import SwiftUI

/// Where the paper sits for a swipe distance: over the menu (right), over
/// sync (left), or narrowed as far as a saved note's quick actions, with
/// some resistance beyond them.
struct SheetGeometry {
    let drag: SheetDrag
    let width: CGFloat
    let strip: CGFloat
    let base: CGFloat
    let showing: SheetSide

    @MainActor var offset: CGFloat {
        drag.active ? Self.visual(raw: drag.raw, showing: drag.showing, width: width, strip: strip)
            : Self.visual(raw: base, showing: showing, width: width, strip: strip)
    }

    static func visual(raw: CGFloat, showing: SheetSide, width: CGFloat, strip: CGFloat) -> CGFloat {
        switch showing {
        case .menu: min(width, max(0, raw))
        case .sync: min(0, max(-width, raw))
        case .actions: min(0, raw < -strip ? -strip + (raw + strip) * 0.25 : raw)
        }
    }

    /// The inverse of `visual` inside its range (undoes the strip's resistance).
    static func raw(visual: CGFloat, showing: SheetSide, strip: CGFloat) -> CGFloat {
        showing == .actions && visual < -strip ? -strip + (visual + strip) / 0.25 : visual
    }
}

/// One layer's response to the swipe. Its body is the only place that reads
/// the distance, so SwiftUI re-renders these modifiers and not their content.
struct Slide: ViewModifier {
    enum Layer {
        case menu(open: Bool), sync, dim
        /// `narrows`: the note's right edge follows the strip; `pinned`: the
        /// actions slide over a note that stays put.
        case paper(narrows: Bool, pinned: Bool)
        case actions(flat: Bool)
    }
    let sheet: SheetGeometry
    let layer: Layer

    func body(content: Content) -> some View {
        let offset = sheet.offset
        let width = sheet.width
        switch layer {
        case .menu(let open):
            content
                .offset(x: (offset - width) * 0.25)
                .allowsHitTesting(open && !sheet.drag.active)
        case .sync:
            content.offset(x: (offset + width) * 0.25)
        case .dim:
            // The covered panel brightens as the page slides away.
            content.opacity(0.08 * (1 - abs(offset) / width))
        case .paper(let narrows, let pinned):
            content
                .overlay(alignment: .trailing) {
                    if narrows && offset < 0 {
                        Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: narrows ? width + offset : width)
                .offset(x: pinned ? 0 : offset)
        case .actions(let flat):
            content
                .shadow(color: .black.opacity(flat ? 0 : 0.1 * min(1, -offset / sheet.strip)), radius: 12)
                .offset(x: sheet.strip + offset)
        }
    }
}
