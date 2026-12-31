import Testing

@testable import TempestKit

/// What the app writes on what, in both themes: enough contrast to read.
struct PaletteTests {
    typealias P = TempestPalette

    @Test func contrastIsWCAGs() {
        #expect(PaletteColor.contrast(0x000000, 0xffffff) == 21)
        #expect(PaletteColor.contrast(0xffffff, 0xffffff) == 1)
        #expect(abs(PaletteColor.contrast(0x777777, 0xffffff) - 4.48) < 0.01)
    }

    @Test func textReadsOnEverythingItIsDrawnOn() {
        for ground in [P.base, P.mantle, P.crust, P.surface0] {
            for ink in [P.text, P.subtext, P.link] {
                #expect(PaletteColor.contrast(ink.dark, ground.dark) >= 4.5)
                #expect(PaletteColor.contrast(ink.light, ground.light) >= 4.5)
            }
        }
        #expect(PaletteColor.contrast(P.onBlue.dark, P.blue.dark) >= 4.5)
        #expect(PaletteColor.contrast(P.onBlue.light, P.blue.light) >= 4.5)
    }

    @Test func whatAnAgentWroteReadsOnItsTint() {
        for (ink, ground) in [
            (P.text, P.addedFill), (P.text, P.removedFill), (P.text, P.markedFill),
            (P.subtext1, P.addedFill), (P.subtext1, P.removedFill), (P.link, P.markedFill),
            (P.added, P.addedFill), (P.removed, P.removedFill), (P.added, P.base),
            (P.removed, P.base),
        ] {
            #expect(PaletteColor.contrast(ink.dark, ground.dark) >= 4.5)
            #expect(PaletteColor.contrast(ink.light, ground.light) >= 4.5)
        }
    }

    @Test func theDotsThatMatterStandOut() {
        // Symbols want 3. The grey dot of an idle agent is quieter on
        // purpose, and its row says "Idle".
        for ground in [P.base, P.mantle] {
            for dot in [P.red, P.blue] {
                #expect(PaletteColor.contrast(dot.dark, ground.dark) >= 3)
                #expect(PaletteColor.contrast(dot.light, ground.light) >= 3)
            }
        }
    }
}
