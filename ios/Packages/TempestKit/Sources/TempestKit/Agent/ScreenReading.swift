/// A stretch of an agent's screen that is drawn one way: a paragraph of
/// what it says, one line of a diff, a rule.
public struct ScreenPiece: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// What the user said to the agent.
        case asked
        /// The agent's own words, or a prompt's.
        case says
        /// Something it does, `Bash(swift test)`: the first `name`
        /// characters of the text are what it is called.
        case tool(name: Int)
        /// What came of that, as a program wrote it.
        case result
        /// A line of a diff.
        case added, removed, unchanged
        /// One of the answers a prompt offers, and whether it is the one
        /// that Enter gives.
        case choice(marked: Bool)
        /// The line that says it is busy.
        case working
        /// The agent's own box to type in, and what is typed there.
        case input
        /// What matters least: counts, hints, the line at the bottom.
        case quiet
        /// A line across the screen.
        case rule
        /// A table, code, a drawing, or anything not known: every column
        /// where the terminal has it.
        case plain
        case blank
    }

    public var kind: Kind
    /// `⏺`, `❯`, `⎿`, `-` or `1.`, or nothing.
    public var marker: String
    /// Without the marker and without the spaces before it. A line that
    /// the program ended itself ends in U+2028.
    public var text: String
    /// The column it starts in.
    public var indent: Int
    /// The terminal's own lines, as they are.
    public var raw: String

    /// The first of those lines, counted from 0 in the text that was read,
    /// and where in it the marker stands, or else the text, in UTF-16
    /// units: as the daemon counts what it says of a line's colours.
    public var line = 0
    public var column = 0
    /// Where each part of `text` was.
    public var sources: [Source] = []

    /// `length` units of `text`, from `at`, are those of `line` from
    /// `column`.
    public struct Source: Equatable, Sendable {
        public var at: Int
        public var line: Int
        public var column: Int
        public var length: Int
    }
}

/// Reads an agent's plain text back into what it was laid out from, to be
/// drawn for the width of a phone.
///
/// The Mac sends the screen as text, with every sentence broken where that
/// terminal ends, and its colours apart from it (`ScreenLooks`). What is
/// said, done and asked is told apart by the signs that Claude, Codex and
/// the like put before it. This is only about how a line looks: nothing is
/// left out or reordered, no state is read from it, and what is not
/// recognised is drawn as the terminal has it.
public struct ScreenReader: Sendable {
    /// How wide the terminal is. A line that stops well short of it was
    /// ended by the program, and stays ended.
    private let columns: Int
    private var block = Block.none
    private var afterRule = false
    /// Past the box to type in: only the agent's status line comes there.
    private var belowInput = false
    /// In what an edit came to, where a line's code may begin right after
    /// its sign. Elsewhere `8 -rw-r--r--` is a file.
    private var inDiff = false

    private enum Block: Sendable { case none, asked, says, tool, result, input }

    public init(columns: Int) { self.columns = columns }

