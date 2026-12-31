/// What has to change in a terminal's text for a text view to show it as
/// the terminal does. Only for drawing: copied text is as it was.
public enum ScreenGlyphs {
    /// Something to put in the place of `start..<start + length`, in
    /// UTF-16 units.
    public struct Edit: Equatable, Sendable {
        public var start: Int
        public var length: Int
        public var text: String
    }

    /// The changes to `text`, from its start to its end.
    ///
    /// - Symbols a terminal draws as plain glyphs (⏺, ✔, ▶) would come out
    ///   as colour emoji. The text variation selector after each asks for
    ///   the glyph.
    /// - Icons of the user's own font for terminals (a Nerd Font) stand in
    ///   Unicode's private use areas, and would be a boxed question mark.
    ///   Those that `draws` says the phone cannot draw are left out, with
    ///   the space after them, or in columns are a space.
    public static func edits(
        of text: String, inColumns: Bool, draws: (Unicode.Scalar) -> Bool
    ) -> [Edit] {
        var edits: [Edit] = []
        let scalars = text.unicodeScalars
        var at = 0
        var previous: Unicode.Scalar?
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            index = scalars.index(after: index)
            let next = index < scalars.endIndex ? scalars[index] : nil
            var width = UTF16.width(scalar)
            if isPrivate(scalar), !draws(scalar) {
                if inColumns {
                    edits.append(Edit(start: at, length: width, text: " "))
                } else {
                    let parted = previous.map { $0 == " " || $0 == "\u{2028}" } ?? true
                    if parted, next == " " {
                        width += 1
                        index = scalars.index(after: index)
                    }
                    edits.append(Edit(start: at, length: width, text: ""))
                    at += width
                    // What went before is still what goes before.
                    continue
                }
            } else if wantsGlyph(scalar), next.map({ !joins($0) }) ?? true {
                edits.append(Edit(start: at + width, length: 0, text: "\u{FE0E}"))
            }
            at += width
            previous = scalar
        }
        return edits
    }

    private static func isPrivate(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .privateUse
    }

    private static func wantsGlyph(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0xFF && scalar.properties.isEmoji && !scalar.properties.isEmojiPresentation
    }

    /// A variation selector, or what joins two emoji into one.
    private static func joins(_ scalar: Unicode.Scalar) -> Bool {
        [0xFE0F, 0xFE0E, 0x200D].contains(scalar.value)
    }
}
