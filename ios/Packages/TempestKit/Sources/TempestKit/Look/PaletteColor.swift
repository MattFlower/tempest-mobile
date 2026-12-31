import Foundation

/// A colour in the dark theme and in the light one, as `0xRRGGBB`.
public struct PaletteColor: Sendable, Hashable {
    public var dark: UInt32
    public var light: UInt32

    public init(_ dark: UInt32, _ light: UInt32) {
        self.dark = dark
        self.light = light
    }

    /// This colour as a tint on `ground`, `strength` of it from 0 to 1.
    func tint(on ground: PaletteColor, _ strength: Double) -> PaletteColor {
        func mix(_ a: UInt32, _ b: UInt32) -> UInt32 {
            [16, 8, 0].reduce(UInt32(0)) { whole, shift in
                let part =
                    Double((a >> shift) & 0xff) * strength + Double((b >> shift) & 0xff)
                    * (1 - strength)
                return whole | UInt32(part.rounded()) << shift
            }
        }
        return PaletteColor(mix(dark, ground.dark), mix(light, ground.light))
    }

    /// WCAG's contrast ratio between two colours, from 1 to 21. Text wants
    /// 4.5, and large text or a symbol 3.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (high, low) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (high + 0.05) / (low + 0.05)
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }
}

/// Tempest's own colours, dark and light, by the desktop's names
/// (tempest3 `crates/tempest-ui/src/theme.rs`).
public enum TempestPalette {
    public static let text = PaletteColor(0xe5e5e5, 0x1a1a1a)
    /// Text with more contrast than `subtext`.
    public static let subtext1 = PaletteColor(0xc8c8c8, 0x333333)
    public static let subtext = PaletteColor(0xaaaaaa, 0x555555)
    public static let overlay = PaletteColor(0x6e6e6e, 0x8c8c8c)
    public static let surface1 = PaletteColor(0x484848, 0xcccccc)
    public static let surface0 = PaletteColor(0x3a3a3a, 0xdfdfdf)
    public static let base = PaletteColor(0x2e2e2e, 0xf0f0f0)
    public static let mantle = PaletteColor(0x303030, 0xe5e5e5)
    public static let crust = PaletteColor(0x2a2a2a, 0xdcdcdc)
    public static let blue = PaletteColor(0x4a9eff, 0x1a6fdb)
    /// Blue as text: more contrast than `blue`.
    public static let link = PaletteColor(0x70b8ff, 0x0b53b5)
    public static let green = PaletteColor(0x5ec85e, 0x2c9e2c)
    public static let red = PaletteColor(0xeb6f92, 0xd20f39)
    public static let yellow = PaletteColor(0xf0d399, 0xd4970b)

    // What the app needs besides, made from those: behind a line of a diff
    // and the answer Enter gives, and a diff's signs, which have to be read
    // on that at the size of code.
    public static let addedFill = green.tint(on: base, 0.16)
    public static let removedFill = red.tint(on: base, 0.16)
    public static let markedFill = blue.tint(on: base, 0.2)
    public static let added = PaletteColor(0x5ec85e, 0x1e6e1e)
    public static let removed = PaletteColor(0xf59ab2, 0xb00c30)

    /// What is written on `blue`: dark on it in the dark theme, white on it
    /// in the light, as the desktop's buttons have it.
    public static let onBlue = PaletteColor(0x2a2a2a, 0xffffff)
}

/// The colours a terminal is drawn in (tempest3
/// `crates/tempest-term/src/palette.rs`). Dark in both themes, as it is on
/// the Mac: the programs in it asked the Mac what its background is, and
/// chose their colours for that.
public enum TerminalPalette {
    public static let foreground: UInt32 = 0xffffff
    public static let background: UInt32 = 0x242424
    public static let cursor: UInt32 = 0xffffff
    /// ANSI colours 0 to 15.
    public static let ansi: [UInt32] = [
        0x1d1f21, 0xcc6666, 0xb5bd68, 0xf0c674, 0x81a2be, 0xb294bb, 0x8abeb7, 0xc5c8c6,
        0x666666, 0xd54e53, 0xb9ca4a, 0xe7c547, 0x7aa6da, 0xc397d8, 0x70c0b1, 0xeaeaea,
    ]