    /// The pieces of `text`, which follows what was read before.
    public mutating func read(_ text: String) -> [ScreenPiece] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .map { Line($1, index: $0) }
        var pieces: [ScreenPiece] = []
        var at = 0
        while at < lines.count {
            at += next(lines[at...], into: &pieces)
        }
        return Self.withChoices(pieces)
    }

    /// One line, and what it was broken from.
    fileprivate struct Line: Sendable {
        let raw: Substring
        /// Which line of the text it is.
        let index: Int
        let indent: Int
        let body: Substring

        init(_ raw: Substring, index: Int) {
            self.raw = raw
            self.index = index
            body = raw.drop { $0 == " " }
            indent = raw.count - body.count
        }

        /// Where `part` of this line begins, in UTF-16 units.
        func column(of part: Substring) -> Int {
            raw.utf16.distance(from: raw.startIndex, to: part.startIndex)
        }

        var isBlank: Bool { body.isEmpty }
        var length: Int { raw.count }

        /// The sign at its start and what follows, when it is one of these.
        func after(_ signs: String) -> (sign: String, text: Substring, column: Int)? {
            guard let first = body.first, signs.contains(first) else { return nil }
            let rest = body.dropFirst()
            guard rest.isEmpty || rest.first == " " || rest.first == "\u{A0}" else { return nil }
            let text = rest.drop { $0 == " " || $0 == "\u{A0}" }
            return (String(first), text, indent + 1 + rest.count - text.count)
        }

        /// `- `, `• ` or `12. ` before an item of a list.
        var item: (sign: String, text: Substring, column: Int)? {
            if let bullet = after("-•*–◦") { return bullet.text.isEmpty ? nil : bullet }
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            let rest = body.dropFirst(digits.count)
            guard !digits.isEmpty, digits.count < 4, let dot = rest.first, dot == "." || dot == ")",
                rest.dropFirst().first == " "
            else { return nil }
            let text = rest.dropFirst().drop { $0 == " " }
            guard !text.isEmpty else { return nil }
            return (digits + String(dot), text, indent + body.count - text.count)
        }
    }

    private static let spoken = "⏺●•"
    private static let pointers = "❯›"
    private static let results = "⎿└"

    /// Reads one piece, or a paragraph of them, and says how many lines
    /// that took.
    private mutating func next(_ lines: ArraySlice<Line>, into pieces: inout [ScreenPiece]) -> Int {
        let line = lines[lines.startIndex]
        func piece(_ kind: ScreenPiece.Kind, _ text: Substring, marker: String = "")
            -> ScreenPiece
        {
            ScreenPiece(kind, text, of: line, marker: marker)
        }

        if line.isBlank {
            pieces.append(piece(.blank, line.body))
            return 1
        }
        if let label = Self.rule(line.body) {
            pieces.append(piece(label.isEmpty ? .rule : .quiet, label.isEmpty ? label : line.body))
            if block == .input { belowInput = true }
            block = .none
            afterRule = true
            return 1
        }
        let wasAfterRule = afterRule
        afterRule = false

        if line.indent == 0, let said = line.after(Self.spoken) {
            belowInput = false
            let doing = Self.toolName(said.text)
            let answered = lines.dropFirst().first?.after(Self.results) != nil
            if doing != nil || answered {
                block = .tool
                let name = doing ?? said.text.prefix { $0 != " " }.count
                return gather(
                    lines, piece(.tool(name: name), said.text, marker: said.sign),
                    acrossBlanks: false,
                    into: &pieces)
            }
            block = .says
            return paragraph(lines, first: said, into: &pieces)
        }
        if let pointed = line.after(Self.pointers) ?? (line.indent == 0 ? line.after(">") : nil) {
            if pointed.text.first?.isNumber == true, Line(pointed.text, index: 0).item != nil {
                block = .none
                pieces.append(piece(.choice(marked: true), pointed.text, marker: pointed.sign))
                return 1
            }
            if wasAfterRule {
                block = .input
                return gather(
                    lines, piece(.input, pointed.text, marker: pointed.sign), acrossBlanks: false,
                    into: &pieces)
            }
            if line.indent == 0 {
                belowInput = false
                block = .asked
                return gather(
                    lines, piece(.asked, pointed.text, marker: pointed.sign), acrossBlanks: true,
                    into: &pieces)
            }
            pieces.append(piece(.choice(marked: true), pointed.text, marker: pointed.sign))
            return 1
        }
        if let result = line.after(Self.results) {
            block = .result
            inDiff = ["Added ", "Removed ", "Updated "].contains { result.text.hasPrefix($0) }
            pieces.append(piece(.result, result.text, marker: result.sign))
            return 1
        }
        if belowInput {
            pieces.append(piece(.quiet, line.body))
            return 1
        }
        if let changed = Self.changed(line.body, inDiff: inDiff && block == .result) {
            pieces.append(piece(changed, line.body))
            return 1
        }
        if line.indent == 0 {
            block = .none
            if let first = line.body.first, !first.isASCII, !first.isLetter, !first.isNumber,
                line.body.dropFirst().first == " ", !Self.draws(first)
            {
                // `✻ Working… (esc to interrupt)`, and `✻ Worked for 6s`.
                let busy = line.body.contains("…")
                pieces.append(
                    piece(busy ? .working : .quiet, line.body.dropFirst(2), marker: String(first)))
                return 1
            }
        }
        if block == .result, line.indent >= 3 {
            let numbered = Self.isNumbered(line.body)
            pieces.append(piece(numbered ? .unchanged : .result, line.body))
            return 1
        }
        if Self.isCount(line.body) || Self.isHint(line.body) {
            block = .says
            pieces.append(piece(.quiet, line.body))
            return 1
        }
        if block == .result { block = .says }
        return paragraph(lines, first: nil, into: &pieces)
    }

    /// The lines that belong to `first`, which are indented under it: a
    /// message of several lines, or a long command.
    private func gather(
        _ lines: ArraySlice<Line>, _ first: ScreenPiece, acrossBlanks: Bool,
        into pieces: inout [ScreenPiece]
    ) -> Int {
        var whole = first
        var last = lines.startIndex
        var at = last + 1
        while at < lines.endIndex {
            let line = lines[at]
            if line.isBlank, acrossBlanks {
                at += 1
                continue
            }
            guard line.indent >= 2, !line.isBlank, line.after(Self.results) == nil,
                Self.rule(line.body) == nil, line.after(Self.pointers) == nil
            else { break }
            let gap = at - last - 1
            if gap > 0 {
                whole.text += String(repeating: "\u{2028}", count: gap + 1)
            } else {
                whole.text += continues(lines[last], line) ? " " : "\u{2028}"
            }
            whole.append(line.body, of: line)
            whole.raw += String(repeating: "\n", count: gap + 1) + line.raw
            last = at
            at += 1
        }
        pieces.append(whole)
        return last - lines.startIndex + 1
    }

    /// Lines up to a blank one, or to one with a sign of its own: put back
    /// together when they are sentences, and left alone when they are not.
    private func paragraph(
        _ lines: ArraySlice<Line>, first: (sign: String, text: Substring, column: Int)?,
        into pieces: inout [ScreenPiece]
    ) -> Int {
        var end = lines.startIndex + 1
        while end < lines.endIndex {
            let line = lines[end]
            guard !line.isBlank, line.indent > 0 || first == nil,
                line.after(Self.pointers) == nil, line.after(Self.results) == nil,
                line.indent > 0 || line.after(Self.spoken) == nil,
                Self.rule(line.body) == nil, Self.changed(line.body) == nil,
                !Self.isCount(line.body)
            else { break }
            end += 1
        }
        let run = lines[lines.startIndex..<end]
        let words = run.indices.map {
            $0 == run.startIndex ? first?.text ?? run[$0].body : run[$0].body
        }
        guard first != nil || Self.areSentences(words) else {
            for line in run {
                pieces.append(ScreenPiece(.plain, line.body, of: line))
            }
            return run.count
        }

        var column = 0
        for (index, line) in zip(run.indices, run) {
            if index == run.startIndex, let first {
                var said = ScreenPiece(.says, first.text, of: line, marker: first.sign)
                said.indent = 0
                pieces.append(said)
                column = first.column
            } else if let item = line.item {
                pieces.append(ScreenPiece(.says, item.text, of: line, marker: item.sign))
                column = item.column
            } else if index > run.startIndex, line.indent == column,
                continues(run[index - 1], line)
            {
                pieces[pieces.count - 1].text += " "
                pieces[pieces.count - 1].append(line.body, of: line)
                pieces[pieces.count - 1].raw += "\n" + line.raw
            } else {
                pieces.append(ScreenPiece(.says, line.body, of: line))
                column = line.indent
            }
        }
        return run.count
    }

    /// Whether `line` is where it is only because its first word had no
    /// room at the end of `before`.
    private func continues(_ before: Line, _ line: Line) -> Bool {
        let word = line.body.prefix { $0 != " " }.count
        // An agent leaves a few columns free at the edge.
        return before.length + 1 + word > columns - 4
    }

    // MARK: What a line is

    /// Nil unless the line is drawn across the screen; then what is
    /// written in it, if anything is.
    private static func rule(_ body: Substring) -> Substring? {
        func dashes(_ character: Character) -> Bool { "─━═╌┄▔▁".contains(character) }
        guard body.count >= 8, body.prefix(2).allSatisfy(dashes) else { return nil }
        let label = body.drop(while: dashes)
        guard !label.isEmpty else { return "" }
        guard body.last.map(dashes) == true, !label.contains("┬"), !label.contains("┼"),
            !label.contains("┴")
        else { return nil }
        return label
    }

    /// `Bash(swift test)`, `linear - Get issue (MCP)(id: "A-1")`.
    private static func toolName(_ text: Substring) -> Int? {
        guard let open = text.firstIndex(of: "("),
            text.first?.isUppercase == true || text.contains("(MCP)(")
        else { return nil }
        if let mcp = text.firstRange(of: "(MCP)(") {
            return text.distance(from: text.startIndex, to: mcp.lowerBound) + 5
        }
        let name = text[..<open]
        guard !name.isEmpty,
            name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-:.".contains($0)) })
        else { return nil }
        return name.count
    }

    /// `41 + let a = 1`: a line of a diff, by its number and sign. Known to
    /// be `inDiff`, `41 +let a = 1` is one too.
    private static func changed(_ body: Substring, inDiff: Bool = false) -> ScreenPiece.Kind? {
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let rest = body.dropFirst(digits.count)
        let sign = rest.drop { $0 == " " }
        guard rest.first == " ", let first = sign.first, first == "+" || first == "-",
            inDiff || sign.count == 1 || sign.dropFirst().first == " "
        else { return nil }
        return first == "+" ? .added : .removed
    }

    /// `42   let b = 2`: a line of a diff that is there to find the others.
    private static func isNumbered(_ body: Substring) -> Bool {
        let rest = body.drop { $0.isASCII && $0.isNumber }
        return rest.count < body.count && (rest.isEmpty || rest.hasPrefix("  "))
    }

    /// `Read 3 files, ran 7 shell commands · 1 failed`: Claude's count of
    /// what it did, in place of each.
    private static func isCount(_ body: Substring) -> Bool {
        let verbs = [
            "Ran", "Read", "Searched", "Listed", "Edited", "Wrote", "Called", "Fetched", "Running",
            "Reading", "Searching", "Listing", "Editing", "Writing", "Calling", "Fetching",
        ]
        let words = body.split(separator: " ", maxSplits: 5)
        guard words.count >= 3, verbs.contains(String(words[0])) else { return false }
        guard let last = body.last, last != ".", last != ":" else { return false }
        return words.dropFirst().prefix(4).contains { $0.allSatisfy(\.isNumber) }
    }

    /// `Esc to cancel · Tab to amend`.
    private static func isHint(_ body: Substring) -> Bool {
        let keys = ["Esc to", "Enter to", "Press ", "ctrl+", "Ctrl+", "shift+", "↑/↓", "?"]
        return body.count < 120 && !body.hasSuffix(".")
            && (keys.contains { body.hasPrefix($0) } || body.hasPrefix("… +"))
    }

    private static func draws(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) }
    }

    /// Whether these lines are words to be read. Anything in doubt is not:
    /// a sentence in a terminal's letters can be read, and code whose
    /// columns have moved cannot.
    private static func areSentences(_ lines: [Substring]) -> Bool {
        var letters = 0
        var signs = 0
        var all = 0
        for line in lines {
            var spaces = 0
            for character in line {
                if draws(character) { return false }
                spaces = character == " " ? spaces + 1 : 0
                // Columns.
                if spaces == 3 { return false }
                if character.isLetter { letters += 1 }
                if "{}<>=;|$\\".contains(character) { signs += 1 }
                all += 1
            }
        }
        guard letters * 2 > all, signs * 33 <= all else { return false }
        // `swift test --filter Reading` alone: a command, not a sentence.
        guard let first = lines.first, let last = lines.last?.last else { return false }
        if Line(first, index: 0).item != nil { return true }
        guard let start = first.first, start.isLowercase else { return true }
        return ".:?!…".contains(last)
    }

    /// The answers beside the marked one, which have only their numbers.
    private static func withChoices(_ pieces: [ScreenPiece]) -> [ScreenPiece] {
        var pieces = pieces
        for marked in pieces.indices where pieces[marked].kind == .choice(marked: true) {
            for step in [-1, 1] {
                var at = marked + step
                while pieces.indices.contains(at) {
                    let piece = pieces[at]
                    if piece.kind == .choice(marked: false) { break }
                    guard piece.kind == .says || piece.kind == .plain,
                        piece.indent > pieces[marked].indent
                    else {
                        break
                    }
                    pieces[at].kind = .choice(marked: false)
                    if !piece.marker.isEmpty { pieces[at].takeInMarker() }
                    at += step
                }
            }
        }
        return pieces
    }
}

