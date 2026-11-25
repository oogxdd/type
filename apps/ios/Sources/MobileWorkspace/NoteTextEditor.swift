import SwiftUI
import UIKit

/// UIKit owns both normal scrolling and rubber-banding. A long page must
/// reach its actual bottom before its drag can file the page.
struct NoteTextEditor: UIViewRepresentable {
    @Binding var text: String
    var pageID: UUID
    var editable: Bool
    var filedPage: UUID?
    var pullChanged: (CGFloat, Bool) -> Void
    var seal: () -> Void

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
        view.textContainerInset = UIEdgeInsets(top: 56, left: 20, bottom: 88, right: 20)
        view.textContainer.lineFragmentPadding = 0
        view.keyboardDismissMode = .interactive
        view.showsVerticalScrollIndicator = false
        view.alwaysBounceVertical = true
        view.accessibilityLabel = "Current note"
        view.delegate = context.coordinator
        view.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.pan(_:)))
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let previousPage = context.coordinator.editor.pageID
        context.coordinator.editor = self
        if previousPage != pageID {
            context.coordinator.focusPending = filedPage == previousPage
            if !UIAccessibility.isReduceMotionEnabled {
                let transition = CATransition()
                transition.type = .moveIn
                transition.subtype = .fromBottom
                transition.duration = 0.26
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.layer.add(transition, forKey: "newPage")
            }
            view.undoManager?.removeAllActions()
            replaceText(in: view)
            view.selectedRange = NSRange(location: 0, length: 0)
            view.setContentOffset(.zero, animated: false)
        } else if view.text != text {
            replaceText(in: view)
        }
        view.isEditable = editable
        if filedPage == nil { context.coordinator.focusPending = false }
        if editable && context.coordinator.focusPending {
            context.coordinator.focusPending = false
            view.becomeFirstResponder()
        }
    }

    private func replaceText(in view: UITextView) {
        let attributes = view.typingAttributes
        view.attributedText = NSAttributedString(string: text, attributes: attributes)
        view.typingAttributes = attributes
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: NoteTextEditor
        var armed = false
        var vertical: Bool?
        var focusPending = false
        init(_ editor: NoteTextEditor) { self.editor = editor }
        func textViewDidChange(_ view: UITextView) { editor.text = view.text }
        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? UITextView else { return }
            switch gesture.state {
            case .began:
                vertical = nil
                armed = false
            case .changed:
                let bottom = max(-view.adjustedContentInset.top,
                                 view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
                let translation = gesture.translation(in: view)
                if vertical == nil {
                    if max(abs(translation.x), abs(translation.y)) < 12 { return }
                    if -translation.y >= 1.6 * abs(translation.x) { vertical = true }
                    else if translation.y > abs(translation.x) * 1.6 || abs(translation.x) > abs(translation.y) * 1.6 || hypot(translation.x, translation.y) >= 24 { vertical = false }
                }
                guard vertical == true else { return }
                let distance = max(0, view.contentOffset.y - bottom)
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
                editor.pullChanged(0, false)
                if commit { editor.seal() }
            default: break
            }
        }
    }
}

