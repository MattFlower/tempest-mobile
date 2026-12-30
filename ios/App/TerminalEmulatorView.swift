import SwiftTerm
import SwiftUI
import TempestKit
import UIKit

/// What the screen around the terminal asks of it: the keyboard, the
/// clipboard, the fit.
@MainActor
final class TerminalController {
    fileprivate weak var host: TerminalHostView?

    /// Bring the keyboard up, where typing is offered.
    func showKeyboard() { host?.showKeyboard() }
    func hideKeyboard() { host?.hideKeyboard() }
    /// The terminal's screen as text, without the history above it.
    func screenText() -> String { host?.screenText() ?? "" }
    func selectAll() { host?.selectAll() }
    /// Paste from the clipboard, as the bar's key does.
    func paste() { host?.pasteFromClipboard() }
}

/// A live terminal: SwiftTerm's view at the Mac terminal's own size, inside
/// a scroll view that fits it to the phone's width or lets the user zoom
/// and pan.
///
/// The model tells it what to draw. Bytes go straight to SwiftTerm and
/// nowhere else: nothing here keeps or logs them.
struct TerminalEmulatorView: UIViewRepresentable {
    let model: TerminalStreamModel
    let controller: TerminalController
    /// Fit the terminal's width to the phone's, or show it at a size that
    /// reads and pan.
    var fitsWidth: Bool

    func makeUIView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(model: model)
        controller.host = host
        return host
    }

    func updateUIView(_ host: TerminalHostView, context: Context) {
        controller.host = host
        host.fitsWidth = fitsWidth
        // Read here so that a change draws again: who may type, and Ctrl.
        host.typingChanged(model.typing, ctrl: model.ctrl)
    }

    static func dismantleUIView(_ host: TerminalHostView, coordinator: ()) {
        host.model.onDraw = nil
    }
}

/// SwiftTerm's view as a mirror of a terminal that lives on the Mac.
final class MirrorTerminalView: SwiftTerm.TerminalView {
    var onPaste: (() -> Void)?

    /// What the emulator itself would answer the program (its size, its
    /// colours, where the cursor is, that it has focus) is never sent: the
    /// terminal on the Mac answers, and a second answer would be typed
    /// into the program as if by the user. What the user types does not
    /// come this way (it goes to the view's delegate).
    nonisolated override func send(source: SwiftTerm.Terminal, data: ArraySlice<UInt8>) {}

    /// Paste from the edit menu goes where the bar's paste goes, so that
    /// several lines are asked about.
    override func paste(_ sender: Any?) { onPaste?() }
}

final class TerminalHostView: UIView, UIScrollViewDelegate, TerminalViewDelegate {
    let model: TerminalStreamModel
    private let scroll = UIScrollView()
    private let canvas = UIView()
    private let terminal: MirrorTerminalView
    private let bar: TerminalKeyBar
    private let noKeyboard = UIView(frame: .zero)
    /// Rests on the keyboard's top edge, or on the bottom of this view.
    private let keyboardEdge = UIView()
    private var size = TerminalSize(columns: 80, rows: 24)
    private var takesKeys = false
    private var laidOutWidth: CGFloat = 0
    /// Whether the view keeps the cursor in sight as output arrives. The
    /// user panning away turns it off; the cursor coming back in sight, or
    /// a key, turns it on.
    private var followsCursor = true
    private var followScheduled = false

    var fitsWidth = true {
        didSet {
            guard fitsWidth != oldValue else { return }
            applyZoom(reset: true)
        }
    }

    /// The size terminals are drawn at before any zoom.
    private static let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// A terminal narrower than the phone is not blown up past this.
    private static let largestFit: CGFloat = 1.5
    private static let largestZoom: CGFloat = 2.5
    /// The smallest scale a fit chooses by itself: 6 pt letters.
    private static let smallestRead: CGFloat = 0.5

