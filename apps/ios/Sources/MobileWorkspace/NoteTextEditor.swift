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
    /// Pulling down past the first line opens the previous note, when there is one.
    var canPullDown = false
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
        } else if view.markedTextRange == nil && view.text != text {
            replaceText(in: view)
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
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var editor: NoteTextEditor
        var level = 0
        var style = ""
        /// Fixed once the drag is recognized: true up (new note), false down (previous).
        var upward: Bool?
        var declined = false
        var focusPending = false
        var holdingContent = false
        init(_ editor: NoteTextEditor) { self.editor = editor }
        func textViewDidChange(_ view: UITextView) { editor.text = view.text }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            editor.editable
        }

        private func overscroll(_ view: UIScrollView) -> CGFloat {
            let bottom = max(-view.adjustedContentInset.top,
                             view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            return max(0, view.contentOffset.y - bottom)
        }

        func scrollViewDidScroll(_ view: UIScrollView) {
            guard holdingContent else { return }
            let distance = overscroll(view)
            // Only counter rubber-banding beyond the last line. UIKit keeps
            // ownership of the scroll position, selection and normal scrolling.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer.sublayerTransform = CATransform3DMakeTranslation(0, distance, 0)
            CATransaction.commit()
            if distance == 0 { holdingContent = false }
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { editor.tapped() }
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
                // Down: the text rubber-bands under the finger (the hint sits
                // in the gap above it). Up: the text stays put.
                let distance = upward ? overscroll(view) : (editor.canPullDown ? max(0, -view.contentOffset.y) : 0)
                if upward && distance > 0 { holdingContent = true; scrollViewDidScroll(view) }
                // Each level holds until the pull retreats a little below it.
                var next = 0
                if editor.editable {
                    if upward && editor.canPullFar && distance >= (level == 2 ? 133 : 150) { next = 2 }
                    else if distance >= (level >= 1 ? 83 : 100) { next = 1 }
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
