import Testing

@testable import TempestKit

/// An agent's screen put back together from the terminal's lines.
struct ScreenReadingTests {
    private func read(_ text: String, columns: Int = 60) -> [ScreenPiece] {
        var reader = ScreenReader(columns: columns)
        return reader.read(text)
    }

    private func kinds(_ text: String, columns: Int = 60) -> [ScreenPiece.Kind] {
        read(text, columns: columns).map(\.kind).filter { $0 != .blank }
    }

    @Test func aSentenceBrokenByTheTerminalIsWhole() {
        let pieces = read(
            """
            ⏺ The settings screen uses the palette now, so it follows
              the system. The preview keeps its own background, since
              only Xcode draws it.

              One more thing.
            """)
        #expect(pieces.map(\.kind) == [.says, .blank, .says])
        #expect(pieces[0].marker == "⏺")
        #expect(
            pieces[0].text
                == "The settings screen uses the palette now, so it follows the system. The preview keeps its own background, since only Xcode draws it."
        )
        #expect(pieces[2].text == "One more thing.")
    }

    @Test func aLineTheProgramEndedStaysEnded() {
        let pieces = read(
            """
            ⏺ First.
              Second.
            """)
        #expect(pieces.map(\.text) == ["First.", "Second."])
    }

    @Test func listsKeepTheirItems() {
        let pieces = read(
            """
            ⏺ What is left:

              1. Open an agent, go back, then open a different one, and
                 both should load.
              2. Fold the phone.
              - Not numbered
            """)
        #expect(pieces.map(\.marker) == ["⏺", "", "1.", "2.", "-"])
        #expect(
            pieces[2].text
                == "Open an agent, go back, then open a different one, and both should load.")
        #expect(pieces[3].text == "Fold the phone.")
        #expect(pieces.allSatisfy { $0.kind == .says || $0.kind == .blank })
    }

    @Test func whatTheUserSaidIsOnePiece() {
        let pieces = read(
            """
            ❯ Make the settings screen follow the dark mode that the
              system has.

              And tidy up.

            ⏺ Sure.
            """)
        #expect(pieces.map(\.kind) == [.asked, .blank, .says])
        #expect(
            pieces[0].text
                == "Make the settings screen follow the dark mode that the system has.\u{2028}\u{2028}And tidy up."
        )
    }

    @Test func toolsAndWhatCameOfThem() {
        let pieces = read(
            """
            ⏺ Update(Sources/SettingsView.swift)
              ⎿  Added 1 line, removed 1 line
                  41 -  .background(.white)
                  41 +  .background(Palette.base)
                  42    .padding()

            ⏺ linear - Get issue (MCP)(id: "A-1")
              ⎿  Done
            """)
        #expect(
            pieces.map(\.kind) == [
                .tool(name: 6), .result, .removed, .added, .unchanged, .blank, .tool(name: 24),
                .result,
            ])
        #expect(pieces[0].text == "Update(Sources/SettingsView.swift)")
        #expect(pieces[1].text == "Added 1 line, removed 1 line")
        #expect(pieces[6].text.prefix(24) == "linear - Get issue (MCP)")
    }

    @Test func aLongCommandStaysWithItsTool() {
        let pieces = read(
            """
            ⏺ Bash(cd ios &&
                  swift test)
              ⎿  ok
            """)
        #expect(pieces.map(\.kind) == [.tool(name: 4), .result])
        #expect(pieces[0].text == "Bash(cd ios &&\u{2028}swift test)")
    }

    @Test func codexSpeaksWithADot() {
        #expect(
            kinds(
                """
                › Run the tests

                • I'll run them now.

                • Ran swift test
                  └ 176 tests passed
                """) == [.asked, .says, .tool(name: 3), .result])
    }

    @Test func aPromptAndItsAnswers() {
        let pieces = read(
            """
            ────────────────────────────────────────────────────────────
             Bash command

               swift test

             Do you want to proceed?
             ❯ 1. Yes
               2. Yes, and don't ask again
               3. No

             Esc to cancel · Tab to amend
            """
        ).filter { $0.kind != .blank }
        #expect(
            pieces.map(\.kind) == [
                .rule, .says, .plain, .says, .choice(marked: true), .choice(marked: false),
                .choice(marked: false), .quiet,
            ])
        #expect(pieces[4].text == "1. Yes")
        #expect(pieces[6].text == "3. No")
    }

    @Test func theBoxToTypeInAndWhatIsUnderIt() {
        #expect(
            kinds(
                """
                ✳ Tinkering… (1m 54s · ↓ 11.9k tokens)

                ────────────────────────────────────────────────────────────
                ❯ half a thought
                ────────────────────────────────────────────────────────────
                  ~/code/weather-app  main
                  ⏵⏵ auto mode on (shift+tab to cycle)
                """) == [.working, .rule, .input, .rule, .quiet, .quiet])
        #expect(kinds("✻ Cooked for 6s · done 11:01 PM") == [.quiet])
        #expect(kinds("⏺ Good.\n\n  Ran 6 shell commands") == [.says, .quiet])
    }

    @Test func tablesAndCodeKeepTheirColumns() {
        let table = """
              ┌──────┬───────┐
              │ File │ Lines │
              └──────┴───────┘
            """
        #expect(kinds("⏺ Here:\n\n" + table) == [.says, .plain, .plain, .plain])
        #expect(read(table).map(\.raw).joined(separator: "\n") == table)
        #expect(kinds("⏺ Run:\n\n  swift test --filter Reading") == [.says, .plain])
        #expect(kinds("⏺ So:\n\n  let a = 1;\n  let b = a;") == [.says, .plain, .plain])
        #expect(kinds("  Name        Size\n  a.txt       12") == [.plain, .plain])
    }

    /// What is drawn is what the Mac shows: no word may go missing.
    @Test func nothingIsLeftOut() {
        let text = """
            ❯ Fix it

              please
            ⏺ Bash(ls &&
                 pwd)
              ⎿  a.txt
                 b.txt
                 … +12 lines (ctrl+o to expand)
            ⏺ Done, and the rest of this sentence is long enough to go
              over the edge.
            ── a title ──────────────
             ❯ 1. Yes
               2. No, and tell it
                  what to do
            ✻ Baked for 2s
            something else entirely
            """
        let pieces = read(text)
        #expect(pieces.map(\.raw).joined(separator: "\n") == text)
        func words(_ text: String) -> [Substring] {
            text.split { $0 == " " || $0 == "\n" || $0 == "\u{2028}" }
        }
        #expect(
            words(pieces.map { $0.marker + " " + $0.text }.joined(separator: " ")) == words(text))
    }

    @Test func codeMayBeginRightAfterADiffsSign() {
        #expect(
            kinds(
                """
                ⏺ Update(a.md)
                  ⎿  Added 1 line, removed 1 line
                      12  # Title
                      13 -Old
                      13 +New
                """) == [.tool(name: 6), .result, .unchanged, .removed, .added])
        #expect(
            kinds(
                """
                ⏺ Bash(ls -s)
                  ⎿  total 16
                     8 -rw-r--r--  1 demo  staff  12 a.txt
                """) == [.tool(name: 4), .result, .result])
    }

    /// The history is read once, and the screen again and again after it.
    @Test func theScreenGoesOnWhereTheHistoryStops() {
        var reader = ScreenReader(columns: 60)
        _ = reader.read("⏺ Bash(ls)\n  ⎿  a.txt")
        var again = reader
        #expect(reader.read("     b.txt").map(\.kind) == [.result])
        #expect(again.read("     b.txt").map(\.kind) == [.result])
    }

    @Test func namesOfThingsInASentence() {
        let piece = ScreenPiece(
            kind: .says, marker: "",
            text:
                "I changed App/Theme.swift, \"PLAN.md\" and ~/bin (see run_all and draw()), e.g. on iOS 26.4 and/or macOS with --strict.",
            indent: 0, raw: "")
        #expect(
            piece.names.map { String(piece.text[$0]) } == [
                "App/Theme.swift", "PLAN.md", "~/bin", "run_all", "draw()", "--strict",
            ])
    }
}