    init(model: TerminalStreamModel) {
        self.model = model
        terminal = MirrorTerminalView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
        bar = TerminalKeyBar()
        super.init(frame: .zero)

        // SwiftTerm prints what is typed when its debugging variable is in
        // the environment. Typed bytes are never logged here.
        SwiftTerm.TerminalView.textInputDebugEnabled = false
        terminal.font = Self.font
        terminal.terminalDelegate = self
        // Touches select and scroll here; they are not the Mac's mouse.
        terminal.allowMouseReporting = false
        terminal.bellStyle = .none
        terminal.minimumContrastRatio = 3
        terminal.changeScrollback(2000)
        terminal.onPaste = { [weak self] in self?.pasteFromClipboard() }
        terminal.inputAccessoryView = nil
        terminal.inputView = noKeyboard
        applyColors()

        scroll.delegate = self
        scroll.bouncesZoom = true
        scroll.alwaysBounceVertical = false
        scroll.showsHorizontalScrollIndicator = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .none
        scroll.addSubview(canvas)
        canvas.addSubview(terminal)
        addSubview(scroll)

        keyboardEdge.isHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keyboardEdge)
        keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            keyboardEdge.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 1),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 1),
            keyboardEdge.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
        ])

        bar.onKey = { [weak self] key in self?.pressed(key) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TerminalHostView, _) in
            view.applyColors()
        }
        resize(to: size)
        model.onDraw = { [weak self] draw in self?.draw(draw) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func applyColors() {
        backgroundColor = .systemBackground
        scroll.backgroundColor = .systemBackground
        terminal.nativeBackgroundColor = UIColor.systemBackground.resolvedColor(
            with: traitCollection)
        terminal.nativeForegroundColor = UIColor.label.resolvedColor(with: traitCollection)
    }

    // MARK: Drawing

    private func draw(_ draw: TerminalStreamModel.Draw) {
        switch draw {
        case .screen(let size, let fresh):
            // Out of whatever escape sequence a cut-off piece left open
            // (CAN), so that the repaint is read from its first byte.
            terminal.feed(byteArray: [0x18][...])
            if fresh { terminal.clearScrollback() }
            resize(to: size)
        case .output(let bytes):
            terminal.feed(byteArray: [UInt8](bytes)[...])
            followSoon()
        }
    }

    /// Make the emulator `size`, by giving its view exactly the room that
    /// many cells take: SwiftTerm sizes its terminal from its frame.
    private func resize(to size: TerminalSize) {
        self.size = size
        let now = terminal.terminalDimensions
        let room = terminal.getOptimalFrameSize().size
        guard now.cols > 0, now.rows > 0, room.width > 0, room.height > 0 else { return }
        let cell = CGSize(
            width: room.width / CGFloat(now.cols), height: room.height / CGFloat(now.rows))
        // A hair over, so that dividing back never comes a cell short.
        let wanted = CGSize(
            width: cell.width * CGFloat(size.columns) + 0.25,
            height: cell.height * CGFloat(size.rows) + 0.25)
        // Zoom is a transform on the canvas: set the frame with none.
        let zoom = scroll.zoomScale
        scroll.zoomScale = 1
        canvas.frame = CGRect(origin: .zero, size: wanted)
        terminal.frame = canvas.bounds
        terminal.layoutIfNeeded()
        let after = terminal.terminalDimensions
        if after.cols != size.columns || after.rows != size.rows {
            terminal.resize(cols: size.columns, rows: size.rows)
        }
        scroll.contentSize = wanted
        scroll.zoomScale = zoom
        applyZoom(reset: laidOutWidth == 0 || fitsWidth)
    }

    /// The scale at which the terminal's width is the phone's.
    private var fitScale: CGFloat {
        guard canvas.bounds.width > 0, bounds.width > 0 else { return 1 }
        return min(bounds.width / canvas.bounds.width, Self.largestFit)
    }

    private func applyZoom(reset: Bool) {
        guard bounds.width > 0 else { return }
        let fit = fitScale
        scroll.minimumZoomScale = min(fit, 1)
        scroll.maximumZoomScale = max(Self.largestZoom, fit)
        if reset {
            // Fitted, but never so small that it cannot be read: a very
            // wide terminal starts at the smallest size that reads and
            // pans, and a pinch still brings all of it in.
            scroll.zoomScale = fitsWidth ? max(fit, Self.smallestRead) : 1
        } else {
            scroll.zoomScale = min(
                max(scroll.zoomScale, scroll.minimumZoomScale), scroll.maximumZoomScale)
        }
        followsCursor = true
        followSoon()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // SwiftUI makes room for the keyboard, but can miss it when the
        // phone is folded with the keyboard up. Whatever the keyboard still
        // covers is taken off here, so that the prompt is never behind it.
        var room = bounds
        room.size.height = min(max(keyboardEdge.frame.minY, 0), bounds.height)
        scroll.frame = room
        if bounds.width != laidOutWidth {
            // Turned on its side, or first laid out: fit again.
            let first = laidOutWidth == 0
            laidOutWidth = bounds.width
            applyZoom(reset: first || fitsWidth)
        } else {
            // The keyboard came or went: keep the cursor in sight.
            followSoon()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { followsCursor = cursorInSight }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        followsCursor = cursorInSight
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale: CGFloat) {
        followsCursor = cursorInSight
    }

    /// Where the cursor is, in the scroll view's own coordinates.
    private var cursor: CGRect { scroll.convert(terminal.caretFrame, from: terminal) }

    private var cursorInSight: Bool { scroll.bounds.intersects(cursor) }

    /// After this run of output, bring the cursor's row back in sight, if
    /// the terminal is taller than the room it has.
    private func followSoon() {
        guard followsCursor, !followScheduled else { return }
        followScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.followScheduled = false
            guard self.followsCursor, !self.scroll.isDragging, !self.scroll.isZooming else {
                return
            }
            let extra = self.scroll.contentSize.height - self.scroll.bounds.height
            guard extra > 0 else { return }
            // The row only: following the column would swing a wide
            // terminal from side to side as a line is typed.
            var target = self.cursor.insetBy(dx: 0, dy: -8)
            target.origin.x = self.scroll.contentOffset.x
            target.size.width = 1
            self.scroll.scrollRectToVisible(target, animated: false)
        }
    }

    // MARK: Typing

    func typingChanged(_ typing: TerminalStreamModel.Typing, ctrl: Bool) {
        bar.ctrl = ctrl
        guard typing.takesKeys != takesKeys else { return }
        takesKeys = typing.takesKeys
        // Watch-only still takes focus, for selecting and copying, with
        // no keyboard under it.
        terminal.inputView = takesKeys ? nil : noKeyboard
        terminal.inputAccessoryView = takesKeys ? bar : nil
        if terminal.isFirstResponder { terminal.reloadInputViews() }
    }

    func showKeyboard() {
        guard takesKeys else { return }
        followsCursor = true
        _ = terminal.becomeFirstResponder()
    }

    func hideKeyboard() {
        _ = terminal.resignFirstResponder()
    }

    /// The rows on the terminal's screen, and none of the history above
    /// them: "Copy screen" copies what the name says.
    func screenText() -> String {
        guard
            let screen = terminal.terminalContentSnapshot(
                region: .history(maximumScrollbackRows: -1))
        else { return "" }
        var lines = screen.rows.map { row in
            var text = row.text
            while text.last == " " || text.last == "\0" { text.removeLast() }
            return text
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    func selectAll() {
        _ = terminal.becomeFirstResponder()
        terminal.selectAll()
    }

    func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        model.paste(text, bracketed: terminal.terminalStateSnapshot().bracketedPasteMode)
    }

    private func pressed(_ key: TerminalKeyBar.Key) {
        followsCursor = true
        switch key {
        case .ctrl: model.toggleCtrl()
        case .paste: pasteFromClipboard()
        case .hide: hideKeyboard()
        // The arrows through SwiftTerm, which knows the cursor-key mode
        // the program asked for. They come back through `send` below.
        case .key(.up): terminal.sendKeyUp()
        case .key(.down): terminal.sendKeyDown()
        case .key(.left): terminal.sendKeyLeft()
        case .key(.right): terminal.sendKeyRight()
        case .key(let key): model.press(key)
        }
    }

    // MARK: TerminalViewDelegate

    /// What the user typed, as SwiftTerm made it into bytes.
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        followsCursor = true
        model.type(Data(data))
    }

    // The phone never asks the Mac for a size, a title or a folder, opens
    // no links by itself, and keeps what the program copies off its
    // clipboard.
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {}
    func bell(source: SwiftTerm.TerminalView) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {}
    func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}

