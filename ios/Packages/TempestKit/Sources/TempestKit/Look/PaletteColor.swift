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
}
