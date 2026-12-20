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
            case 0x0A, 0x09:
                out.append(scalar)
            case 0x0D:
                continue
            case 0x00...0x1F:
                out.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
            case 0x7F:
                out.append("\u{2421}")
            case 0x80...0x9F:
                out.append("\u{FFFD}")
            case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C:
                continue
            case 0x2028, 0x2029, 0x85:
                out.append(" ")
            default:
                out.append(scalar)
            }
        }
        return String(out)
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
