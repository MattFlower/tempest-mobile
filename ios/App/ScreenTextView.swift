import SwiftUI
import UIKit

/// An agent's history and screen as monospaced text that can be selected,
/// a range at a time. (SwiftUI's `Text` selects all or nothing on iOS.)
///
/// Wrapped, long lines fold at the width of the phone. Unwrapped, they keep
/// the terminal's columns and the view scrolls sideways as well. Either
/// way it stays at the bottom while it is there, as a terminal does, and
/// keeps its place when the user has scrolled up to read.
struct ScreenTextView: UIViewRepresentable {
    /// A line about the history, shown above it in grey.
    var note: String?
    var above: String
    var screen: String
    var wraps: Bool

    func makeUIView(context: Context) -> ScreenScrollView { ScreenScrollView() }

    func updateUIView(_ view: ScreenScrollView, context: Context) {
        view.show(note: note, above: above, screen: screen, wraps: wraps)
    }
}

final class ScreenScrollView: UIScrollView {
    private let text = UITextView()
    private var shown: (note: String?, above: String, screen: String)?
    private var wraps = true
    private var laidOut: (width: CGFloat, size: CGSize)?
    private var followsEnd = true
    private var lastHeight: CGFloat = 0

    /// Twelve points at the default text size, scaled with Dynamic Type.
    private static var font: UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 12, weight: .regular), maximumPointSize: 30)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.isScrollEnabled = false
        text.backgroundColor = .clear
        text.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        text.textContainer.lineFragmentPadding = 0
        text.adjustsFontForContentSizeCategory = false
        text.dataDetectorTypes = []
        text.accessibilityLabel = "Agent screen"
        addSubview(text)
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (view: ScreenScrollView, _) in
            view.redraw()
        }
    }

    /// Symbols a terminal draws as plain glyphs (⏺, ✔, ▶) would come out as
    /// colour emoji here. The text variation selector after each asks for
    /// the glyph, as the Mac shows it.
    static func asText(_ string: String) -> String {
        var out = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in string.unicodeScalars {
            if let last = previous, scalar.value != 0xFE0F, scalar.value != 0xFE0E,
                scalar.value != 0x200D, last.value > 0xFF, last.properties.isEmoji,
                !last.properties.isEmojiPresentation
            {
                out.append("\u{FE0E}")
            }
            out.append(scalar)
            previous = scalar
        }
        if let last = previous, last.value > 0xFF, last.properties.isEmoji,
            !last.properties.isEmojiPresentation
        {
            out.append("\u{FE0E}")
        }
        return String(out)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(note: String?, above: String, screen: String, wraps: Bool) {
        let same = shown.map { $0 == (note, above, screen) } ?? false
        guard !same || wraps != self.wraps else { return }
        self.wraps = wraps
        shown = (note, above, screen)
        redraw()
    }

    private func redraw() {
        guard let shown else { return }
        followsEnd = isAtEnd || self.text.attributedText.length == 0
        let font = Self.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        let plain: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ]
        let content = NSMutableAttributedString()
        if let note = shown.note {
            var quiet = plain
            quiet[.foregroundColor] = UIColor.secondaryLabel
            let wrapped = NSMutableParagraphStyle()
            wrapped.lineBreakMode = .byWordWrapping
            wrapped.paragraphSpacing = font.lineHeight / 2
            quiet[.paragraphStyle] = wrapped
            quiet[.font] = UIFont.preferredFont(forTextStyle: .footnote)
            content.append(NSAttributedString(string: note + "\n", attributes: quiet))
        }
        if !shown.above.isEmpty {
            content.append(
                NSAttributedString(string: Self.asText(shown.above) + "\n", attributes: plain))
        }
        content.append(NSAttributedString(string: Self.asText(shown.screen), attributes: plain))

        // Setting the text drops the selection; put it back where it was,
        // so that text can be selected on a screen that redraws.
        let selection = text.selectedRange
        text.attributedText = content
        if selection.length > 0, selection.upperBound <= content.length {
            text.selectedRange = selection
        }
        laidOut = nil
        setNeedsLayout()
    }

    /// Whether the end of the text is in view (or nearly).
    private var isAtEnd: Bool {
        contentOffset.y >= contentSize.height - bounds.height + adjustedContentInset.bottom - 40
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        // The bar below grew or shrank (a notice, the keyboard): stay at
        // the end if that is where it was.
        let height = bounds.height
        if height != lastHeight, let done = laidOut, done.width == width {
            let wasAtEnd =
                contentOffset.y >= done.size.height - lastHeight + adjustedContentInset.bottom - 40
            if wasAtEnd { scrollToEnd(of: done.size) }
        }
        lastHeight = height
        if laidOut?.width != width {
            if laidOut != nil { followsEnd = followsEnd || isAtEnd }
            var size: CGSize
            if wraps {
                size = text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                size.width = width
            } else {
                // As wide as its longest line, and no narrower than the view.
                size = text.sizeThatFits(
                    CGSize(width: CGFloat(50_000), height: .greatestFiniteMagnitude))
                size.width = max(width, min(size.width, 50_000))
            }
            laidOut = (width, size)
            text.frame = CGRect(origin: .zero, size: size)
            contentSize = size
            if followsEnd { scrollToEnd(of: size) }
        }
    }

    private func scrollToEnd(of size: CGSize) {
        let bottom = size.height - bounds.height + adjustedContentInset.bottom
        setContentOffset(
            CGPoint(x: -adjustedContentInset.left, y: max(-adjustedContentInset.top, bottom)),
            animated: false)
    }
}
