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
    /// A hardware keyboard is attached: no bar of keys, and the terminal
    /// takes the keyboard's focus by itself.
    var hasKeyboard: Bool
    /// Nothing covers it: no sheet, no lock, no app switcher.
    var isInFront: Bool

    func makeUIView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(model: model)
        controller.host = host
        return host
    }

    func updateUIView(_ host: TerminalHostView, context: Context) {
        controller.host = host
        host.fitsWidth = fitsWidth
        // Read here so that a change draws again: who may type, and Ctrl.
        host.typingChanged(
            model.typing, ctrl: model.ctrl, hasKeyboard: hasKeyboard, isInFront: isInFront)
    }

    static func dismantleUIView(_ host: TerminalHostView, coordinator: ()) {
        host.stopRepeating()
        host.model.onDraw = nil
    }
}

/// SwiftTerm's view as a mirror of a terminal that lives on the Mac.
final class MirrorTerminalView: SwiftTerm.TerminalView {
    var onPaste: (() -> Void)?
    /// A key of a hardware keyboard. True when it was dealt with.
    var onKey: ((HardwareKey, UIPress) -> Bool)?
    /// What VoiceOver is told of the terminal, asked when it asks.
    var spokenLine: (() -> String)?
    var onActivate: (() -> Bool)?
    /// When the keyboard was last taken from it.
    var lostFocus: ContinuousClock.Instant?

    override func resignFirstResponder() -> Bool {
        let had = isFirstResponder
        let resigned = super.resignFirstResponder()
        if had, resigned { lostFocus = .now }
        return resigned
    }

