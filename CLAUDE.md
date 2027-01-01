# Tempest Mobile

The phone apps for Tempest (`~/code/tempest3`): iOS first, as a native SwiftUI
app; Android later, in `android/`. The phone is a companion for the agents
running on a Mac, and talks only to `tempest-companion`, a daemon that ships
inside Tempest. `PLAN.md` is the plan and its decisions. Read it before
starting work, and at the end of a session tick the session there and write
down any decision it made.

## Layout

- `ios/project.yml`: the XcodeGen spec. The `.xcodeproj` is generated from it
  and not committed; change the spec, never the project.
- `ios/App/`: the SwiftUI app target (screens, navigation, app lifecycle).
  `Theme.swift` has every colour and the shared pieces of layout (use them,
  not system colours), `ScreenDrawing.swift` an agent's text, `Start/` the
  form for a new agent or worktree and the cards under the list, `Lock/` the app lock's window, and
  `HardwareKeyboard.swift` and `AppCommands.swift` the keyboard and the ⌘
  shortcuts.
  Bundle id `net.gotempest.Mobile`, "Tempest" on the home screen, iOS 26,
  team `24P9P34MKT`. Extensions use ids under the app's
  (`net.gotempest.Mobile.NotificationService`).
- `ios/Art/AppIcon.svg`: the app icon's source. How to make the PNG in
  `App/Assets.xcassets` from it is at its top.
