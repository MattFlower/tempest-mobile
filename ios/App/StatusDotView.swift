import SwiftUI
import TempestKit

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
