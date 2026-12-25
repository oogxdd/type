// The Markdown text view, on UIKit because pulling past either end of the page
// opens another one: that needs the scroll view's own rubber-banding.

import SwiftUI
import UIKit

/// UIKit owns both normal scrolling and rubber-banding. A long page must
/// reach its actual bottom before its drag can file the page.
struct NoteTextEditor: UIViewRepresentable {
    @Binding var text: String
    var pageID: UUID
    var editable: Bool
    var keepKeyboard: Bool
    var filedPage: UUID?
    /// Distance past the last line and the reached level: 0, 1 (ready), 2 (far).
    var pullChanged: (CGFloat, Int) -> Void
    var seal: () -> Void
    /// Space above the first line (status bar) and below the last line.
    var chrome = UIEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
    var tapped: () -> Void = {}
    /// The caret was placed: the page is being written.
    var focused: () -> Void = {}
    /// How far the first line has scrolled up, clamped to `scrollReportLimit`
    /// (0 at the top or pulled past it). Reported only while it changes.
    var scrolled: (CGFloat) -> Void = { _ in }
    static let scrollReportLimit: CGFloat = 40
    /// Pulling down past the first line opens the previous note, when there is one.
    var canPullDown = false
    /// Whether the text stays put past either end instead of rubber-banding.
    var holdUp = true
    var holdDown = false
    var pullDownChanged: (CGFloat, Bool) -> Void = { _, _ in }
    var previous: () -> Void = {}
    /// Browsing back: a short pull up opens the next note, a far one files
    /// the page and starts a new note.
    var canPullFar = false
    var next: () -> Void = {}
    var font = UIFont.preferredFont(forTextStyle: .body)
    var textColor = UIColor.label

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear // The paper behind it carries the theme.
        applyStyle(to: view)
        context.coordinator.style = styleKey
        view.contentInsetAdjustmentBehavior = .never
        view.textContainerInset = textInsets
        view.textContainer.lineFragmentPadding = 0
        view.keyboardDismissMode = .interactive
        view.showsVerticalScrollIndicator = false
        view.alwaysBounceVertical = true
        view.accessibilityLabel = "Current note"
        view.delegate = context.coordinator
        view.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.pan(_:)))
        // Observe taps without taking them from caret placement or selection.
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }
    private var textInsets: UIEdgeInsets {
        UIEdgeInsets(top: 56 + chrome.top, left: 20, bottom: chrome.bottom, right: 20)
    }

    /// The React Native paper uses a line height of 1.53 times the font size.
    private var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.53 * font.pointSize / font.lineHeight
        return [.font: font, .foregroundColor: textColor, .paragraphStyle: paragraph]
    }

    private var styleKey: String { "\(font.fontName) \(font.pointSize) \(textColor.hex)" }

    private func applyStyle(to view: UITextView) {
        view.font = font
        view.textColor = textColor
        view.tintColor = textColor
        view.typingAttributes = attributes
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.textContainerInset != textInsets { view.textContainerInset = textInsets }
        // A new theme, font or size restyles the text in place.
        if context.coordinator.style != styleKey && view.markedTextRange == nil {
            context.coordinator.style = styleKey
            let selection = view.selectedRange
            applyStyle(to: view)
            replaceText(in: view)
            view.selectedRange = selection
        }
        let previousPage = context.coordinator.editor.pageID
        context.coordinator.editor = self
        if previousPage != pageID {
            context.coordinator.focusPending = filedPage == previousPage
            view.undoManager?.removeAllActions()
            replaceText(in: view)
            view.selectedRange = NSRange(location: 0, length: 0)
            view.setContentOffset(.zero, animated: false)
        } else if view.markedTextRange == nil && text != context.coordinator.shown {
            // `shown` is the string this view last reported or was given:
            // usually the same storage as `text`, so the check is O(1),
            // unlike reading `view.text` back from the text storage.
            if view.text != text { replaceText(in: view) } else { context.coordinator.shown = text }
        }
        // Filing and the save after it are briefly non-editable. Keep the
        // keyboard up (edits are still refused by shouldChangeTextIn).
        let acceptsInput = editable || (view.isFirstResponder && (keepKeyboard || filedPage != nil))
        if view.isEditable != acceptsInput { view.isEditable = acceptsInput }
        if filedPage == nil { context.coordinator.focusPending = false }
        if editable && context.coordinator.focusPending {
            context.coordinator.focusPending = false
            // Already focused through filing: re-focusing reloads the input
            // view and can drop the software keyboard.
            if !view.isFirstResponder { view.becomeFirstResponder() }
        }
    }

    private func replaceText(in view: UITextView) {
        let attributes = view.typingAttributes
        view.attributedText = NSAttributedString(string: text, attributes: attributes)
        view.typingAttributes = attributes
        (view.delegate as? Coordinator)?.shown = text
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var editor: NoteTextEditor
        var level = 0
        var style = ""
        /// Fixed once the drag is recognized: true up (new note), false down (previous).
        var upward: Bool?
        var declined = false
        var focusPending = false
        /// The end whose rubber-band is being countered: true bottom, false top.
        var holding: Bool?
        init(_ editor: NoteTextEditor) { self.editor = editor }
        /// The text as the view holds it, for `updateUIView`'s cheap check.
        var shown = ""
        func textViewDidChange(_ view: UITextView) {
            let value = view.text ?? ""
            shown = value
            editor.text = value
        }
        var reportedOffset: CGFloat = 0
        /// The tap that places the caret must not bring the controls back.
        var focusedAt: TimeInterval = 0
        func textViewDidBeginEditing(_ view: UITextView) {
            focusedAt = CACurrentMediaTime()
            editor.focused()
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            editor.editable
        }

        private func overscroll(_ view: UIScrollView) -> CGFloat {
            let bottom = max(-view.adjustedContentInset.top,
                             view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            return max(0, view.contentOffset.y - bottom)
        }

        private func overscrollTop(_ view: UIScrollView) -> CGFloat {
            max(0, -view.contentOffset.y - view.adjustedContentInset.top)
        }

        func scrollViewDidScroll(_ view: UIScrollView) {
            // Reported after this pass: scrolling can happen inside a SwiftUI update.
            // Clamped, so a long scroll costs no SwiftUI updates.
            let offset = min(NoteTextEditor.scrollReportLimit,
                             max(0, (view.contentOffset.y + view.adjustedContentInset.top).rounded()))
            if offset != reportedOffset {
                reportedOffset = offset
                let report = editor.scrolled
                DispatchQueue.main.async { report(offset) }
            }
            guard let bottom = holding else { return }
            let distance = bottom ? overscroll(view) : overscrollTop(view)
            // Only counter rubber-banding beyond the first or last line. UIKit
            // keeps the scroll position, selection and normal scrolling.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer.sublayerTransform = CATransform3DMakeTranslation(0, bottom ? distance : -distance, 0)
            CATransaction.commit()
            if distance == 0 { holding = nil }
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended && CACurrentMediaTime() - focusedAt > 0.4 { editor.tapped() }
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? UITextView else { return }
            switch gesture.state {
            case .began:
                upward = nil
                declined = false
                level = 0
            case .changed:
                let translation = gesture.translation(in: view)
                if upward == nil && !declined {
                    if max(abs(translation.x), abs(translation.y)) < 12 { return }
                    if abs(translation.y) >= 1.6 * abs(translation.x) { upward = translation.y < 0 }
                    else if abs(translation.x) > abs(translation.y) * 1.6 || hypot(translation.x, translation.y) >= 24 { declined = true }
                }
                guard let upward else { return }
                // The pull style decides whether the text follows the finger
                // or stays put (`holdUp`, `holdDown`).
                // Down is reported without a previous note too, so the page
                // can say there is none; it just never arms.
                let distance = upward ? overscroll(view) : (editor.editable ? overscrollTop(view) : 0)
                if distance > 0 && (upward ? editor.holdUp : editor.holdDown) { holding = upward; scrollViewDidScroll(view) }
                // Each level holds until the pull retreats a little below it.
                var next = 0
                if editor.editable {
                    if upward && editor.canPullFar && distance >= (level == 2 ? 133 : 150) { next = 2 }
                    else if (upward || editor.canPullDown) && distance >= (level >= 1 ? 83 : 100) { next = 1 }
                }
                if next != level {
                    if next > level { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    level = next
                }
                if upward { editor.pullChanged(distance, level) } else { editor.pullDownChanged(distance, level > 0) }
            case .ended, .cancelled, .failed:
                let reached = gesture.state == .ended && editor.editable ? level : 0
                let wasUpward = upward
                level = 0
                upward = nil
                declined = false
                switch (wasUpward, reached) {
                case (true?, 2): editor.seal()
                case (true?, 1): if editor.canPullFar { editor.next() } else { editor.seal() }
                case (false?, 1): editor.previous()
                case (false?, _): editor.pullDownChanged(0, false)
                default: editor.pullChanged(0, 0)
                }
            default: break
            }
        }
    }
}

/// Puts the note's keyboard away, whoever holds the focus.
@MainActor func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