extension ScreenPiece {
    fileprivate init(
        _ kind: Kind, _ text: Substring, of line: ScreenReader.Line, marker: String = ""
    ) {
        self.init(
            kind: kind, marker: marker, text: "", indent: line.indent, raw: String(line.raw),
            line: line.index, column: line.column(of: line.body), sources: [])
        append(text, of: line)
    }

    fileprivate mutating func append(_ part: Substring, of line: ScreenReader.Line) {
        guard !part.isEmpty else { return }
        sources.append(
            Source(
                at: text.utf16.count, line: line.index, column: line.column(of: part),
                length: part.utf16.count))
        text += part
    }

    /// The marker as the start of the text.
    fileprivate mutating func takeInMarker() {
        let length = marker.utf16.count
        for index in sources.indices { sources[index].at += length + 1 }
        sources.insert(Source(at: 0, line: line, column: column, length: length), at: 0)
        text = marker + " " + text
        marker = ""
    }

    /// The parts of the text that name something in a computer: a path, a
    /// file, an option, a function. The Mac's terminal has them in a
    /// colour. This is for when that is not known.
    public var names: [Range<String.Index>] {
        guard kind == .says || kind == .asked else { return [] }
        return text.split { $0 == " " || $0 == "\u{2028}" }.compactMap { word in
            var word = word
            while let first = word.first, "\"'“‘([".contains(first) { word = word.dropFirst() }
            while let last = word.last, "\"'”’,.:;?!])…".contains(last), !word.hasSuffix("()") {
                word = word.dropLast()
            }
            return Self.isName(word) ? word.startIndex..<word.endIndex : nil
        }
    }

    private static let endings: Set<String> = [
        "swift", "rs", "md", "json", "toml", "yml", "yaml", "js", "ts", "tsx", "jsx", "py", "sh",
        "css", "html", "txt", "lock", "plist", "png", "svg", "go", "rb", "java", "kt", "c", "h",
        "cpp", "sql", "env", "app", "xcodeproj",
    ]

    private static func isName(_ word: Substring) -> Bool {
        guard word.count > 2, word.contains(where: \.isLetter) else { return false }
        if word.hasSuffix("()") || word.contains("://") { return true }
        if word.hasPrefix("--") { return true }
        if word.hasPrefix("~/") || word.hasPrefix("./") || word.hasPrefix("../") { return true }
        let ending = word.split(separator: ".").last.map { $0.lowercased() } ?? ""
        let hasEnding = word.contains(".") && endings.contains(ending)
        if word.contains("/") {
            return hasEnding || word.hasPrefix("/") || word.count(where: { $0 == "/" }) > 1
        }
        if hasEnding { return word.first != "." || word.count > 3 }
        // `snake_case`
        return word.dropFirst().dropLast().contains("_")
    }
}
