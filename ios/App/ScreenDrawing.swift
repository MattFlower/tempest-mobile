import TempestKit
import UIKit

/// How an agent's screen looks: the pieces `ScreenReader` finds, laid out
/// by the app. Their colours, and what is bold or dim, are the agent's own
/// when the Mac sent them (`ScreenLooks`), and the app's when it did not.
///
/// All of it is in the letters of the terminal it comes from. Words are
/// folded at the width of the phone; commands, output, code and tables are
/// a size smaller, and stay where they are. Unwrapped, everything is, in its
/// columns.
@MainActor
struct ScreenDrawing {
    var wraps: Bool
    /// How much the agent's colours have to stand out from what is behind
    /// them: WCAG's ratio for text, or for those who ask for more.
    private let contrast: Double
    /// What the agent's plain text is written in. White for those who ask
    /// for more contrast: grey is lighter for them, and has to stay grey.
    private let plainInk: UInt32

    private let words: Letters
    private let small: Letters
    private let code: Letters
    /// For what the app says itself.
    private let own: UIFont
    /// The width of a column.
    private let column: CGFloat
    /// Where words begin, to the right of the dot before them.
    private let gutter: CGFloat

    /// Menlo at one size.
    private struct Letters {
        let plain, bold, italic, boldItalic: UIFont

        init(_ size: CGFloat, _ style: UIFont.TextStyle) {
            // Tempest's terminals on the Mac use Meslo, which is Menlo but
            // for the space between lines. The lines of a table meet in it.
            func menlo(_ face: String, _ weight: UIFont.Weight = .regular) -> UIFont {
                let font = UIFont(name: "Menlo-" + face, size: size)
                return UIFontMetrics(forTextStyle: style).scaledFont(
                    for: font ?? .monospacedSystemFont(ofSize: size, weight: weight),
                    maximumPointSize: size * 2.6)
            }
            plain = menlo("Regular")
            bold = menlo("Bold", .bold)
            italic = menlo("Italic")
            boldItalic = menlo("BoldItalic", .bold)
        }

        func face(for style: TextStyle) -> UIFont {
            switch (style.bold, style.italic) {
            case (false, false): plain
            case (true, false): bold
            case (false, true): italic
            case (true, true): boldItalic
            }
        }
    }

