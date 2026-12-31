import SwiftUI
import TempestKit
import UIKit

/// An agent's history and screen as text that can be selected, a range at a
/// time. (SwiftUI's `Text` selects all or nothing on iOS.)
///
/// Wrapped, it is laid out again for the width of the phone. Unwrapped, it
/// keeps the terminal's columns and the view scrolls sideways as well. Either
/// way it stays at the bottom while it is there, as a terminal does, and
/// keeps its place when the user has scrolled up to read.
struct ScreenTextView: UIViewRepresentable {
    /// A line about the history, shown above it in grey.
    var note: String?
    var above: String
    var screen: String
    /// How wide the terminal on the Mac is.
    var columns: Int
    var wraps: Bool

    func makeUIView(context: Context) -> ScreenScrollView { ScreenScrollView() }

    func updateUIView(_ view: ScreenScrollView, context: Context) {
        view.show(
            .init(note: note, above: above, screen: screen, columns: columns, wraps: wraps))
    }
}

final class ScreenScrollView: UIScrollView, UIScrollViewDelegate {
    struct Content: Equatable {
        var note: String?
        var above: String
        var screen: String
        var columns: Int
        var wraps: Bool
    }

    private let text = UITextView()
    private var shown: Content?
    private var wraps: Bool { shown?.wraps ?? true }
    /// The history as it was last drawn, and the reader that goes on from
    /// its end: the screen changes every second, and it does not.
    private var history: (of: Content, text: NSAttributedString, reader: ScreenReader)?
    private var laidOut: (width: CGFloat, size: CGSize)?
    private var followsEnd = true
    /// The character the user scrolled to the top, and how far into it. Nil
    /// at the end, which is followed. Kept while the phone is unfolded and
    /// all of the text may be in view, for when it is folded again.
    private var place: (character: Int, below: CGFloat)?
    private var lastHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.isScrollEnabled = false
        text.backgroundColor = .clear
        text.textContainerInset = UIEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        text.textContainer.lineFragmentPadding = 0
        text.adjustsFontForContentSizeCategory = false
        text.dataDetectorTypes = []
        text.accessibilityLabel = "Agent screen"
        // The text starts with old history. This is the part that matters.
        text.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Read the last lines") { [weak self] _ in
                guard let self, let screen = self.shown?.screen else { return false }
                say(spokenLines(screen, last: 12))
                return true
            }
        ]
        text.textLayoutManager?.delegate = self
        addSubview(text)
        alwaysBounceVertical = true
        delegate = self
        keyboardDismissMode = .interactive
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (view: ScreenScrollView, _) in
            view.history = nil
            view.redraw()
        }
        // What is behind the text is drawn by hand.
        registerForTraitChanges([UITraitAccessibilityContrast.self]) {
            (view: ScreenScrollView, _) in
            view.redraw()
        }
        overrideUserInterfaceStyle = .dark
        backgroundColor = UIColor(TempestPalette.base)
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

    func show(_ content: Content) {
        guard content != shown else { return }
        shown = content
        redraw()
    }

    private func redraw() {
        guard let shown else { return }
        followsEnd = isAtEnd || self.text.attributedText.length == 0
        if followsEnd { place = nil }
        let drawing = ScreenDrawing(wraps: shown.wraps)
        var above = shown
        above.screen = ""
        if history?.of != above {
            var reader = ScreenReader(columns: shown.columns)
            let text = NSMutableAttributedString()
            if let note = shown.note { text.append(drawing.note(note)) }
            if !shown.above.isEmpty { text.append(drawing.text(reader.read(shown.above))) }
            history = (above, text, reader)
        }
        let content = NSMutableAttributedString()
        if let history {
            content.append(history.text)
            var reader = history.reader
            content.append(drawing.text(reader.read(shown.screen)))
        }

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
            // Folded, unfolded or turned: keep the line that was at the top
            // at the top, unless the end was in view.
            let turned = laidOut != nil
            if turned { followsEnd = place == nil }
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
            if followsEnd {
                scrollToEnd(of: size)
            } else if turned, let place,
                let first = text.position(from: text.beginningOfDocument, offset: place.character)
            {
                text.layoutIfNeeded()
                let y = text.caretRect(for: first).minY + place.below
                let end = size.height - bounds.height + adjustedContentInset.bottom
                // This way also stops a scroll that is still coasting.
                setContentOffset(
                    CGPoint(
                        x: contentOffset.x,
                        y: max(-adjustedContentInset.top, min(y - adjustedContentInset.top, end))),
                    animated: false)
                self.place = place
            } else if !turned {
                // New text under an unmoved view: another character is at
                // the top now.
                text.layoutIfNeeded()
                placeChosen()
            }
        }
    }

    /// Noted all along, not when the scroll comes to rest: the phone can be
    /// folded while it still coasts.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isDragging || isDecelerating, bounds.width == laidOut?.width else { return }
        placeChosen()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { placeChosen() }

    private func placeChosen() {
        let top = contentOffset.y + adjustedContentInset.top
        guard !isAtEnd, let first = text.closestPosition(to: CGPoint(x: 0, y: max(top, 0)))
        else {
            place = nil
            return
        }
        place = (
            text.offset(from: text.beginningOfDocument, to: first),
            top - text.caretRect(for: first).minY
        )
    }

    private func scrollToEnd(of size: CGSize) {
        let bottom = size.height - bounds.height + adjustedContentInset.bottom
        setContentOffset(
            CGPoint(x: -adjustedContentInset.left, y: max(-adjustedContentInset.top, bottom)),
            animated: false)
    }
}

extension ScreenScrollView: @preconcurrency NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        if let paragraph = (textElement as? NSTextParagraph)?.attributedString,
            paragraph.length > 0,
            let fill = paragraph.attribute(.screenFill, at: 0, effectiveRange: nil) as? ScreenFill
        {
            return FilledFragment(textElement, fill: fill, in: traitCollection)
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }

    /// An option of a command stays whole: `--dark` is not `--` and `dark`.
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        shouldBreakLineBefore location: any NSTextLocation,
        hyphenating: Bool
    ) -> Bool {
        let at = textLayoutManager.offset(
            from: textLayoutManager.documentRange.location, to: location)
        let all = text.textStorage.mutableString
        guard at >= 2, at < all.length, all.character(at: at - 1) == 0x2D else { return true }
        return ![0x2D, 0x20, 0x0A].contains(all.character(at: at - 2))
    }
}

/// The last lines of a screen that hold any words, for reading aloud: no
/// blank lines, and none that only draw a box or a rule.
func spokenLines(_ screen: String, last count: Int = .max) -> String {
    let lines = screen.split(whereSeparator: \.isNewline).filter { line in
        line.contains { $0.isLetter || $0.isNumber }
    }
    return lines.suffix(count).map { $0.trimmingCharacters(in: .whitespaces) }
        .joined(separator: "\n")
}

/// Have VoiceOver say something that happened, once it has finished what it
/// is saying.
@MainActor
func say(_ words: String) {
    var words = AttributedString(words)
    words.accessibilitySpeechAnnouncementPriority = .default
    AccessibilityNotification.Announcement(words).post()
}
