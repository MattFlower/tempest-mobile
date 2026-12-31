import TempestKit
import UIKit

/// How an agent's screen looks: the pieces `ScreenReader` finds, in the
/// app's letters and colours.
///
/// Words are in the system's font and folded at the width of the phone.
/// Commands, output, code and tables are in a terminal's, a size smaller,
/// and stay where they are. Unwrapped, everything is, in its columns.
@MainActor
struct ScreenDrawing {
    var wraps: Bool

    private let words: UIFont
    private let strong: UIFont
    private let small: UIFont
    private let code: UIFont
    private let codeStrong: UIFont
    /// The width of a column.
    private let column: CGFloat
    /// Where words begin, to the right of the dot before them.
    private let gutter: CGFloat

    init(wraps: Bool) {
        self.wraps = wraps
        func scaled(_ font: UIFont, _ style: UIFont.TextStyle, upTo most: CGFloat) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: most)
        }
        // Tempest's terminals on the Mac use Meslo, which is Menlo but for
        // the space between lines, and its lines of a table meet.
        func menlo(_ name: String, _ weight: UIFont.Weight) -> UIFont {
            let font = UIFont(name: name, size: 11.5)
            return scaled(
                font ?? .monospacedSystemFont(ofSize: 11.5, weight: weight), .footnote, upTo: 30)
        }
        // Digits of one width, so that the items of a list line up.
        words = scaled(
            .monospacedDigitSystemFont(ofSize: 15, weight: .regular), .subheadline, upTo: 40)
        strong = scaled(
            .monospacedDigitSystemFont(ofSize: 15, weight: .semibold), .subheadline, upTo: 40)
        small = scaled(.systemFont(ofSize: 13), .footnote, upTo: 32)
        code = menlo("Menlo-Regular", .regular)
        codeStrong = menlo("Menlo-Bold", .semibold)
        column = "0".size(in: code).width
        gutter = (words.pointSize * 1.2).rounded()
    }

    private static let ink = UIColor(TempestPalette.text)
    private static let quiet = UIColor(
        TempestPalette.subtext, contrasting: TempestPalette.subtext1)
    private static let quietOnTint = UIColor(TempestPalette.subtext1)
    private static let link = UIColor(TempestPalette.link)
    private static let green = UIColor(TempestPalette.green)
    private static let added = UIColor(TempestPalette.added)
    private static let removed = UIColor(TempestPalette.removed)

    /// `note` is the app's own, above the text.
    func note(_ note: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = code.lineHeight / 2
        return NSAttributedString(
            string: note + "\n",
            attributes: [.font: small, .foregroundColor: Self.quiet, .paragraphStyle: paragraph])
    }

    func text(_ pieces: [ScreenPiece]) -> NSAttributedString {
        let whole = NSMutableAttributedString()
        for piece in pieces {
            whole.append(wraps ? folded(piece) : inColumns(piece))
            whole.append(
                NSAttributedString(
                    string: "\n",
                    attributes: whole.length > 0
                        ? whole.attributes(at: whole.length - 1, effectiveRange: nil)
                        : [.font: code]))
        }
        return whole
    }

    // MARK: Folded at the width of the phone

    private func folded(_ piece: ScreenPiece) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        var fill: ScreenFill?
        var font = words
        var ink = Self.ink
        var signInk = Self.quiet
        var text = piece.text
        /// Where the marker is, and how far to its right the text begins.
        var start: CGFloat = 0
        var hang = gutter

        switch piece.kind {
        case .blank:
            // Half a line: enough to part two paragraphs.
            return NSAttributedString(
                string: " ", attributes: [.font: UIFont.systemFont(ofSize: words.pointSize * 0.45)])
        case .rule:
            return NSAttributedString(
                string: " ",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 8),
                    .screenFill: ScreenFill(color: UIColor(Palette.line), shape: .line),
                ])
        case .asked:
            fill = ScreenFill(color: UIColor(TempestPalette.surface0), shape: .card)
            start = 10
            hang = gutter * 0.95
            paragraph.tailIndent = -10
            paragraph.paragraphSpacingBefore = 9
            paragraph.paragraphSpacing = 9
            paragraph.lineSpacing = 2
            signInk = Self.link
        case .says:
            paragraph.lineSpacing = 2
            if piece.marker.isEmpty || piece.indent > 0 {
                // What stands at the words' own column there does here.
                let deeper = CGFloat(max(0, piece.indent - 2)) * column * 0.8
                start = (piece.indent == 0 ? 0 : gutter) + deeper
                hang =
                    piece.marker.isEmpty
                    ? 0
                    : max(gutter, piece.marker.size(in: words).width + words.pointSize * 0.45)
            }
        case .tool:
            font = code
            ink = Self.quiet
        case .result:
            font = code
            ink = Self.quiet
            start = gutter
            hang = column * 2.5
            if piece.marker.isEmpty {
                start += hang + CGFloat(max(0, piece.indent - 5)) * column
                hang = 0
            }
            paragraph.lineSpacing = 1
        case .added, .removed:
            let added = piece.kind == .added
            font = code
            fill = ScreenFill(
                color: UIColor(added ? TempestPalette.addedFill : TempestPalette.removedFill),
                shape: .band)
            start = gutter
            hang = 0
        case .unchanged:
            font = code
            ink = Self.quiet
            start = gutter
            hang = 0
        case .choice(let marked):
            if marked {
                font = strong
                fill = ScreenFill(
                    color: UIColor(TempestPalette.markedFill), shape: .card)
            }
            signInk = Self.link
            start = 10
            if piece.marker.isEmpty {
                start += gutter + CGFloat(max(0, piece.indent - 3)) * column * 0.8
                hang = 0
            }
            paragraph.tailIndent = -10
            paragraph.paragraphSpacingBefore = marked ? 10 : 4
            paragraph.paragraphSpacing = marked ? 10 : 4
        case .working:
            font = small
            ink = Self.quiet
            signInk = Self.green
        case .input:
            font = words
            signInk = Self.quiet
        case .quiet:
            font = small
            ink = Self.quiet
            if piece.marker.isEmpty {
                start = piece.indent == 0 ? 0 : gutter
                hang = 0
            }
        case .plain:
            font = code
            start =
                piece.indent < 2
                ? CGFloat(piece.indent) * column : gutter + CGFloat(piece.indent - 2) * column
            hang = 0
        }

        text = ScreenScrollView.asText(text)
        paragraph.firstLineHeadIndent = start
        paragraph.headIndent = start + hang
        var plain: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: ink, .paragraphStyle: paragraph,
        ]
        if let fill { plain[.screenFill] = fill }
        let drawn = NSMutableAttributedString()
        if !piece.marker.isEmpty {
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + hang)]
            var sign = plain
            sign[.foregroundColor] = signInk
            if piece.marker.first?.isNumber == true { sign[.font] = words }
            if piece.marker == "⎿" || piece.marker == "└" { sign[.font] = code }
            drawn.append(
                NSAttributedString(
                    string: ScreenScrollView.asText(piece.marker) + "\t", attributes: sign))
        }
        let from = drawn.length
        drawn.append(NSAttributedString(string: text, attributes: plain))

        switch piece.kind {
        case .tool(let name):
            let named = (text.prefix(name) as Substring).utf16.count
            drawn.addAttributes(
                [.font: strong, .foregroundColor: Self.ink],
                range: NSRange(location: from, length: named))
        case .added, .removed:
            // The number and the sign; the code itself in plain ink.
            let ahead = text.prefix { $0.isNumber || $0 == " " }.utf16.count
            drawn.addAttribute(
                .foregroundColor, value: Self.quietOnTint,
                range: NSRange(location: from, length: ahead))
            drawn.addAttributes(
                [
                    .font: codeStrong,
                    .foregroundColor: piece.kind == .added ? Self.added : Self.removed,
                ], range: NSRange(location: from + ahead, length: 1))
        case .says, .asked:
            var shown = piece
            shown.text = text
            for name in shown.names {
                var range = NSRange(name, in: text)
                range.location += from
                drawn.addAttributes(
                    [.font: code.withSize(words.pointSize * 0.86), .foregroundColor: Self.link],
                    range: range)
            }
        default: break
        }
        return drawn
    }

    // MARK: In the terminal's columns

    private func inColumns(_ piece: ScreenPiece) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        var ink = Self.ink
        var font = code
        switch piece.kind {
        case .asked, .choice(marked: true): font = codeStrong
        case .result, .unchanged, .quiet, .working: ink = Self.quiet
        case .added: ink = Self.added
        case .removed: ink = Self.removed
        case .rule: ink = UIColor(Palette.line)
        default: break
        }
        // Each of the terminal's lines is a line here.
        let text = ScreenScrollView.asText(piece.raw)
        let drawn = NSMutableAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
        if case .tool(let name) = piece.kind, let from = text.firstIndex(of: " ") {
            let called = text[text.index(after: from)...].prefix(name)
            drawn.addAttribute(
                .font, value: codeStrong,
                range: NSRange(called.startIndex..<called.endIndex, in: text))
        }
        return drawn
    }
}