    /// Any of the 256: those above, then xterm's cube and its greys.
    public static func color(_ index: UInt8) -> UInt32 {
        func grey(_ level: UInt32) -> UInt32 { level << 16 | level << 8 | level }
        let index = Int(index)
        switch index {
        case 0..<16: return ansi[index]
        case 16..<232:
            func level(_ step: Int) -> UInt32 { step == 0 ? 0 : UInt32(55 + 40 * step) }
            let place = index - 16
            return level(place / 36) << 16 | level(place / 6 % 6) << 8 | level(place % 6)
        default: return grey(UInt32(8 + 10 * (index - 232)))
        }
    }
}

extension TextColor {
    /// Nil for the terminal's own.
    public var rgb: UInt32? {
        switch self {
        case .palette(let index): TerminalPalette.color(index)
        case .rgb(let value): value & 0xffffff
        case .unknown: nil
        }
    }
}

/// What a `TextStyle` comes to on the phone.
public struct TextInk: Equatable, Sendable {
    public var foreground: UInt32
    /// Nil where it is what the text is drawn on anyway.
    public var background: UInt32?
}

extension TextStyle {
    /// The background it asks for, if it asks for one. `ink` is what plain
    /// text is written in.
    public func background(plain ink: UInt32) -> UInt32? {
        inverse ? foreground?.rgb ?? ink : background?.rgb
    }

    /// Its colours on `ground`, where plain text is `ink`.
    ///
    /// As the desktop has them, dim text being two thirds as bright, but
    /// for one thing: the agent chose them for another ground, and maybe for
    /// other eyes. A colour with less than `contrast` is moved towards white
    /// or black until it has that much. On a background of its own, which
    /// marks a word or two, the agent chose both, and two thirds of that
    /// will do. `absorbed` is a background that is not to be drawn, since
    /// `ground` stands for it.
    public func ink(
        on ground: UInt32, plain ink: UInt32, contrast: Double, absorbing absorbed: UInt32? = nil
    ) -> TextInk {
        var behind = background(plain: ink)
        var front = inverse ? background?.rgb ?? ground : foreground?.rgb ?? ink
        if behind == absorbed || behind == ground { behind = nil }
        if dim {
            func dimmed(_ shift: UInt32) -> UInt32 { (((front >> shift) & 0xff) * 2 / 3) << shift }
            front = dimmed(16) | dimmed(8) | dimmed(0)
        }
        return TextInk(
            foreground: PaletteColor.legible(
                front, on: behind ?? ground, contrast: behind == nil ? contrast : contrast * 2 / 3),
            background: behind)
    }
}

extension PaletteColor {
    /// `color`, or the nearest to it on the way to white or to black that
    /// has `contrast` on `ground`; one of those two where nothing has.
    static func legible(_ color: UInt32, on ground: UInt32, contrast least: Double) -> UInt32 {
        guard contrast(color, ground) < least else { return color }
        let found = [0xffffff, 0].compactMap { end in
            (1...20).lazy.map { mix(color, end, Double($0) / 20) }
                .first { contrast($0, ground) >= least }
        }
        func distance(_ other: UInt32) -> Int {
            [16, 8, 0].reduce(0) { sum, shift in
                sum + abs(Int((other >> shift) & 0xff) - Int((color >> shift) & 0xff))
            }
        }
        return found.min { distance($0) < distance($1) }
            ?? (contrast(0xffffff, ground) >= contrast(0, ground) ? 0xffffff : 0)
    }

    private static func mix(_ from: UInt32, _ to: UInt32, _ part: Double) -> UInt32 {
        [16, 8, 0].reduce(UInt32(0)) { whole, shift in
            let (a, b) = (Double((from >> shift) & 0xff), Double((to >> shift) & 0xff))
            return whole | UInt32((a + (b - a) * part).rounded()) << shift
        }
    }
}