- `ios/Packages/TempestKit/`: a Swift package with no UI: the API client,
  models, pairing, keys. It builds for macOS too, so `swift test` runs
  without a Simulator.
  - `Contract/`: the companion API's schema (`v1.json`) and fixtures
    (`fixtures/`), vendored from tempest3 at a pinned commit; its README
    names the commit and Tempest version. Tests read it from the source
    tree.
  - `Sources/TempestKit/`: `Contract/` (the API's Codable types),
    `Keys/` (the phone's keys and the Keychain), `Client/`
    (`CompanionClient`, pinning, pairing, Bonjour), `List/` (the agent
    list's model), `Agent/` (the agent screen's model: reading,
    answering, seen, and the words for each refusal; for drawing only,
    `ScreenReader` puts a terminal's lines back into paragraphs,
    `ScreenLooks` finds the agent's colours for them, and `ScreenGlyphs`
    is what a text view would draw wrongly), `Terminal/`
    (a live terminal's model: the stream's frames, the size, who may
    type, the Ctrl latch, paste, a hardware keyboard's keys, and the
    words for each refusal), `Start/` (starting agents and worktrees:
    `StartModel` has the form, what is under way and the never-twice
    rules, `StartNotice` the words for how one ended, `StartStore` what is
    kept on the phone), `Navigation/` (`Navigator`: what is open;
    `open(agent:on:live:)` opens an agent from anywhere and
    `reveal(worktree:on:)` shows a worktree in the list), `Look/` (the
    desktop's palettes) and `Lock/` (when the app lock asks). The
    stream's socket is `Client/TerminalStream.swift`.
- `.swift-format`: formatting rules for all Swift here.
- `.github/workflows/ci.yml`: builds the app for the Simulator and runs
  `swift test` on a macOS runner.

Swift 6 with strict concurrency, SwiftUI and Observation. The API client is
an actor; views read `@Observable` models on the main actor. Apple
frameworks only, plus SwiftTerm (pinned to an exact version in
`project.yml`) for live terminals. Adding another dependency is a decision
for the user.

## Commands

The `Justfile` wraps these for everyday use (`just` lists its recipes):
`just check`, `just sim`, `just phone`, `just xcode`. Keep it in step when a
command here changes.

```sh
cd ios && xcodegen generate                       # after any change to project.yml or new files
xcodebuild -project ios/Tempest.xcodeproj -scheme Tempest \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData \
  -skipPackagePluginValidation -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build
(cd ios/Packages/TempestKit && swift test)
xcrun swift-format format --in-place --recursive ios
xcrun swift-format lint --strict --recursive ios
```

### Updating the vendored contract

Like upgrading a dependency, and only on purpose:

1. Pick a tempest3 commit (a release, or the commit a daemon session
   merged). Copy `crates/tempest-companion/schema/v1.json` and every file
   in `schema/fixtures/` from that commit (`git -C ../tempest3 show
   <commit>:<path>`) over `Contract/`, deleting fixtures it no longer has.
2. Record the commit, the Tempest version (tempest3's `Cargo.toml`) and
   the date in `Contract/README.md`.
3. `swift test`. A new fixture name must be mapped in
   `ContractTests.decode`, and a new schema definition listed in
   `everySchemaDefinitionHasAType`, with a Swift type that keeps rule 2.
4. Commit the contract update on its own.

### Integration tests

The third level runs against a real daemon and is skipped without one:

```sh
(cd ../tempest3 && cargo build -p tempest-companion)
(cd ios/Packages/TempestKit && \
  TEMPEST_COMPANION_BIN=$PWD/../../../../tempest3/target/debug/tempest-companion swift test)
```

It needs `hc` on `PATH`, and starts its own hc session and daemon on a
free loopback port under `/tmp/tkq-*`, stopping both afterwards. It never
touches the `tempest` or `tempest3-dev` sessions or ports 7419 and 7420.

Package versions are pinned in
`ios/Tempest.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
the one file inside the generated project that is committed (`xcodegen
generate` leaves it alone). CI builds with `-disableAutomaticPackageResolution`
and fails if the file changes. To change a version, edit `project.yml`,
regenerate, run `xcodebuild -resolvePackageDependencies -project
ios/Tempest.xcodeproj`, and commit the new `Package.resolved` with it.

`-skipPackagePluginValidation` is there because SwiftTerm runs a build-tool
plugin (`SwiftTermBuildInfoPlugin`: it runs `git` on SwiftTerm's own checkout
to stamp its version, and generates a terminfo table). Xcode asks to trust a
plugin once; `xcodebuild` cannot ask. When SwiftTerm is upgraded, read the
plugin again before building it.

### Running in the Simulator and taking a screenshot

```sh
xcrun simctl list devices available               # an iOS 27.2 "iPhone 18 Pro" comes with Xcode 27.2
xcrun simctl bootstatus "iPhone 18 Pro" -b          # boots it and waits until it is ready
xcrun simctl install "iPhone 18 Pro" build/DerivedData/Build/Products/Debug-iphonesimulator/Tempest.app
xcrun simctl launch "iPhone 18 Pro" net.gotempest.Mobile
xcrun simctl io "iPhone 18 Pro" screenshot /path/to/shot.png
xcrun simctl shutdown "iPhone 18 Pro"
```

If `xcrun simctl` hangs, it is Xcode asking for an administrator password
to update CoreSimulator (`xcodebuild -runFirstLaunch`). The installed one
still works:
`/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl`.

If no iOS Simulator runtime is installed, `xcodebuild -downloadPlatform iOS`
fetches one (about 8 GB).

The build above has signing off, so the app has no Keychain access in the
Simulator (`-34018`). To run it there, build it signed ad hoc instead:
`CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` in place of
`CODE_SIGNING_ALLOWED=NO` (and a separate `-derivedDataPath`).

The Simulator has no camera. Debug builds take launch arguments instead:
`-TempestPairingCode '<the QR code's JSON>'` pairs as if it were scanned,
`-TempestOpenPairing YES` opens the scanner, `-TempestOpenMac YES` shows
the first paired Mac, `-TempestScrollTo <repository or host>` scrolls
the list there, `-TempestOpenAgent <label or id>` opens that agent's
screen, `-TempestOpenAgentID <id>` opens it the way a notification would,
`-TempestDebugDraft <text>` leaves that half written, and
`-TempestDebugSend <text | key:name>` sends that once the
screen has been read, for screenshots. `-TempestHardwareKeyboard YES|NO`
says whether there is a hardware keyboard (the Simulator usually claims
one), and `-AppLock YES` turns the lock on for that launch. For a live terminal (a shell
opens as one; `-TempestOpenLive YES` opens an agent's):
`-TempestTerminalKeyboard YES` brings the keyboard up,
`-TempestDebugSend <text>` types it (`\r` is Enter; `ctrl` holds Ctrl;
`paste:<text>` pastes, `\n` a line break), and `-TempestMeasureEcho
<count>` times that many keys to their echoes in a shell at its prompt
and prints `TempestEcho: …` (the same as More → Measure key to echo). For starting work:
`-TempestOpenStart agent|worktree` opens the form, with
`-TempestStartIn <worktree or repository>`, `-TempestStartName <name>` and
`-TempestStartPrompt <text>` filled in; `-TempestStartNow YES` taps Start,
`-TempestStartPage worktree|repository|agent|model` opens that list,
`-TempestStartEnd YES` scrolls to the end, and `-TempestNoKeyboard YES`
leaves the keyboard down. Pair only with a scratch daemon (as the
integration tests run one), never the real `tempest` session.

An iPhone Duo Simulator needs the runtime made for it (`xcrun simctl list
runtimes`) and starts folded. `simctl` cannot unfold it, and XCUITest's
`XCUIDevice.hinge` is refused. To see the app at the unfolded size, and
change it while it runs, use a resizable session:

```sh
xcrun devicectl device appResize start -d <udid> --preferred-size 669x951  # until Ctrl-C
xcrun devicectl device appResize set -d <udid> --preferred-size 466x678    # the folded size
xcrun simctl io <udid> screenshot --display=resizable /path/to/shot.png
```

The device does not need the Simulator app open to take a screenshot. Put
screenshots in the session's scratch directory, not the repository. Like
tempest3's website, anything published (App Store screenshots) comes from a
demo setup, never real agents or repositories.

## Rules

1. **The app knows only the companion API.** Never herdr-core, `tempest.*`
   labels or the `tempest` command line. Working out status from labels
   stays on the Mac.
2. **The API's stability rules** (PLAN.md section 3):
   - Everything is under `/v1`, and within a version the API only grows. A
     change that removes, renames or narrows something is `/v2`, and the
     daemon serves `/v1` beside it for twelve months.
   - The app is tolerant: it ignores unknown fields and event kinds, and
     every enum has an `unknown` case that is drawn sensibly (an unknown
     status is a grey dot, never a crash).
   - The app shows or hides what it can do from `hello`'s feature list,
     never by comparing version numbers.
   - The schema and fixtures in `Contract/` are vendored at a pinned Tempest
     version, and every fixture decodes in `swift test`. Updating them is a
     deliberate step, like upgrading a dependency.
3. **The daemon is tempest3's one exception, and it stays narrow.** tempest3
   has no server and no socket of its own; the companion daemon (and the push
   relay, if it is ever built) are the only exception. A change that seems to need
   another port, socket or resident process on the Mac is a reason to stop
   and ask the user, not to extend the exception.
4. **Never edit tempest3's `PLAN.md` or `AI_DOCS/`** without first writing an
   argued proposal and getting the user's approval.
5. **Sessions that touch both repositories** change the daemon and its schema
   first, then the app, and commit to each separately. A tempest3 commit
   follows tempest3's own rules (its CLAUDE.md, CHANGELOG.md, and PORTING.md
   where relevant).
6. **Tests at three levels**: fixture decoding with no network; the client
   against an in-process fake of the API; integration against a real
   `tempest-companion` from `../tempest3` (`TEMPEST_COMPANION_BIN`) on a
   scratch hc session, skipped when it is missing.
