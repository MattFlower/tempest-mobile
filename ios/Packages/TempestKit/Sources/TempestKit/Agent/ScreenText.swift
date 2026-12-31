/// An agent's screen and history, made fit to draw: text a terminal held,
/// which may contain anything.
public enum ScreenText {
    /// `raw` with what a text view would act on taken out. What is shown
    /// must be what the Mac would show, since the user answers prompts by
    /// it, so characters that reorder or hide text are not left to work:
    ///
    /// - control characters become their pictures (`␛` for Esc), and C1
    ///   controls the replacement character;
    /// - explicit bidirectional controls, which can make a line read
    ///   otherwise than it is stored, are dropped;
    /// - Unicode line and paragraph separators become spaces, so that a
    ///   line of the terminal stays one line.
    public static func display(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case _ where isDropped(scalar.value):
                continue
            case 0x0A, 0x09:
                out.append(scalar)
            case 0x00...0x1F:
                out.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
            case 0x7F:
                out.append("\u{2421}")
            case 0x80...0x9F:
                out.append("\u{FFFD}")
            case 0x2028, 0x2029, 0x85:
                out.append(" ")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// What `display` leaves out: carriage returns, and what reorders text.
    private static func isDropped(_ value: UInt32) -> Bool {
        switch value {
        case 0x0D, 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: true
        default: false
        }
    }

    /// The colours of `display(raw)`, from those of `raw`: what comes after
    /// a character that was left out has moved up. (What `display` puts in
    /// the place of a character is as long as it.) Nil when they are not
    /// the colours of `raw` at all.
    static func colors(_ colors: TextColors?, of raw: String) -> TextColors? {
        guard var colors else { return nil }
        let lines = raw.utf16.split(separator: 0x0A, omittingEmptySubsequences: false)
        guard lines.count == colors.lines.count else { return nil }
        for (index, line) in lines.enumerated() where !colors.lines[index].isEmpty {
            let dropped = line.enumerated().filter { isDropped(UInt32($1)) }.map(\.offset)
            guard !dropped.isEmpty else { continue }
            colors.lines[index] = colors.lines[index].compactMap { run in
                let before = dropped.count { $0 < run.start }
                let within = dropped.count { $0 >= run.start && $0 < run.start + run.length }
                guard run.length > within else { return nil }
                return StyleRun(
                    start: run.start - before, length: run.length - within, style: run.style)
            }
        }
        return colors
    }

    /// The colours of `above`, which is the top of `history`.
    static func colors(_ colors: TextColors?, of above: String, from history: String)
        -> TextColors?
    {
        guard var colors,
            colors.lines.count == history.utf16.count(where: { $0 == 0x0A }) + 1
        else { return nil }
        let count = above.utf16.count { $0 == 0x0A } + 1
        colors.lines = Array(colors.lines.prefix(count))
        return self.colors(colors, of: above)
    }

    /// The part of `history` that lies above the screen. `history` ends
    /// with the screen as it was when it was read; `screen` is the screen
    /// now, a moment later. Where the two overlap is found by comparing
    /// lines, and when the screen has been redrawn meanwhile, by its length.
    public static func above(history: String, screen: String) -> String {
        let above = lines(history)
        let now = lines(screen)
        guard !now.isEmpty else { return above.joined(separator: "\n") }
        let most = min(above.count, now.count)
        var overlap = 0
        for count in stride(from: most, to: 0, by: -1)
        where above.suffix(count).elementsEqual(now.prefix(count)) {
            overlap = count
            break
        }
        // A few matching lines may be chance (blank lines, a rule). Short of
        // half the screen, take the screen's own length instead.
        if overlap < most, overlap < max(3, now.count / 2) { overlap = most }
        return above.dropLast(overlap).joined(separator: "\n")
    }

    /// Lines without the spaces at their ends, and without the empty ones
    /// at the end, as the daemon sends a screen.
    static func lines(_ text: String) -> [Substring] {
        // "\r\n" is one Character, so it is named too.
        var lines = text.split(
            omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }
        ).map { line in
            var line = line
            while line.last == " " || line.last == "\r" { line = line.dropLast() }
            return line
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}
