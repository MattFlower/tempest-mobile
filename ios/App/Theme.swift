import SwiftUI
import TempestKit
import UIKit

/// Tempest's palette as SwiftUI draws it: dark or light with the system,
/// and with more contrast when the user has asked for that.
enum Palette {
    // Status dots, as on the desktop's sidebar.
    static let red = Color(TempestPalette.red)
    static let green = Color(TempestPalette.green)
    static let blue = Color(TempestPalette.blue, contrasting: TempestPalette.link)
    /// `overlay`: idle, and anything this build does not know.
    static let grey = Color(TempestPalette.overlay, contrasting: TempestPalette.subtext)
    /// `surface1`: the empty ring of a worktree with nothing going on.
    static let ring = Color(TempestPalette.surface1, contrasting: TempestPalette.overlay)

    static let text = Color(TempestPalette.text)
    static let subtext = Color(TempestPalette.subtext, contrasting: TempestPalette.subtext1)
    static let onBlue = Color(TempestPalette.onBlue)

    /// Behind an agent's text, and behind a screen with nothing in it.
    static let base = Color(TempestPalette.base)
    /// Behind the list: what the desktop's sidebar is drawn on.
    static let ground = Color(TempestPalette.crust)
    /// A row of the list, a shade nearer than the ground.
    static let card = Color(
        PaletteColor(TempestPalette.surface0.dark, TempestPalette.base.light))
    /// The bars above and below an agent or a terminal.
    static let bar = Color(TempestPalette.mantle)
    /// A key or a button on a bar.
    static let key = Color(TempestPalette.surface1)
    static let line = Color(TempestPalette.surface0, contrasting: TempestPalette.overlay)

    /// Behind something the user should notice, with `text` on it.
    static let noticeFill = yellow.opacity(0.2)
    static let noticeLine = yellow.opacity(0.6)
    static let yellow = Color(TempestPalette.yellow)

    static let terminal = Color(
        PaletteColor(TerminalPalette.background, TerminalPalette.background))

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

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    /// The dark or the light one, and `contrasting` in its place when the
    /// user has Increase Contrast on.
    convenience init(_ color: PaletteColor, contrasting: PaletteColor? = nil) {
        self.init { traits in
            let pair = traits.accessibilityContrast == .high ? contrasting ?? color : color
            return UIColor(rgb: traits.userInterfaceStyle == .dark ? pair.dark : pair.light)
        }
    }
}

extension Color {
    init(_ color: PaletteColor, contrasting: PaletteColor? = nil) {
        self.init(uiColor: UIColor(color, contrasting: contrasting))
    }
}

/// The least a finger should have to hit.
let touchTarget: CGFloat = 44

/// A key on a bar, or a small button in a notice: a cap as round as the
/// system's own buttons beside it, and as small as its words allow. The
/// finger's room is around it.
struct KeyButtonStyle: ButtonStyle {
    var color: Color = Palette.text
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(minWidth: 40, minHeight: 32)
            .foregroundStyle(color)
            .background(Palette.key.opacity(configuration.isPressed ? 0.6 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 3)
            .frame(minWidth: touchTarget, minHeight: touchTarget)
            .contentShape(Rectangle())
    }
}

extension View {
    /// For the bars above and below an agent or a terminal: their text grows
    /// with Dynamic Type up to a point, so that something is left of what
    /// they are bars of. Past it, holding a finger on one shows it large, as
    /// on the system's own bars.
    func inBar(upTo size: DynamicTypeSize = .accessibility2) -> some View {
        dynamicTypeSize(...size)
    }

    /// A sheet or a list on Tempest's ground, in place of the system's.
    func onGround() -> some View {
        scrollContentBackground(.hidden).background(Palette.ground.ignoresSafeArea())
    }

    /// A box for something that went wrong, or that should be noticed.
    func noticeBox() -> some View {
        background(Palette.noticeFill, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.noticeLine))
    }
}

/// The bar under the title, or over the keyboard.
struct BarBackground: ViewModifier {
    var edge: VerticalEdge

    func body(content: Content) -> some View {
        content
            .background(Palette.bar)
            .overlay(alignment: edge == .top ? .top : .bottom) {
                Palette.line.frame(height: 1).accessibilityHidden(true)
            }
    }
}

/// Nothing to show, and why: `ContentUnavailableView` in Tempest's colours,
/// which scrolls when the words are larger than the screen.
struct EmptyState<Title: View, Message: View, Actions: View>: View {
    @ViewBuilder var title: Title
    @ViewBuilder var message: Message
    @ViewBuilder var actions: Actions

    var body: some View {
        GeometryReader { room in
            ScrollView {
                ContentUnavailableView {
                    title.foregroundStyle(Palette.text)
                } description: {
                    message.foregroundStyle(Palette.subtext)
                } actions: {
                    actions
                }
                .frame(minHeight: room.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

extension EmptyState where Title == Label<Text, Image>, Message == Text, Actions == EmptyView {
    init(_ title: String, systemImage: String, message: String) {
        self.init {
            Label(title, systemImage: systemImage)
        } message: {
            Text(message)
        } actions: {
            EmptyView()
        }
    }
}

extension EmptyState where Actions == EmptyView {
    init(@ViewBuilder title: () -> Title, @ViewBuilder message: () -> Message) {
        self.init(title: title, message: message, actions: { EmptyView() })
    }
}

extension EnvironmentValues {
    /// Whether what the app shows is really in front of the user: the app
    /// is active, and the lock does not cover it. Only then is an agent
    /// read or a terminal watched, and only then can a turn count as seen.
    @Entry var isInFront = true
}

extension View {
    /// Whether this view is really on screen, said each time that changes.
    ///
    /// In place of `onAppear` and `onDisappear` (and `task`, which goes by
    /// them): in the one column of a narrow split view SwiftUI says that
    /// what is opened has appeared and at once that it has disappeared,
    /// every time but the first, while it is there to be read.
    func onScreen(_ changed: @escaping (Bool) -> Void) -> some View {
        background { WindowWatcher(shown: changed) }
    }
}

/// Says when the view it is behind leaves its window and is back in one.
/// Folding or unfolding the phone does that to a whole column, and SwiftUI
/// tells nobody: the views stay, and only lose the keyboard.
struct WindowWatcher: UIViewRepresentable {
    /// About to leave, for whatever reason.
    var leaving: (() -> Void)?
    /// Back after leaving.
    var returned: (() -> Void)?
    /// In a window or not, once that has settled: a fold, out and in again
    /// at once, says nothing.
    var shown: ((Bool) -> Void)?

    func makeUIView(context: Context) -> Watcher { Watcher() }

    func updateUIView(_ view: Watcher, context: Context) {
        view.leaving = leaving
        view.returned = returned
        view.shown = shown
    }

    final class Watcher: UIView {
        var leaving: (() -> Void)?
        var returned: (() -> Void)?
        var shown: ((Bool) -> Void)?
        private var left = false
        private var wasShown = false

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            guard window == nil, self.window != nil else { return }
            left = true
            leaving?()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Held until then: a view that has left for good says so too.
            DispatchQueue.main.async { self.settled() }
            guard window != nil, left else { return }
            left = false
            // Once everything else is in place too.
            DispatchQueue.main.async { [weak self] in self?.returned?() }
        }

        private func settled() {
            guard wasShown != (window != nil) else { return }
            wasShown.toggle()
            shown?(wasShown)
        }
    }
}
