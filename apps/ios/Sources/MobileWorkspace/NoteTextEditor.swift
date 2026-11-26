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
    var pullChanged: (CGFloat, Bool) -> Void
    var seal: () -> Void
    /// Space above the first line (status bar) and below the last line.
    var chrome = UIEdgeInsets(top: 0, left: 0, bottom: 88, right: 0)
    var tapped: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        let font = UIFont.preferredFont(forTextStyle: .body)
        let paragraph = NSMutableParagraphStyle()
        // The React Native paper uses a line height of 1.53 times the font size.
        paragraph.lineHeightMultiple = 1.53 * font.pointSize / font.lineHeight
        view.font = font
        view.typingAttributes[.paragraphStyle] = paragraph
        view.adjustsFontForContentSizeCategory = true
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

    func updateUIView(_ view: UITextView, context: Context) {
        if view.textContainerInset != textInsets { view.textContainerInset = textInsets }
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
        var armed = false
        var vertical: Bool?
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
                vertical = nil
                armed = false
            case .changed:
                let translation = gesture.translation(in: view)
                if vertical == nil {
                    if max(abs(translation.x), abs(translation.y)) < 12 { return }
                    if -translation.y >= 1.6 * abs(translation.x) { vertical = true }
                    else if translation.y > abs(translation.x) * 1.6 || abs(translation.x) > abs(translation.y) * 1.6 || hypot(translation.x, translation.y) >= 24 { vertical = false }
                }
                guard vertical == true else { return }
                let distance = overscroll(view)
                if distance > 0 { holdingContent = true; scrollViewDidScroll(view) }
                let next = editor.editable && distance >= (armed ? 83 : 100)
                if next != armed {
                    armed = next
                    if next { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }
                editor.pullChanged(distance, armed)
            case .ended, .cancelled, .failed:
                let commit = armed && gesture.state == .ended && editor.editable
                armed = false
                vertical = nil
                if commit { editor.seal() } else { editor.pullChanged(0, false) }
            default: break
            }
        }
    }
}
