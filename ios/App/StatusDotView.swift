import SwiftUI
import TempestKit
import UIKit

/// The desktop's colours for status dots, dark and light
/// (tempest3 `crates/tempest-app/src/theme.rs`).
enum Palette {
    static let red = Color(dark: 0xeb6f92, light: 0xd20f39)
    static let green = Color(dark: 0x5ec85e, light: 0x2c9e2c)
    static let blue = Color(dark: 0x4a9eff, light: 0x1a6fdb)
    /// `overlay`: idle, and anything this build does not know.
    static let grey = Color(dark: 0x6e6e6e, light: 0x8c8c8c)
    /// `surface1`: the empty ring of a worktree with nothing going on.
    static let ring = Color(dark: 0x484848, light: 0xcccccc)

    static func color(_ dot: StatusDot) -> Color {
        switch dot {
        case .needsInput: red
        case .working: green
        case .finishedUnseen: blue
        case .idle, .unknown: grey
        case .empty: ring
        }
    }
}

extension Color {
    init(dark: UInt32, light: UInt32) {
        self.init(
            uiColor: UIColor { traits in
                let rgb = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((rgb >> 16) & 0xff) / 255,
                    green: CGFloat((rgb >> 8) & 0xff) / 255,
                    blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
            })
    }
}

/// A status dot as the sidebar draws it: filled for a status, an empty
/// ring for a worktree with nothing going on, and nothing at all (but the
/// same space) where the sidebar draws none.
struct StatusDotView: View {
    let dot: StatusDot?
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 10

    var body: some View {
        Group {
            switch dot {
            case nil:
                Color.clear
            case .empty:
                Circle().strokeBorder(Palette.ring, lineWidth: max(1, size / 7))
            case let dot?:
                Circle().fill(Palette.color(dot))
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(dot?.accessibilityLabel ?? "")
        .accessibilityHidden(dot == nil)
    }
}