extension String {
    fileprivate func size(in font: UIFont) -> CGSize {
        (self as NSString).size(withAttributes: [.font: font])
    }
}

/// What is drawn behind a paragraph.
final class ScreenFill: NSObject {
    enum Shape { case card, band, line }
    let color: UIColor
    let shape: Shape

    init(color: UIColor, shape: Shape) {
        self.color = color
        self.shape = shape
    }
}

extension NSAttributedString.Key {
    static let screenFill = NSAttributedString.Key("net.gotempest.screenFill")
}

/// A paragraph with its `ScreenFill` behind it, from edge to edge.
final class FilledFragment: NSTextLayoutFragment {
    private let fill: ScreenFill
    private let color: CGColor

    init(_ element: NSTextElement, fill: ScreenFill, in traits: UITraitCollection) {
        self.fill = fill
        color = fill.color.resolvedColor(with: traits).cgColor
        super.init(textElement: element, range: element.elementRange)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private var area: CGRect {
        let lines = textLineFragments.reduce(CGRect.null) { $0.union($1.typographicBounds) }
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        guard !lines.isNull else { return .zero }
        let whole = CGRect(
            x: -layoutFragmentFrame.minX, y: lines.minY, width: width, height: lines.height)
        return switch fill.shape {
        case .card: whole.insetBy(dx: 0, dy: -7)
        case .band: whole
        case .line: CGRect(x: whole.minX, y: whole.midY, width: whole.width, height: 1)
        }
    }

    override var renderingSurfaceBounds: CGRect { super.renderingSurfaceBounds.union(area) }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setFillColor(color)
        let box = area.offsetBy(dx: point.x, dy: point.y)
        let corner: CGFloat = fill.shape == .card ? min(12, box.height / 2) : 0
        context.addPath(
            CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
        context.restoreGState()
        super.draw(at: point, in: context)
    }
}
