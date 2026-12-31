// How an agent's text is drawn on the Mac (Tempest 0.63;
// docs/companion-api.md in tempest3, "Colours").

/// The colours beside the `text` of an `AgentScreen` or `AgentHistory`,
/// and what in it is bold, dim and the like. What no run covers is plain.
///
/// Decoding never fails: text without its colours is worth more than none.
/// Colours that make no sense are none at all, with no `lines`.
public struct TextColors: Codable, Sendable, Equatable {
    /// The styles the runs name, by their place here.
    public var styles: [TextStyle]
    /// The runs of each line of `text`, which is parted at each `\n`.
    public var lines: [[StyleRun]]
    /// Whether the top lines have no runs only because theirs were left
    /// out, or are not known.
    public var truncated: Bool

    public init(styles: [TextStyle], lines: [[StyleRun]], truncated: Bool = false) {
        self.styles = styles
        self.lines = lines
        self.truncated = truncated
    }

    private enum Key: String, CodingKey { case styles, lines, truncated }

    public init(from decoder: any Decoder) throws {
        self = (try? Self(strictly: decoder)) ?? Self(styles: [], lines: [])
    }

    private init(strictly decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        styles = try c.decode([TextStyle].self, forKey: .styles)
        lines = try c.decode([[StyleRun]].self, forKey: .lines)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

/// A stretch of one line that has one style, sent as
/// `[start, length, style]`. The first two count UTF-16 units of that line.
public struct StyleRun: Codable, Sendable, Equatable {
    public var start: Int
    public var length: Int
    /// A place in `styles`.
    public var style: Int

    public init(start: Int, length: Int, style: Int) {
        self.start = start
        self.length = length
        self.style = style
    }

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        start = Int(try c.decode(UInt32.self))
        length = Int(try c.decode(UInt32.self))
        style = Int(try c.decode(UInt32.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(start)
        try c.encode(length)
        try c.encode(style)
    }
}

/// One way text is drawn. What is absent is the terminal's own colour, or
/// false.
public struct TextStyle: Codable, Sendable, Hashable {
    public var foreground: TextColor?
    public var background: TextColor?
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var strikethrough = false
    /// The two colours change places, the terminal's own included.
    public var inverse = false

    public init(
        foreground: TextColor? = nil, background: TextColor? = nil, bold: Bool = false,
        dim: Bool = false, italic: Bool = false, underline: Bool = false,
        strikethrough: Bool = false, inverse: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.inverse = inverse
    }

    private enum Key: String, CodingKey {
        case foreground, background, bold, dim, italic, underline, strikethrough, inverse
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func on(_ key: Key) throws -> Bool {
            try c.decodeIfPresent(Bool.self, forKey: key) ?? false
        }
        foreground = try c.decodeIfPresent(TextColor.self, forKey: .foreground)
        background = try c.decodeIfPresent(TextColor.self, forKey: .background)
        bold = try on(.bold)
        dim = try on(.dim)
        italic = try on(.italic)
        underline = try on(.underline)
        strikethrough = try on(.strikethrough)
        inverse = try on(.inverse)
    }
}

/// A colour as the program chose it: `{"palette": 2}` or
/// `{"rgb": "#d77757"}`. One that is neither is taken for the terminal's own.
public enum TextColor: Codable, Sendable, Hashable {
    /// One of the terminal's 256. 0 to 15 are for the app's own palette.
    case palette(UInt8)
    /// `0xrrggbb`.
    case rgb(UInt32)
    case unknown

    private enum Key: String, CodingKey { case palette, rgb }

    public init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: Key.self)
        if let index = try? c?.decode(UInt8.self, forKey: .palette) {
            self = .palette(index)
        } else if let text = try? c?.decode(String.self, forKey: .rgb), text.utf8.count == 7,
            text.first == "#", !text.dropFirst().contains("+"),
            let value = UInt32(text.dropFirst(), radix: 16)
        {
            self = .rgb(value)
        } else {
            self = .unknown
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .palette(let index): try c.encode(index, forKey: .palette)
        case .rgb(let value):
            let digits = String(value & 0xffffff, radix: 16)
            try c.encode(
                "#" + String(repeating: "0", count: 6 - digits.count) + digits, forKey: .rgb)
        case .unknown: break
        }
    }
}