    /// Keys with a meaning of their own are read here, so that they send
    /// what the desktop's do (SwiftTerm's own reading of some differs:
    /// Shift-Enter would send a plain Enter, and so send a message half
    /// written). Text goes on to the text system.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // While a character is being composed its keys belong to that.
        guard markedTextRange == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        var text: Set<UIPress> = []
        var shortcuts: Set<UIPress> = []
        for press in presses {
            guard let pressed = press.key, let key = HardwareKey(pressed) else {
                text.insert(press)
                continue
            }
            if onKey?(key, press) == true { continue }
            // Past SwiftTerm, which would type some of them.
            if key.modifiers.contains(.command) {
                shortcuts.insert(press)
            } else {
                text.insert(press)
            }
        }
        if !text.isEmpty { super.pressesBegan(text, with: event) }
        if !shortcuts.isEmpty { next?.pressesBegan(shortcuts, with: event) }
    }

    // VoiceOver: one element, which says where the cursor is and is read a
    // line at a time (SwiftTerm's `UIAccessibilityReadingContent`). Output
    // is never read out as it comes: it comes faster than it can be said,
    // and most of it is a screen drawing itself again.
    override var accessibilityValue: String? {
        get { spokenLine?() }
        set {}
    }

    override func accessibilityActivate() -> Bool { onActivate?() ?? false }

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
    private var hasKeyboard = false
    private var wantsFocus = false
    private var laidOutWidth: CGFloat = 0
    /// What the user last had at the top left, on the terminal unzoomed.
    /// Kept apart from the scroll view's own offset, which an unfolded
    /// phone that shows the whole terminal sets to nothing.
    private var place = CGPoint.zero
    /// Whether the zoom is the one fitting chose, rather than a pinch.
    private var isFitted = true
    /// The view is being moved or zoomed here, not by the user's fingers.
    private var isMovedByCode = false
    /// The next time the cursor is followed, its column is too: the user
    /// typed, and should see what.
    private var followsColumn = false
    /// Presses a key that is held down again and again.
    private var repeating: (press: UIPress, timer: Timer)?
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
    private static let largestZoom: CGFloat = 4
    /// The smallest scale a fit chooses by itself: 6 pt letters, and with
    /// Dynamic Type larger ones, up to 15 pt. Past that so little of a
    /// terminal is left on a phone that a pinch had better decide.
    private var smallestRead: CGFloat {
        let points = UIFontMetrics(forTextStyle: .footnote).scaledValue(
            for: 6, compatibleWith: traitCollection)
        return min(max(points, 6), 15) / Self.font.pointSize
    }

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
        terminal.onKey = { [weak self] key, press in self?.pressed(key, press) ?? false }
        terminal.accessibilityLabel = "Terminal"
        terminal.spokenLine = { [weak self] in self?.cursorLine ?? "" }
        terminal.onActivate = { [weak self] in
            guard let self, self.takesKeys else { return false }
            self.showKeyboard()
            return true
        }
        terminal.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Read the screen") { [weak self] _ in
                guard let self else { return false }
                say(spokenLines(self.screenText()))
                return true
            }
        ]
        terminal.inputAccessoryView = nil
        terminal.inputView = noKeyboard
        applyColors()

        scroll.delegate = self
        scroll.bouncesZoom = true
        scroll.alwaysBounceVertical = false
        scroll.showsHorizontalScrollIndicator = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .none
        // Arrows and Space are the terminal's.
        scroll.allowsKeyboardScrolling = false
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
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (view: TerminalHostView, _) in
            if view.isFitted { view.applyZoom(reset: true) }
        }
        resize(to: size)
        model.onDraw = { [weak self] draw in self?.draw(draw) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The desktop's terminal colours, dark in both themes.
    private func applyColors() {
        let ground = UIColor(rgb: TerminalPalette.background)
        overrideUserInterfaceStyle = .dark
        backgroundColor = ground
        scroll.backgroundColor = ground
        terminal.nativeBackgroundColor = ground
        terminal.nativeForegroundColor = UIColor(rgb: TerminalPalette.foreground)
        terminal.caretColor = UIColor(rgb: TerminalPalette.cursor)
        terminal.installColors(
            TerminalPalette.ansi.map { rgb in
                // Eight bits a channel, spread over SwiftTerm's sixteen.
                func channel(_ shift: UInt32) -> UInt16 { UInt16((rgb >> shift) & 0xff) * 0x101 }
                return SwiftTerm.Color(red: channel(16), green: channel(8), blue: channel(0))
            })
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
        let outer = isMovedByCode
        isMovedByCode = true
        defer { isMovedByCode = outer }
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
        applyZoom(reset: laidOutWidth == 0 || isFitted)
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
        let outer = isMovedByCode
        isMovedByCode = true
        defer { isMovedByCode = outer }
        if reset {
            // Fitted, but never so small that it cannot be read: a very
            // wide terminal starts at the smallest size that reads and
            // pans, and a pinch still brings all of it in.
            scroll.zoomScale = fitsWidth ? max(fit, smallestRead) : max(1, smallestRead)
            // Zooming keeps the middle; a line is read from its start.
            scroll.contentOffset.x = 0
            place.x = 0
            isFitted = true
        } else {
            scroll.zoomScale = min(
                max(scroll.zoomScale, scroll.minimumZoomScale), scroll.maximumZoomScale)
        }
        followSoon()
    }

    /// The phone was folded, unfolded or turned. What was being read stays:
    /// the cursor, if that was followed, and otherwise the row at the top;
    /// and a zoom that the user chose.
    private func widthChanged() {
        isMovedByCode = true
        defer { isMovedByCode = false }
        let place = place
        applyZoom(reset: isFitted)
        self.place = place
        let now = scroll.zoomScale
        let end = CGPoint(
            x: max(0, scroll.contentSize.width - scroll.bounds.width),
            y: max(0, scroll.contentSize.height - scroll.bounds.height))
        // This way also stops a scroll that is still coasting.
        scroll.setContentOffset(
            CGPoint(x: min(max(0, place.x * now), end.x), y: min(max(0, place.y * now), end.y)),
            animated: false)
        followSoon()
    }

    /// The user, or the cursor that is followed, chose what is in view.
    private func placeChosen() {
        let zoom = scroll.zoomScale
        place = CGPoint(x: scroll.contentOffset.x / zoom, y: scroll.contentOffset.y / zoom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // SwiftUI makes room for the keyboard, but can miss it when the
        // phone is folded with the keyboard up. Whatever the keyboard still
        // covers is taken off here, so that the prompt is never behind it.
        var room = bounds
        room.size.height = min(max(keyboardEdge.frame.minY, 0), bounds.height)
        scroll.frame = room
        if laidOutWidth == 0, bounds.width > 0 {
            laidOutWidth = bounds.width
            applyZoom(reset: true)
        } else if bounds.width != laidOutWidth, bounds.width > 0 {
            laidOutWidth = bounds.width
            widthChanged()
        } else {
            // The keyboard came or went: keep the cursor in sight.
            followSoon()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

    /// Noted all along, not when the scroll comes to rest: the phone can be
    /// folded while it still coasts.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isMovedByCode, scrollView.bounds.width == laidOutWidth,
            scrollView.isDragging || scrollView.isDecelerating
        else { return }
        followsCursor = cursorInSight
        placeChosen()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale: CGFloat) {
        // Zooming in code ends here too.
        guard !isMovedByCode else { return }
        followsCursor = cursorInSight
        isFitted = false
        placeChosen()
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
            // The row only, unless the user is typing: following the column
            // of every redraw would swing a wide terminal from side to side.
            var target = self.cursor.insetBy(dx: -24, dy: -8)
            if !self.followsColumn {
                target.origin.x = self.scroll.contentOffset.x
                target.size.width = 1
            }
            self.scroll.scrollRectToVisible(target, animated: false)
            if self.followsColumn { self.placeChosen() }
            self.followsColumn = false
        }
    }

    // MARK: Typing

    func typingChanged(
        _ typing: TerminalStreamModel.Typing, ctrl: Bool, hasKeyboard: Bool, isInFront: Bool
    ) {
        bar.ctrl = ctrl
        if typing.takesKeys != takesKeys || hasKeyboard != self.hasKeyboard {
            takesKeys = typing.takesKeys
            self.hasKeyboard = hasKeyboard
            // Watch-only still takes focus, for selecting and copying, with
            // no keyboard under it.
            terminal.inputView = takesKeys ? nil : noKeyboard
            // The bar is for the keys a hardware keyboard has.
            terminal.inputAccessoryView = takesKeys && !hasKeyboard ? bar : nil
            terminal.accessibilityHint = takesKeys ? "Double-tap to type." : nil
            if terminal.isFirstResponder { terminal.reloadInputViews() }
        }
        if !takesKeys || !isInFront { stopRepeating() }
        let wants = takesKeys && hasKeyboard && isInFront
        guard wants != wantsFocus else { return }
        wantsFocus = wants
        // With a keyboard on the desk, an open terminal is typed into
        // without touching it first. Not while SwiftUI is still drawing.
        if wants { DispatchQueue.main.async { [weak self] in self?.takeFocus() } }
    }

    private func takeFocus() {
        guard wantsFocus, window != nil, !terminal.isFirstResponder else { return }
        _ = terminal.becomeFirstResponder()
    }

    /// Folding or unfolding the phone moves this view from one column to
    /// the other: out of the window and back in at once. The system takes
    /// the keyboard away just before, so one that was up a moment ago is
    /// asked for again.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return stopRepeating() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            if let lost = self.terminal.lostFocus, .now - lost < .seconds(1) {
                _ = self.terminal.becomeFirstResponder()
            }
            self.takeFocus()
        }
    }

    func showKeyboard() {
        guard takesKeys else { return }
        followsCursor = true
        _ = terminal.becomeFirstResponder()
    }

    func hideKeyboard() {
        stopRepeating()
        _ = terminal.resignFirstResponder()
        // Put away on purpose.
        terminal.lostFocus = nil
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

    /// The line the cursor is on, for VoiceOver.
    private var cursorLine: String {
        guard
            let screen = terminal.terminalContentSnapshot(
                region: .history(maximumScrollbackRows: -1)),
            let row = screen.rows.first(where: { $0.absoluteRow == screen.cursorRow })
        else { return "" }
        let line = spokenLines(row.text)
        return line.isEmpty ? "Empty line" : line
    }

    func selectAll() {
        _ = terminal.becomeFirstResponder()
        terminal.selectAll()
    }

    func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        model.paste(text, bracketed: terminal.terminalStateSnapshot().bracketedPasteMode)
    }

    /// What the terminal's program wants of the keys.
    private var keyMode: HardwareKey.Mode {
        // No rows are asked for: only the modes.
        let state = terminal.terminalContentSnapshot(region: .rows(0..<0))?.inputState
        return HardwareKey.Mode(
            applicationCursor: state?.applicationCursor ?? false,
            disambiguate: state?.keyboardEnhancementFlags.contains(.disambiguate) ?? false)
    }

    /// A key of a hardware keyboard. False for one that is not the
    /// terminal's: text, or one of the app's shortcuts.
    private func pressed(_ key: HardwareKey, _ press: UIPress) -> Bool {
        stopRepeating()
        let act: @MainActor (TerminalHostView) -> Void
        switch key.meaning(in: keyMode) {
        case .leave: return false
        case .type(let bytes): act = { $0.typed(bytes) }
        case .scroll(let where_): act = { $0.scroll(where_) }
        }
        act(self)
        if key.repeats {
            // Until the press says that it is over. SwiftTerm's own
            // `pressesEnded` can't be overridden, and does not hand the
            // event on to the views above.
            let timer = Timer(fire: .now + 0.4, interval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    switch self?.repeating?.press.phase {
                    case .began, .changed, .stationary: self.map(act)
                    default: self?.stopRepeating()
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            repeating = (press, timer)
        }
        return true
    }

    func stopRepeating() {
        repeating?.timer.invalidate()
        repeating = nil
    }

    /// What the user typed, on its way to the model, which decides whether
    /// it goes any further.
    private func typed(_ bytes: Data) {
        followsCursor = true
        followsColumn = true
        model.type(bytes)
    }

    /// Read what is above. A terminal taller than the room it has is
    /// panned first, and then scrolled through its history.
    private func scroll(_ where_: HardwareKey.Scroll) {
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        let page = scroll.bounds.height * 0.9
        let y = scroll.contentOffset.y
        let rows = max(1, terminal.terminalDimensions.rows - 1)
        switch where_ {
        case .pageUp:
            if y > 0 {
                scroll.contentOffset.y = max(0, y - page)
            } else {
                terminal.scrollUp(lines: rows)
            }
        case .pageDown:
            if terminal.canScroll, terminal.scrollPosition < 1 {
                terminal.scrollDown(lines: rows)
            } else {
                scroll.contentOffset.y = min(bottom, y + page)
            }
        case .top:
            terminal.scroll(toPosition: 0)
            scroll.contentOffset.y = 0
        case .bottom:
            terminal.scroll(toPosition: 1)
            scroll.contentOffset.y = bottom
        }
        followsCursor = cursorInSight
        placeChosen()
    }

    private func pressed(_ key: TerminalKeyBar.Key) {
        followsCursor = true
        followsColumn = true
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
        typed(Data(data))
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
    /// A finger's room, and a little air over the keyboard.
    private static let height: CGFloat = 48

    init() {
        super.init(
            frame: CGRect(x: 0, y: 0, width: 320, height: Self.height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        // Unfolded, it lies over the list as well as the terminal.
        backgroundColor = UIColor(rgb: TerminalPalette.background)
        translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView()
        row.axis = .horizontal
        // The gap between two keys is inside them, so that every point of
        // the bar is some key's, and the arrows show without scrolling.
        row.spacing = 0
        row.alignment = .fill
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
            heightAnchor.constraint(equalToConstant: Self.height),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroller.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -2),
            hide.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            hide.topAnchor.constraint(equalTo: topAnchor),
            hide.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(
                equalTo: scroller.contentLayoutGuide.trailingAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: scroller.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func makeButton(_ key: Key, title: String, symbol: String?, name: String) -> UIButton {
        var look = UIButton.Configuration.gray()
        look.cornerStyle = .capsule
        look.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 6, bottom: 7, trailing: 6)
        look.background.backgroundInsets = NSDirectionalEdgeInsets(
            top: 8, leading: 2, bottom: 8, trailing: 2)
        if let symbol {
            look.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        } else {
            var text = AttributedString(title)
            text.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            look.attributedTitle = text
        }
        let button = UIButton(configuration: look)
        button.accessibilityLabel = name
        // The bar cannot grow with the text without hiding the terminal.
        // At the largest sizes, holding a key shows it large, as the
        // system's own bars do.
        button.showsLargeContentViewer = true
        button.largeContentTitle = name
        button.largeContentImage = symbol.flatMap { UIImage(systemName: $0) }
        button.addInteraction(UILargeContentViewerInteraction())
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: touchTarget).isActive = true
        // Ctrl stays lit while it is held for the next key.
        button.configurationUpdateHandler = { button in
            var look = button.configuration
            look?.background.backgroundColor =
                button.isSelected
                ? UIColor(TempestPalette.blue) : UIColor(TempestPalette.surface1)
            let ink = UIColor(button.isSelected ? TempestPalette.onBlue : TempestPalette.text)
            look?.baseForegroundColor = ink
            if let title = look?.attributedTitle {
                var title = title
                title.foregroundColor = ink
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
