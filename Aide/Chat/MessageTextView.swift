import SwiftUI
import UIKit

/// The message box's text field. It is a `UITextView` so that a long-press **Paste** can take a
/// picture from the clipboard - a screenshot copied from the screenshot editor or Photos - which a
/// SwiftUI `TextField` cannot: its Paste takes only text. Text paste works as before. It grows
/// from one line to five, then scrolls.
struct MessageTextView: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// Pictures pasted from the clipboard; they go into the box, never straight to Friday.
    var onPasteImages: ([UIImage]) -> Void
    /// Where the cursor is, so spoken words go in there; and where to put it after them.
    var cursor: MessageCursor
    /// False while the mic listens: the words heard are shown, and typing waits until it stops.
    var isEditable = true

    static let font = UIFont.systemFont(ofSize: 18)
    static let verticalInset: CGFloat = 13
    static let mostLines: CGFloat = 5

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, cursor: cursor)
    }

    func makeUIView(context: Context) -> PastingTextView {
        let view = PastingTextView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.adjustsFontForContentSizeCategory = false
        view.textColor = UIColor(Theme.textPrimary)
        view.tintColor = UIColor(Theme.accent)
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = UIEdgeInsets(top: Self.verticalInset, left: 0, bottom: Self.verticalInset, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .send
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = "Message"

        let label = UILabel()
        label.font = Self.font
        label.textColor = UIColor(Theme.textSecondary)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isAccessibilityElement = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.verticalInset),
        ])
        view.placeholderLabel = label
        view.onPasteImages = onPasteImages
        return view
    }

    func updateUIView(_ view: PastingTextView, context: Context) {
        context.coordinator.text = $text
        if view.text != text {
            view.text = text
        }
        if view.isEditable != isEditable {
            view.isEditable = isEditable
        }
        if let place = cursor.takePlacement() {
            let end = (view.text as NSString).length
            view.selectedRange = NSRange(location: min(max(place, 0), end), length: 0)
        }
        view.onPasteImages = onPasteImages
        view.placeholderLabel?.text = placeholder
        view.placeholderLabel?.isHidden = !text.isEmpty
        view.accessibilityHint = placeholder
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PastingTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 240
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let tallest = Self.font.lineHeight * Self.mostLines + Self.verticalInset * 2
        let scrolls = fitted.height > tallest
        if uiView.isScrollEnabled != scrolls {
            uiView.isScrollEnabled = scrolls
        }
        return CGSize(width: width, height: min(fitted.height, tallest))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        let cursor: MessageCursor

        init(text: Binding<String>, cursor: MessageCursor) {
            self.text = text
            self.cursor = cursor
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            cursor.location = textView.selectedRange.location
        }
    }
}

/// Where the message box's cursor is, in UTF-16 units as `UITextView` counts them. A plain object,
/// not observed: the text view writes it as the cursor moves, and the mic reads it when tapped.
@MainActor
final class MessageCursor {
    /// Nil until the box has had a cursor; then spoken words go at the end.
    var location: Int?
    private var placement: Int?

    /// Puts the cursor here the next time the box is drawn.
    func place(_ location: Int) {
        placement = location
        self.location = location
    }

    func takePlacement() -> Int? {
        defer { placement = nil }
        return placement
    }
}

/// A text view whose Paste also takes pictures from the clipboard.
final class PastingTextView: UITextView {
    var onPasteImages: (([UIImage]) -> Void)?
    var placeholderLabel: UILabel?

    /// Paste is offered when the clipboard holds a picture, not only text. Asking whether it holds
    /// one does not read it, so iOS shows no paste notice until he taps Paste.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Pictures on the clipboard go into the box; text on it is pasted as text, as before.
    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        guard board.hasImages, let images = board.images, !images.isEmpty else {
            super.paste(sender)
            return
        }
        onPasteImages?(images)
        if board.hasStrings {
            super.paste(sender)
        }
    }
}