/// The bar above the keyboard: the keys a phone's keyboard lacks.
final class TerminalKeyBar: UIInputView {
    enum Key: Hashable {
        case key(TerminalKey)
        case ctrl
        case paste
        case hide
    }

    var onKey: ((Key) -> Void)?
    var ctrl = false {
        didSet {
            guard ctrl != oldValue else { return }
            ctrlButton?.isSelected = ctrl
            ctrlButton?.accessibilityValue = ctrl ? "On for the next key" : "Off"
        }
    }
    private var ctrlButton: UIButton?
    private var keys: [UIButton: Key] = [:]

    init() {
        super.init(
            frame: CGRect(x: 0, y: 0, width: 320, height: 46), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView()
        row.axis = .horizontal
        // Close enough that every key up to del shows on the narrowest
        // screen, the outer one of an iPhone Duo, which has its toolbar down
        // the side.
        row.spacing = 4
        row.alignment = .center
        let keys: [(Key, String, String?, String)] = [
            (.key(.esc), "esc", nil, "Escape"),
            (.ctrl, "ctrl", nil, "Control"),
            (.key(.tab), "tab", nil, "Tab"),
            (.key(.left), "", "arrow.left", "Left"),
            (.key(.down), "", "arrow.down", "Down"),
            (.key(.up), "", "arrow.up", "Up"),
            (.key(.right), "", "arrow.right", "Right"),
            (.key(.delete), "del", nil, "Delete forward"),
            (.paste, "", "doc.on.clipboard", "Paste"),
            (.key(.character("|")), "|", nil, "Pipe"),
            (.key(.character("~")), "~", nil, "Tilde"),
            (.key(.character("/")), "/", nil, "Slash"),
            (.key(.character("-")), "-", nil, "Dash"),
        ]
        for (key, title, symbol, name) in keys {
            let button = makeButton(key, title: title, symbol: symbol, name: name)
            if key == .ctrl { ctrlButton = button }
            row.addArrangedSubview(button)
        }

        let scroller = UIScrollView()
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceHorizontal = true
        scroller.translatesAutoresizingMaskIntoConstraints = false
        row.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(row)
        let hide = makeButton(
            .hide, title: "", symbol: "keyboard.chevron.compact.down", name: "Hide keyboard")
        hide.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroller)
        addSubview(hide)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 46),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroller.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -6),
            hide.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroller.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func makeButton(_ key: Key, title: String, symbol: String?, name: String) -> UIButton {
        var look = UIButton.Configuration.gray()
        look.cornerStyle = .medium
        look.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 6, bottom: 7, trailing: 6)
        look.baseForegroundColor = .label
        if let symbol {
            look.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        } else {
            var text = AttributedString(title)
            text.font = UIFont.monospacedSystemFont(ofSize: 14, weight: .medium)
            look.attributedTitle = text
        }
        let button = UIButton(configuration: look)
        button.accessibilityLabel = name
        // Ctrl stays lit while it is held for the next key.
        button.configurationUpdateHandler = { button in
            var look = button.configuration
            look?.background.backgroundColor =
                button.isSelected ? .systemBlue : .tertiarySystemFill
            look?.baseForegroundColor = button.isSelected ? .white : .label
            if let title = look?.attributedTitle {
                var title = title
                title.foregroundColor = button.isSelected ? .white : .label
                look?.attributedTitle = title
            }
            button.configuration = look
        }
        button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        keys[button] = key
        return button
    }

    @objc private func tapped(_ button: UIButton) {
        guard let key = keys[button] else { return }
        UIDevice.current.playInputClick()
        onKey?(key)
    }
}

extension TerminalKeyBar: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
