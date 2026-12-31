/// A stretch of a `ScreenPiece`'s text, in UTF-16 units, and how the agent
/// drew it.
public struct StyledRun: Equatable, Sendable {
    public var start: Int
    public var length: Int
    public var style: TextStyle

    public init(start: Int, length: Int, style: TextStyle) {
        self.start = start
        self.length = length
        self.style = style
    }
}

/// The colours of a text that `ScreenReader` has read, piece by piece: the
/// daemon has them by the terminal's lines, and a piece may be several.
public struct ScreenLooks: Sendable {
    private let colors: TextColors
    /// The first line whose colours are known.
    private let known: Int

    public init(_ colors: TextColors) {
        self.colors = colors
        known =
            colors.truncated
            ? colors.lines.firstIndex { !$0.isEmpty } ?? colors.lines.count : 0
    }

    /// Whether it is known how `piece` is drawn. If so, what has no run is
    /// plain, and not merely unknown. A text with no colours at all is as
    /// good as unknown: the app's own help to read it.
    public func know(_ piece: ScreenPiece) -> Bool {
        !colors.styles.isEmpty && colors.lines.indices.contains(piece.line) && piece.line >= known
    }

    /// How the marker of `piece` is drawn.
    public func marker(of piece: ScreenPiece) -> TextStyle {
        runs(line: piece.line, from: piece.column, length: piece.marker.utf16.count, at: 0)
            .first?.style ?? TextStyle()
    }

    /// The runs of `piece.text`, those of a sentence that was broken put
    /// back together with it.
    public func text(of piece: ScreenPiece) -> [StyledRun] {
        var all: [StyledRun] = []
        for source in piece.sources {
            for run in runs(
                line: source.line, from: source.column, length: source.length, at: source.at)
            {
                // The space where two lines were joined is of neither.
                if let last = all.last, last.style == run.style,
                    run.start == source.at, last.start + last.length == source.at - 1
                {
                    all[all.count - 1].length += 1 + run.length
                } else {
                    all.append(run)
                }
            }
        }
        return all
    }

    /// The background most of `piece.text` has, if one has more than half:
    /// what it stands on, rather than a mark on a word. `ink` is what plain
    /// text is written in.
    public func ground(of piece: ScreenPiece, plain ink: UInt32) -> UInt32? {
        var lengths: [UInt32: Int] = [:]
        for run in text(of: piece) {
            if let behind = run.style.background(plain: ink) {
                lengths[behind, default: 0] += run.length
            }
        }
        let most = lengths.max { $0.value < $1.value }
        guard let most, most.value * 2 > piece.text.utf16.count else { return nil }
        return most.key
    }

    /// The runs of `piece.raw`.
    public func raw(of piece: ScreenPiece) -> [StyledRun] {
        var all: [StyledRun] = []
        var at = 0
        for (index, line) in piece.raw.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
        {
            let length = line.utf16.count
            all += runs(line: piece.line + index, from: 0, length: length, at: at)
            at += length + 1
        }
        return all
    }

    /// The runs of a line within `length` units from `from`, for a text in
    /// which those stand at `at`.
    private func runs(line: Int, from: Int, length: Int, at: Int) -> [StyledRun] {
        guard colors.lines.indices.contains(line) else { return [] }
        return colors.lines[line].compactMap { run in
            let start = max(run.start, from)
            let end = min(run.start + run.length, from + length)
            guard start < end, colors.styles.indices.contains(run.style) else { return nil }
            return StyledRun(
                start: start - from + at, length: end - start, style: colors.styles[run.style])
        }
    }
}
