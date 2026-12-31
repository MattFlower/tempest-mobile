import Testing

@testable import TempestKit

/// The colours of the terminal's lines, once those are put back together.
struct ScreenLooksTests {
    private let red = TextStyle(foreground: .palette(1))
    private let dim = TextStyle(dim: true)
    private let bold = TextStyle(bold: true)

    /// Colours for `text`, from where words in it stand: each time `word`
    /// occurs in a line, it has `style`.
    private func colors(_ text: String, _ words: [(word: String, style: TextStyle)]) -> TextColors {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            words.enumerated().flatMap { index, entry in
                line.ranges(of: entry.word).map { range in
                    StyleRun(
                        start: line.utf16.distance(from: line.startIndex, to: range.lowerBound),
                        length: line[range].utf16.count, style: index)
                }
            }.sorted { $0.start < $1.start }
        }
        return TextColors(styles: words.map(\.style), lines: lines)
    }

    private func read(_ text: String, columns: Int = 40) -> [ScreenPiece] {
        var reader = ScreenReader(columns: columns)
        return reader.read(text)
    }

    /// What `runs` cover in `text`.
    private func covered(_ runs: [StyledRun], in text: String) -> [String] {
        let units = Array(text.utf16)
        return runs.map {
            String(decoding: units[$0.start..<$0.start + $0.length], as: UTF16.self)
        }
    }

    @Test func aRunIsFoundInASentencePutBackTogether() throws {
        let text = """
            ⏺ 日本 📁 was moved, and the old path is
              gone from the red list of names now.
            """
        let looks = ScreenLooks(
            colors(
                text, [("⏺", bold), ("📁", red), ("path is", dim), ("gone", dim), ("red list", red)])
        )
        let piece = try #require(read(text).first)
        #expect(piece.text.contains("path is gone from"))
        #expect(looks.know(piece))
        #expect(looks.marker(of: piece) == bold)
        let runs = looks.text(of: piece)
        // Of one style on both sides of the break, so the space has it too.
        #expect(covered(runs, in: piece.text) == ["📁", "path is gone", "red list"])
        #expect(runs.map(\.style) == [red, dim, red])
        #expect(
            covered(looks.raw(of: piece), in: piece.raw) == [
                "⏺", "📁", "path is", "gone", "red list",
            ])
    }

    /// Whatever the pieces are made of, a word keeps its colour, and no
    /// other gets it.
    @Test func everyPieceKeepsItsColors() {
        let text = """
            ❯ Look at KEY, and tell me what the other
              KEY is for

              then stop at KEY
            ⏺ Bash(grep KEY file)
              ⎿  one KEY
                 two KEY

            ⏺ Two things:
              1. The first KEY is long enough that it
                 goes on past KEY to here
              - KEY

              41 -  let KEY = 1
              42 +  let KEY = 2

              ┌─────┐
              │ KEY │
              └─────┘
             Do you want KEY?
             ❯ 1. Yes, KEY
               2. No, and KEY to say why
            ✻ Working on KEY… (esc)
            ────────────────────────────────────────
            ❯ KEY typed
            ────────────────────────────────────────
              ~/code KEY 38%
            """
        let looks = ScreenLooks(colors(text, [("KEY", red)]))
        let pieces = read(text)
        #expect(pieces.contains { $0.kind == .choice(marked: false) && $0.marker.isEmpty })
        var found = 0
        for piece in pieces {
            let whole = covered(looks.text(of: piece), in: piece.text)
            #expect(whole == Array(repeating: "KEY", count: piece.text.ranges(of: "KEY").count))
            let raw = covered(looks.raw(of: piece), in: piece.raw)
            #expect(raw == Array(repeating: "KEY", count: piece.raw.ranges(of: "KEY").count))
            found += whole.count
        }
        #expect(found == text.ranges(of: "KEY").count)
    }

    @Test func aRunMayBeginInTheSpacesAheadOrGoPastTheEnd() throws {
        let colors = TextColors(
            styles: [red], lines: [[StyleRun(start: 0, length: 90, style: 0)], []])
        let piece = try #require(read("  ⎿  done\n").first)
        let looks = ScreenLooks(colors)
        #expect(looks.text(of: piece) == [StyledRun(start: 0, length: 4, style: red)])
        #expect(looks.marker(of: piece) == red)
    }

    @Test func whatIsNotKnownIsNotPlain() {
        let text = "one\ntwo\nthree\nfour"
        let pieces = read(text)
        let line = [StyleRun(start: 0, length: 1, style: 0)]
        func known(_ colors: TextColors) -> [Bool] {
            pieces.map { ScreenLooks(colors).know($0) }
        }
        // The top was left out: it ends where the first runs are.
        #expect(
            known(TextColors(styles: [red], lines: [[], [], line, []], truncated: true))
                == [false, false, true, true])
        #expect(
            known(TextColors(styles: [red], lines: [[], [], line, []]))
                == [true, true, true, true])
        // None at all, and fewer lines than the text has.
        #expect(known(TextColors(styles: [], lines: [[], [], [], []])).allSatisfy { !$0 })
        #expect(known(TextColors(styles: [red], lines: [line])) == [true, false, false, false])
        // A style that is not there is no style.
        let wrong = TextColors(
            styles: [red], lines: [[StyleRun(start: 0, length: 1, style: 7)], [], [], []])
        #expect(ScreenLooks(wrong).text(of: pieces[0]).isEmpty)
    }

    @Test func theGroundIsWhatMostOfALineStandsOn() throws {
        let green = TextStyle(background: .rgb(0x225c2b))
        let word = TextStyle(background: .rgb(0x38a660))
        let line = "42 +  let a = 1"
        let piece = try #require(read(line).first)
        #expect(piece.kind == .added)
        func ground(_ runs: [StyleRun]) -> UInt32? {
            ScreenLooks(TextColors(styles: [green, word, red], lines: [runs]))
                .ground(of: piece, plain: 0xe5e5e5)
        }
        let whole = [
            StyleRun(start: 0, length: 10, style: 0), StyleRun(start: 10, length: 1, style: 1),
            StyleRun(start: 11, length: 4, style: 0),
        ]
        #expect(ground(whole) == 0x225c2b)
        #expect(ground([StyleRun(start: 10, length: 1, style: 1)]) == nil)
        #expect(ground([StyleRun(start: 0, length: 15, style: 2)]) == nil)
    }

    // MARK: Ink

    @Test func aStylesInkIsTheDesktops() {
        func ink(_ style: TextStyle, absorbing: UInt32? = nil) -> TextInk {
            style.ink(on: 0x2e2e2e, plain: 0xe5e5e5, contrast: 1, absorbing: absorbing)
        }
        #expect(ink(TextStyle()) == TextInk(foreground: 0xe5e5e5))
        #expect(ink(dim) == TextInk(foreground: 0x989898))
        #expect(ink(red) == TextInk(foreground: 0xcc6666))
        #expect(ink(TextStyle(foreground: .unknown)) == TextInk(foreground: 0xe5e5e5))
        #expect(
            ink(TextStyle(inverse: true)) == TextInk(foreground: 0x2e2e2e, background: 0xe5e5e5))
        #expect(
            ink(TextStyle(foreground: .palette(1), background: .palette(4), inverse: true))
                == TextInk(foreground: 0x81a2be, background: 0xcc6666))
        let marked = TextStyle(background: .rgb(0x373737))
        #expect(ink(marked).background == 0x373737)
        #expect(ink(marked, absorbing: 0x373737).background == nil)
    }

    /// White on the green that marks a changed word is what the Mac has. For
    /// those who ask for more, it is dark.
    @Test func aMarkedWordKeepsItsLook() {
        let marked = TextStyle(background: .rgb(0x38a660))
        func ink(_ contrast: Double) -> UInt32 {
            marked.ink(on: 0x225c2b, plain: 0xe5e5e5, contrast: contrast).foreground
        }
        #expect(ink(4.5) > 0xe5e5e5)
        #expect(ink(7) < 0x404040)
    }

    @Test func the256AreXterms() {
        #expect(TerminalPalette.color(0) == 0x1d1f21)
        #expect(TerminalPalette.color(15) == 0xeaeaea)
        #expect(TerminalPalette.color(16) == 0x000000)
        #expect(TerminalPalette.color(153) == 0xafd7ff)
        #expect(TerminalPalette.color(231) == 0xffffff)
        #expect(TerminalPalette.color(232) == 0x080808)
        #expect(TerminalPalette.color(255) == 0xeeeeee)
    }

    /// Every colour an agent may choose can be read on all that the app
    /// draws behind it, and one that could be already is left alone.
    @Test(arguments: [4.5, 7.0]) func everyColorReads(contrast: Double) {
        typealias P = TempestPalette
        let grounds = [P.base, P.surface0, P.markedFill, P.addedFill, P.removedFill].map(\.dark)
        for ground in grounds + [0x225c2b, 0xb5bd68, 0x808080] {
            // Grey in the middle has less than 7 to give either way.
            let most = max(
                PaletteColor.contrast(0xffffff, ground), PaletteColor.contrast(0, ground))
            for index in UInt8.min...UInt8.max {
                for dim in [false, true] {
                    let style = TextStyle(foreground: .palette(index), dim: dim)
                    let ink = style.ink(on: ground, plain: P.text.dark, contrast: contrast)
                    #expect(
                        PaletteColor.contrast(ink.foreground, ground) >= min(contrast, most) - 0.01)
                    let chosen = TerminalPalette.color(index)
                    if !dim, PaletteColor.contrast(chosen, ground) >= contrast {
                        #expect(ink.foreground == chosen)
                    }
                }
            }
        }
    }

    // MARK: Glyphs

    /// `text` with the edits made, the phone drawing no private character
    /// but Apple's.
    private func settled(_ text: String, inColumns: Bool = false) -> String {
        var units = Array(text.utf16)
        let edits = ScreenGlyphs.edits(of: text, inColumns: inColumns) { $0 == "\u{F8FF}" }
        for edit in edits.reversed() {
            units.replaceSubrange(
                edit.start..<edit.start + edit.length, with: Array(edit.text.utf16))
        }
        return String(decoding: units, as: UTF16.self)
    }

    @Test func iconsThePhoneHasNotAreLeftOut() {
        #expect(settled("main \u{F01C2} +1/−1") == "main +1/−1")
        #expect(settled("\u{E0A0} main") == "main")
        #expect(settled("\u{E0A0} \u{F01C2} main") == "main")
        #expect(settled("main \u{F01C2}") == "main ")
        #expect(settled("a\u{E0B0} b") == "a b")
        #expect(settled("a\u{E0B0}b") == "ab")
        #expect(settled("\u{F8FF} Mac") == "\u{F8FF} Mac")
        // In columns, what comes after stays where it is.
        #expect(settled("main \u{F01C2} +1", inColumns: true) == "main   +1")
    }

    @Test func symbolsAreGlyphsAndEmojiAreEmoji() {
        #expect(settled("⏺ ok ✔") == "⏺\u{FE0E} ok ✔\u{FE0E}")
        #expect(settled("❤️ 📁 👩‍👩‍👧 1 # é") == "❤️ 📁 👩‍👩‍👧 1 # é")
        #expect(settled("▶\u{FE0E}") == "▶\u{FE0E}")
        #expect(settled("") == "")
    }
}