    init(wraps: Bool, moreContrast: Bool) {
        self.wraps = wraps
        contrast = moreContrast ? 7 : 4.5
        plainInk = moreContrast ? 0xffffff : TempestPalette.text.dark
        words = Letters(12.5, .subheadline)
        small = Letters(11, .footnote)
        code = Letters(11.5, .footnote)
        own = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13), maximumPointSize: 32)
        column = "0".size(in: code.plain).width
        gutter = (words.plain.pointSize * 1.2).rounded()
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
        paragraph.paragraphSpacing = code.plain.lineHeight / 2
        return NSAttributedString(
            string: note + "\n",
            attributes: [.font: own, .foregroundColor: Self.quiet, .paragraphStyle: paragraph])
    }

    /// `colors` are those of the text that `pieces` were read from.
    func text(_ pieces: [ScreenPiece], colors: TextColors?) -> NSAttributedString {
        let whole = NSMutableAttributedString()
        let looks = colors.map(ScreenLooks.init)
        for piece in pieces {
            let looks = looks?.know(piece) == true ? looks : nil
            whole.append(wraps ? folded(piece, looks) : inColumns(piece, looks))
            whole.append(
                NSAttributedString(
                    string: "\n",
                    attributes: whole.length > 0
                        ? whole.attributes(at: whole.length - 1, effectiveRange: nil)
                        : [.font: code.plain]))
        }
        return whole
    }

    // MARK: The agent's own colours

    /// How `style` looks on `ground`, over what plain text has there.
    /// `absorbed` is a background that `ground` stands for.
    private func attributes(
        _ style: TextStyle, in letters: Letters, on ground: UInt32, absorbing absorbed: UInt32?
    ) -> [NSAttributedString.Key: Any] {
        let ink = style.ink(
            on: ground, plain: plainInk, contrast: contrast, absorbing: absorbed)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: letters.face(for: style),
            .foregroundColor: UIColor(rgb: ink.foreground),
        ]
        if let behind = ink.background {
            attributes[.backgroundColor] = UIColor(rgb: behind)
        }
        if style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attributes
    }

    /// Whether the phone has a glyph for `scalar`, in Menlo or in a font it
    /// falls back on. Fonts do not come and go while the app runs.
    private static func draws(_ scalar: Unicode.Scalar) -> Bool {
        if let known = drawn[scalar] { return known }
        let text = String(scalar) as CFString
        let font = CTFontCreateForString(
            CTFontCreateWithName("Menlo-Regular" as CFString, 12, nil), text,
            CFRange(location: 0, length: CFStringGetLength(text)))
        let draws = !(CTFontCopyPostScriptName(font) as String).contains("LastResort")
        drawn[scalar] = draws
        return draws
    }
    private static var drawn: [Unicode.Scalar: Bool] = [:]

    /// Changes in `text` what a text view would not show as a terminal
    /// does. Last of all: places in it move.
    private func settle(_ text: NSMutableAttributedString) {
        let edits = ScreenGlyphs.edits(of: text.string, inColumns: !wraps, draws: Self.draws)
        for edit in edits.reversed() {
            text.replaceCharacters(
                in: NSRange(location: edit.start, length: edit.length), with: edit.text)
        }
    }

    // MARK: Folded at the width of the phone

    private func folded(_ piece: ScreenPiece, _ looks: ScreenLooks?) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        var fill: (color: PaletteColor, shape: ScreenFill.Shape)?
        var letters = words
        var ink = Self.ink
        var signInk = Self.quiet
        let text = piece.text
        /// Where the marker is, and how far to its right the text begins.
        var start: CGFloat = 0
        var hang = gutter

        switch piece.kind {
        case .blank:
            // Half a line: enough to part two paragraphs.
            return NSAttributedString(
                string: " ",
                attributes: [.font: UIFont.systemFont(ofSize: words.plain.pointSize * 0.45)])
        case .rule:
            return NSAttributedString(
                string: " ",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 8),
                    .screenFill: ScreenFill(color: UIColor(Palette.line), shape: .line),
                ])
        case .asked:
            fill = (TempestPalette.surface0, .card)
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
                    : max(
                        gutter,
                        piece.marker.size(in: words.plain).width
                            + words.plain.pointSize * 0.45)
            }
        case .tool:
            letters = code
            ink = Self.quiet
        case .result:
            letters = code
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
            letters = code
            fill = (added ? TempestPalette.addedFill : TempestPalette.removedFill, .band)
            // The agent's own, and to the edge, as the Mac has it.
            if let own = looks?.ground(of: piece, plain: plainInk) {
                fill?.color = PaletteColor(own, own)
            }
            start = gutter
            hang = 0
        case .unchanged:
            letters = code
            ink = Self.quiet
            start = gutter
            hang = 0
        case .choice(let marked):
            if marked { fill = (TempestPalette.markedFill, .card) }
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
            letters = small
            ink = Self.quiet
            signInk = Self.green
        case .input:
            letters = words
            signInk = Self.quiet
        case .quiet:
            letters = small
            ink = Self.quiet
            if piece.marker.isEmpty {
                start = piece.indent == 0 ? 0 : gutter
                hang = 0
            }
        case .plain:
            letters = code
            start =
                piece.indent < 2
                ? CGFloat(piece.indent) * column : gutter + CGFloat(piece.indent - 2) * column
            hang = 0
        }

        paragraph.firstLineHeadIndent = start
        paragraph.headIndent = start + hang
        var plain: [NSAttributedString.Key: Any] = [
            .font: letters.plain, .foregroundColor: looks == nil ? ink : UIColor(rgb: plainInk),
            .paragraphStyle: paragraph,
        ]
        if let fill {
            plain[.screenFill] = ScreenFill(color: UIColor(fill.color), shape: fill.shape)
        }
        let drawn = NSMutableAttributedString()
        let ground = fill?.color.dark ?? TempestPalette.base.dark
        let absorbed =
            fill == nil ? nil : looks?.ground(of: piece, plain: plainInk)
        if !piece.marker.isEmpty {
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + hang)]
            var sign = plain
            sign[.foregroundColor] = signInk
            var signLetters = letters
            if piece.marker.first?.isNumber == true { signLetters = words }
            if piece.marker == "⎿" || piece.marker == "└" { signLetters = code }
            sign[.font] =
                piece.kind == .choice(marked: true) ? signLetters.bold : signLetters.plain
            if let style = looks?.marker(of: piece) {
                sign.merge(
                    attributes(style, in: signLetters, on: ground, absorbing: absorbed)
                ) { $1 }
            }
            drawn.append(NSAttributedString(string: piece.marker, attributes: sign))
            // Not a mark behind the space up to the text.
            sign[.backgroundColor] = nil
            sign[.underlineStyle] = nil
            sign[.strikethroughStyle] = nil
            drawn.append(NSAttributedString(string: "\t", attributes: sign))
        }
        let from = drawn.length
        drawn.append(NSAttributedString(string: text, attributes: plain))
        if let looks {
            // What a tool is called is as large as words are.
            var called = 0
            if case .tool(let name) = piece.kind { called = text.prefix(name).utf16.count }
            for run in looks.text(of: piece) {
                drawn.addAttributes(
                    attributes(
                        run.style, in: run.start < called ? words : letters, on: ground,
                        absorbing: absorbed),
                    range: NSRange(location: from + run.start, length: run.length))
            }
        } else {
            addOwnColors(to: drawn, from: from, of: piece)
        }
        settle(drawn)
        return drawn
    }

    /// What stands out in `piece`, whose text begins at `from`, when the
    /// Mac did not say.
    private func addOwnColors(
        to drawn: NSMutableAttributedString, from: Int, of piece: ScreenPiece
    ) {
        let text = piece.text
        switch piece.kind {
        case .choice(marked: true):
            drawn.addAttribute(
                .font, value: words.bold, range: NSRange(location: from, length: text.utf16.count))
        case .tool(let name):
            let named = (text.prefix(name) as Substring).utf16.count
            drawn.addAttributes(
                [.font: words.bold, .foregroundColor: Self.ink],
                range: NSRange(location: from, length: named))
        case .added, .removed:
            // The number and the sign; the code itself in plain ink.
            let ahead = text.prefix { $0.isNumber || $0 == " " }.utf16.count
            drawn.addAttribute(
                .foregroundColor, value: Self.quietOnTint,
                range: NSRange(location: from, length: ahead))
            drawn.addAttributes(
                [
                    .font: code.bold,
                    .foregroundColor: piece.kind == .added ? Self.added : Self.removed,
                ], range: NSRange(location: from + ahead, length: 1))
        case .says, .asked:
            for name in piece.names {
                var range = NSRange(name, in: text)
                range.location += from
                drawn.addAttribute(.foregroundColor, value: Self.link, range: range)
            }
        default: break
        }
    }

    // MARK: In the terminal's columns

    private func inColumns(_ piece: ScreenPiece, _ looks: ScreenLooks?) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        var ink = Self.ink
        var font = code.plain
        switch piece.kind {
        case _ where looks != nil: ink = UIColor(rgb: plainInk)
        case .asked, .choice(marked: true): font = code.bold
        case .result, .unchanged, .quiet, .working: ink = Self.quiet
        case .added: ink = Self.added
        case .removed: ink = Self.removed
        case .rule: ink = UIColor(Palette.line)
        default: break
        }
        // Each of the terminal's lines is a line here.
        let text = piece.raw
        let drawn = NSMutableAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
        if let looks {
            for run in looks.raw(of: piece) {
                drawn.addAttributes(
                    attributes(
                        run.style, in: code, on: TempestPalette.base.dark, absorbing: nil),
                    range: NSRange(location: run.start, length: run.length))
            }
        } else if case .tool(let name) = piece.kind, let from = text.firstIndex(of: " ") {
            let called = text[text.index(after: from)...].prefix(name)
            drawn.addAttribute(
                .font, value: code.bold,
                range: NSRange(called.startIndex..<called.endIndex, in: text))
        }
        settle(drawn)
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
