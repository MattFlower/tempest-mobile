# Tempest Mobile: plan

Phone apps for Tempest (`~/code/tempest3`). iOS first, as a native SwiftUI
app; Android later, in `android/` beside it. The phone talks to a small
companion daemon that ships with Tempest. This file is the plan and its
decisions. Each numbered session below is meant to be one Claude Code
session: it says which repository it works in, what to read first, what to
build, and what "done" means.

## 1. What the app is for

Tempest 3 dropped tempest2's Remote Control server, web dashboard and
remote terminal hub, and said an iOS app would replace them (tempest3
PLAN.md, decision 6). That fixes the scope. The phone is a **companion** for
the agents running on your Mac. It is not a second Tempest:

- See every agent on your Macs, grouped by worktree, with the same
  status Tempest's sidebar shows (working, needs you, finished/unseen).
- Open one and read what it said. Answer it: type a reply, approve or
  refuse a prompt (Enter, Esc, arrows), interrupt it.
- Watch a terminal or agent live, and type into it.
- Start an agent, or a new worktree with an agent and a prompt.
- Hear about it when an agent needs you.

Out of scope for v1: editing files, Git/Jujutsu views, Code Review, the
browser, language servers, the history browser (section 6).

## 2. Architecture

```
 iPhone app ──HTTPS + WebSocket, /v1──▶ tempest-companion ──▶ herdr-core (hc)
 (updates slowly)  the phone's contract  (ships with Tempest)   source of truth
                                              │
                                              └── tempest-control, tempest-core
                                                  (launch, send, worktrees, attention)
```

**Decision: a companion daemon, `tempest-companion`, is the phone's only
way in.** herdr-core stays the source of truth, as it is for the app, the
`tempest` command line and `tempest-hook`. The daemon is a fourth client of
it, beside those three.

**Why a daemon rather than talking to herdr-core directly.** The phone app
is released through the App Store and updated rarely. Tempest and
herdr-core change every week, and herdr-core's API is marked preview. The
daemon ships inside Tempest and changes with it, so the phone only ever
depends on one contract, the companion API, which Tempest owns and keeps
stable (section 3). Labels, status rules, herdr-core's protocol
generations, and how worktrees and agents are started can all change on
the Mac without a phone release.

**Why not a server inside the app.** The phone must work while Tempest is
closed, updating or crashed. That is when the agents keep running in
herdr-core, and when the phone is most useful.

**The daemon is an exception to tempest3's rules, and it has to earn it.**
tempest3 says there is no server and no socket of its own (PLAN.md,
Phase 4; `AI_DOCS/terminals-and-agents.md`). The daemon is a separate
process, so it does not break the letter of that rule, but it does break
its intent: Tempest would listen on the network. That friction is
deliberate, and exceptions should be few. So:

- Nothing in tempest3's PLAN.md or AI_DOCS changes until session 2 has
  argued the case and the user has approved it.
- Session 2 argues *against* the daemon first. It shows why ssh to
  `hc connect`, with the phone's key tied to a forced command, is not
  enough. Only then does it propose the exception, and it proposes it as
  narrowly as possible.
- Once approved, the exception covers the companion daemon and the push
  relay (section 6), and nothing else. A later feature that seems to need
  a port, a socket or a resident process on the Mac is refused by default.
  It gets its own argued case, and it never gets folded into this one.

### The daemon (in tempest3)

- **Crate** `crates/tempest-companion`, binary `tempest-companion`, bundled
  in `Tempest.app/Contents/MacOS` beside `tempest` and `tempest-hook`,
  signed with them (`scripts/bundle.sh`). Session 11 moves it into a small
  app of its own inside the bundle. No GPUI dependency (tempest3
  rule 3).
- **Reuses the logic crates.** It calls `tempest-hc`, `tempest-control`
  (launch, send, reply, read, worktree create) and `tempest-core`
  (attention, hosts) as libraries, never by running the CLI. It follows
  tempest3's external contracts (rule 4): the same hc session, labels and
  config directory as the build it ships with.
- **Lifecycle.** It is off by default. Settings → Phone turns it on, and
  Tempest then registers it as a LaunchAgent with `SMAppService`
  (macOS 13+; the plist lives in `Contents/Library/LaunchAgents`). launchd
  keeps it running whether Tempest is open or not, and restarts it if it
  crashes. Turning it off unregisters it. Because the binary lives in the
  bundle, an update to Tempest updates the daemon. Tempest restarts it
  after an update.
- **Stack.** tokio + hyper/axum + rustls (tokio, hyper and rustls are
  already in tempest3's Cargo.lock). `tempest-hc` is blocking, so calls to
  it run on blocking threads, and one thread follows herdr-core's
  `events.subscribe` and fans changes out to phones.
- **Network.** It listens on the interfaces chosen in Settings (local
  network, Tailscale), on a fixed default port that can be changed, and
  advertises `_tempest._tcp` over Bonjour. Getting to the Mac from outside
  the house is left to the network the user already has (Tailscale, a
  VPN). The daemon never asks for a port to be opened to the internet, and
  Settings warns against doing so.
- **Security.**
  - TLS with a self-signed certificate made on first run. The phone pins
    the certificate's fingerprint, which it gets from the pairing QR code.
  - Pairing: Settings → Phone shows a QR code with the addresses, the
    port, the certificate fingerprint and a one-time code that expires
    after five minutes.
  - The phone makes a P-256 key in its Secure Enclave and sends the
    public key, its name and the code to `POST /v1/pair`.
  - After pairing, each connection signs a challenge with that key. The
    key never leaves the phone.
  - Settings lists paired phones with the time each was last seen, and
    removes any of them. Pairing attempts are rate-limited.
  - The phone can do only what the API offers. It never gets a shell.
- **Logs** go to the config directory, beside `perf/backend.jsonl`.

### The app (in this repository)

- Swift 6 with strict concurrency, SwiftUI and Observation. The API
  client is an actor; views read `@Observable` models on the main actor.
- Apple frameworks plus one library, [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
  (MIT), for live terminals:
  - `URLSession` and `URLSessionWebSocketTask`, with a delegate that pins
    the certificate.
  - `NWBrowser` for Bonjour.
  - VisionKit's `DataScannerViewController` for the QR code.
  - Security for the Secure Enclave key and the Keychain.
  - `NWPathMonitor`, UserNotifications and CloudKit. ActivityKit only if
    the relay is built (section 6).
- The app knows nothing about herdr-core, labels or the `tempest` command
  line. It knows the companion API.

### Android later

The same API, from Kotlin (OkHttp WebSockets, Android Keystore keys,
Jetpack Compose). The contract (section 3) is what both apps are built
from, so the Android app needs no shared code with iOS.

## 3. The companion API and how it stays stable

This is the point of the daemon, so it gets rules of its own.

1. **Versioned paths.** Everything is under `/v1`. Within a version, the
   API only grows: new endpoints, new optional fields, new event kinds,
   new enum values. Nothing is removed, renamed or made to mean something
   else.
2. **Clients are tolerant.** The apps ignore unknown fields and unknown
   event kinds, and every enum has an `unknown` case that is drawn
   sensibly (an unknown status is a grey dot, not a crash).
3. **Features, not versions.** `GET /v1/hello` returns the daemon's
   version, the API versions it serves, and a list of features
   (`terminal-stream`, `launch-worktree`, `push`, …). The app shows or
   hides what it can do from the features, never by comparing version
   numbers.
4. **Breaking means `/v2`.** The daemon keeps serving `/v1` beside it for
   at least twelve months after `/v2` ships. If the phone's newest version
   is one the daemon no longer serves, both sides say so plainly: the app
   says "update the app", and Settings → Phone says the phone is too old.
5. **The schema is checked in and enforced.**
   - The daemon's request and response types generate a JSON Schema with
     `schemars` (already in tempest3's lockfile):
     `crates/tempest-companion/schema/v1.json`.
   - A growth-only test in tempest3 compares it with the schema of the
     last released Tempest and fails on any removal or narrowing. herdr-core
     uses the same approach.
6. **Recorded fixtures.**
   - tempest3's tests record real responses and events from a daemon
     running on a scratch hc, into `schema/fixtures/`.
   - This repository vendors the schema and fixtures at a pinned Tempest
     version (`ios/Packages/TempestKit/Contract/`). Its tests decode every
     fixture.
   - Updating the vendored copy is a deliberate step, like upgrading a
     dependency.
7. **Phone-shaped, not herdr-shaped.** The API speaks in worktrees,
   agents, terminals and their status (`working`, `needsInput`,
   `finishedUnseen`, `idle`, `exited`). Working that status out from
   labels and `attention.rs` stays on the Mac. Live terminals are the one
   place raw bytes cross. They are VT output, which is stable on its own.

The shape, to be settled in session 2:

- Requests and replies are JSON over HTTPS: `hello`, `pair`, the
  worktree and agent lists, `read`, `send`, `keys`, `interrupt`,
  `launch`, and `worktree create`.
- `GET /v1/events` is a WebSocket: a snapshot of everything, then
  changes in order, a heartbeat, and a fresh snapshot after a gap. Each
  connection can resume from the last event it saw.
- `GET /v1/terminals/{id}/stream` is a WebSocket for one live terminal:
  output to the phone, keys from it. It never resizes the terminal the
  desktop is showing.

## 4. Layout and tooling

```
tempest-mobile/
  PLAN.md               this file
  CLAUDE.md             rules and commands for sessions in this repo (session 1)
  ios/
    project.yml         XcodeGen spec; the .xcodeproj is generated and not committed
    App/                the SwiftUI app target: screens, navigation, app lifecycle
    Packages/TempestKit/  Swift package, no UI: API client, models, pairing, keys
      Contract/         vendored schema and fixtures from tempest3, at a pinned version
      Tests/
  android/              later
```

- **Deployment target: iOS 26** (decided).
- **XcodeGen**, so the project is a short text file Claude can read and
  change, and diffs stay reviewable. Build and test from the command line
  (`xcodebuild`, `xcrun simctl`), so a session can run the app in the
  Simulator and take a screenshot.
- **Tests at three levels.**
  - Fixture decoding, with no network.
  - The client against a small in-process fake of the API, for error and
    reconnect paths.
  - Integration against a real `tempest-companion` built from
    `../tempest3` (`TEMPEST_COMPANION_BIN`) on a scratch hc session. These
    are skipped when it's missing, as tempest3's `tempest-hc` tests are
    without `hc`.
- **Signing**: the same team as Tempest (`24P9P34MKT`). Bundle id
  `net.gotempest.Mobile` (decided), from the domain Tempest owns. The
  desktop app's `com.tempest.app` is not a domain we own, so the phone does
  not copy it. Extensions use ids under it
  (`net.gotempest.Mobile.NotificationService`). The name on the home
  screen is "Tempest".
- **Sessions that touch both repositories** add to the daemon and its
  schema first, then to the app, and commit to each separately. A
  tempest3 commit follows tempest3's own rules (its CLAUDE.md,
  CHANGELOG.md, and PORTING.md where relevant).

## 5. Sessions

Each session ends with the builds green, tests passing, and this file
updated: tick the session and write down any decision it made.

### Phase A: foundations

#### Session 1: Scaffold the app [tempest-mobile] — done 2026-12-02

Read: this file; tempest3 `CLAUDE.md`.

- `ios/project.yml`, the app target, the `TempestKit` package, an empty
  first screen that runs in the Simulator. Add SwiftTerm and pin it.
- `CLAUDE.md` for this repo: layout, the build, test and Simulator
  commands, how to take a Simulator screenshot, the API rules of
  section 3, and the exception rule of section 2. Sessions here never edit
  tempest3's PLAN.md or AI_DOCS without an argued proposal and the user's
  approval. A change that seems to need a new port, socket or process on
  the Mac is a reason to stop and ask, not to extend the exception.
- swift-format config; a GitHub Actions workflow on a macOS runner that
  builds and runs `swift test`.
- iOS 26, `net.gotempest.Mobile`.

Done: `xcodebuild` builds, the app shows in the Simulator, CI passes.

Decisions made in session 1:
- SwiftTerm is pinned to exactly 1.99.5 (`exactVersion` in `project.yml`),
  the latest release on 2026-12-02. Every release since 1.13 runs a
  build-tool plugin (`SwiftTermBuildInfoPlugin`: `git` on SwiftTerm's own
  checkout for a version stamp, plus a generated terminfo table). It was
  read and found harmless, and the user approved building with
  `-skipPackagePluginValidation`, locally and in CI. Read the plugin again
  on each SwiftTerm upgrade.
- Every package version, SwiftTerm's own dependencies included, is pinned
  by the committed `Package.resolved` inside `ios/Tempest.xcodeproj` (the
  only committed file there; `xcodegen generate` keeps it). CI builds with
  `-disableAutomaticPackageResolution` and fails if the file changes.
- Swift 6 language mode with complete strict concurrency, in the app and
  in TempestKit.
- TempestKit also declares macOS 26, so `swift test` runs on the Mac and in
  CI without a Simulator.
- swift-format: 4-space indents, 100 columns, `lint --strict` in CI.
- CI runs on GitHub's `macos-26` runner: lint, `swift test`, then a
  Simulator build with signing off. The repository is
  `github.com/MattFlower/tempest-mobile`; its first CI run passed
  (run 46984542473).

#### Session 2: The contract and the daemon's skeleton [tempest3] — done 2026-12-02

Read: tempest3 `PLAN.md` (decision 6, Phase 4), `AI_DOCS/terminals-and-agents.md`,
`crates/tempest-control/src/service.rs`, `crates/tempest-core/src/attention.rs`.

This session starts with an argument, and no code until the user has
answered it.

- **Argue against the exception first.** Write
  `docs/companion-exception.md` in tempest3. It has three parts:
  - The rule as tempest3 states it, and why it is there.
  - The strongest case for doing without the daemon: ssh to
    `hc connect --session …` with the phone's key tied to a forced
    command in `authorized_keys`, plus a vendored copy of herdr-core's
    schema. Say what that costs in practice, especially when herdr-core's
    API changes under a phone that hasn't updated.
  - Only if that case fails: the narrowest exception that works. What it
    covers (the companion daemon and the push relay), what it never
    covers, and its limits. It is off by default, it is a separate
    process, it offers only the companion API, and it never offers a
    shell or arbitrary commands.
- **Stop and ask the user to approve the proposal.** If they decline,
  return to the ssh design (appendix A) and rewrite sessions 2–5 here.
- Once it is approved, make the smallest edit to tempest3's PLAN.md that
  records it: decision 6, a pointer to `docs/companion-exception.md`, and
  the Phase 4 rule saying where the one exception lies. Add the daemon to
  the clients table in `AI_DOCS/terminals-and-agents.md`. Leave the rest
  of the rule's wording alone.
- Write `docs/companion-api.md` in tempest3: the rules of section 3, the
  endpoints, the event stream, the error shape (a stable `kind`, like
  herdr-core's).
- `crates/tempest-companion`: `hello`, the worktree and agent lists, and
  the events WebSocket, on localhost over plain HTTP with a development
  token. Pairing and TLS come in session 4.
- Schema generation, the growth-only test and the first recorded
  fixtures. Tests run against a scratch hc.

Done: `curl` and `websocat` against the daemon show live agents changing
status.

Decisions made in session 2 (tempest3 PR #29, merged as `e8708a6`):
- The exception was argued in tempest3's `docs/companion-exception.md` and
  approved by the user. It covers `tempest-companion` and the off-Mac push
  relay, nothing else. tempest3's PLAN.md (decision 6, Phase 4) now lists
  two exceptions, `browser.sock` and this one. Anything else that needs a
  port, socket or resident process is refused by default.
- The argument found that appendix A's forced command could not be bare
  `hc connect`, because that API includes `machine.exec`, `terminal.run`
  and `file.write`. The daemon's handlers do not depend on their
  transport, so the same API could later be served over ssh stdio.
- **Typing into terminals:** input goes only to agent terminals. Shells are
  watch-only unless the user turns on "Allow typing into shells" in
  Settings → Phone. Otherwise the daemon refuses with
  `kind: "shell_input_off"`. Session 8 builds to this.
- The contract is in tempest3's `docs/companion-api.md`. The schema is
  `crates/tempest-companion/schema/v1.json`, checked against
  `v1.baseline.json` by a growth-only test, with fixtures in
  `schema/fixtures/`.
- Statuses are worked out on the Mac by
  `tempest_core::attention::Activity::from_report`, which the desktop
  sidebar now uses as well: `working`, `needsInput`, `finishedUnseen`,
  `idle`, `exited`.
- The default port is 7419. Until session 4 the daemon serves only
  127.0.0.1, with a development token, and refuses any other address.

#### Session 3: Running the daemon [tempest3] — done 2026-12-03

- Bundle and sign it (`scripts/bundle.sh`). Settings → Phone: on/off,
  status (running, its address, errors).
- Register it with `SMAppService` through `tempest-app/src/native.rs`;
  unregister when turned off. Restart it after an update. Check that it
  survives Tempest quitting and crashing, and that a development build and
  a released one each run their own (separate config directories, hc
  sessions and ports).
- Logs, and a `tempest companion status` command for debugging.

Done: turn it on, quit Tempest, and the daemon still answers.

Decisions made in session 3 (tempest3 PR #31, merged as `00570c5`):

| Build | launchd label | Port | Data folder | hc session |
|---|---|---|---|---|
| Released | `com.tempest.app.companion` | 7419 | `~/.config/tempest` | `tempest` |
| Dev | `com.tempest.app.dev.companion` | 7420 | `~/.config/tempest3-dev` | `tempest3-dev` |

- Labels and ports come from the compiled channel, so a dev build can
  only register, restart or check the dev daemon.
- On or off is whether the daemon is registered with SMAppService. It is
  not a setting in `config.json`.
- After an update, Tempest restarts the daemon at startup if `/v1/hello`
  reports another version, or if the bundle's binary is newer than the
  daemon's current run. It uses `launchctl kickstart -k`.
- An ad hoc signed dev bundle can register the agent (tested on
  macOS 27.2.1).
- The approved exception doc gained one sentence, kept by the user: the
  app may also read launchd's view of the daemon and the `hello` it
  serves on loopback.
- `tempest companion status [--json]` works with Tempest closed.
- Untested, and to check in session 13 with a Developer ID build:
  - the "needs approval in Login Items" path;
  - the approval prompt on a fresh Mac;
  - whether the registration survives an update installed over the
    bundle.

#### Session 4: Pairing and security [tempest3] — done 2026-12-03

- The self-signed certificate on first run; TLS with rustls.
- Settings → Phone shows the pairing QR code. `POST /v1/pair` takes the
  one-time code and the phone's public key. Every connection after that
  signs a challenge with the key.
- The list of paired phones, with removal. Rate limits. Which interfaces
  to listen on. Bonjour.
- Security tests: a wrong code, an expired code, a removed phone, a
  replayed challenge, and no access to anything without pairing.

Done: pairing works from a test client in Rust, and nothing is reachable
without it.

Decisions made in session 4 (tempest3 PR #40, merged as `1a32a9a`). The
full design and threat model are in tempest3's `docs/companion-api.md`
("Pairing and security"); this is the summary.
- **TLS 1.3 only, HTTP/1.1, no plain-HTTP port anywhere.** The certificate
  is self-signed ECDSA P-256, named `tempest-companion`, made on first
  run and never renewed. The phone pins the SHA-256 of its DER (64 lowercase
  hex) from the QR code. It doesn't evaluate the chain, name or dates.
- **The TLS key is a `0600` file**, `<data dir>/companion/tls-key.der`, in
  a `0700` folder kept out of Time Machine. It isn't in the Keychain,
  because an ad hoc signed daemon loses Keychain access when it's rebuilt
  (tried on macOS 27.2.1), and losing the key would silently unpair every
  phone.
- **Pairing:**
  - The QR code holds JSON (`PairingCode`), not a link, so that no other
    app can claim it: `tempest`, `name`, `addresses`, `port`,
    `fingerprint` and `code` (128 bits, as 32 hex characters).
  - The code works once, for five minutes. Five wrong tries cancel it, and
    Settings → Phone shows the count.
  - `POST /v1/pair` carries `code`, `publicKey` (X9.63, base64), `name`
    and `signature`. The signature is ECDSA P-256 SHA-256, DER, over
    `tempest-companion pair v1\n<fingerprint>\n<code>\n<publicKey>`.
  - The Mac's user then approves. Both sides show six check digits:
    `SHA-256("tempest-companion check v1\n"+publicKey)`, its first 4 bytes
    big-endian, mod 1 000 000. The request waits up to two minutes, so the
    phone allows 130 seconds.
  - The answers are `PairReply` (`phoneId`, `pairedAt`), or
    `approval_denied`, `approval_timeout` or `pairing_closed`.
    `pairing_closed` covers a wrong code and an unopened pairing alike.
- **Sessions:**
  - `POST /v1/auth/challenge` returns 32 random bytes, good once, for 60
    seconds.
  - The phone signs
    `tempest-companion auth v1\n<fingerprint>\n<phoneId>\n<challenge>` and
    sends it to `POST /v1/auth/session`, which returns a 15-minute bearer
    token. Tokens aren't extended.
  - WebSockets close with code 4401 when the session ends.
  - The phone id is the hex of the first 16 bytes of SHA-256 of the public
    key.
  - Without a session, only `hello`, `pair` and the two `auth` endpoints
    answer. Everything else is `401`, and loopback gets no exception. The
    development token is gone.
- **Removing a phone** in Settings cuts its sessions and sockets within
  half a second. After that it gets `not_paired`.
- **Where it listens:**
  - `127.0.0.1` always. Optionally the local network (private IPv4 on
    Ethernet or Wi-Fi interfaces, on every network the Mac joins) and
    Tailscale (`100.64.0.0/10` on `utun`). Each address is bound
    separately, never `0.0.0.0`, and never IPv6 or a public address.
  - Only loopback is on at first, and the port can be changed.
- **Bonjour:**
  - The daemon advertises `_tempest._tcp` through `DNSServiceRegister`,
    only on the local network, under the name macOS gives it.
  - The TXT record holds only `v=1`. The phone recognises its Mac by the
    pinned certificate, not by anything in the advertisement.
  - `hello` hides the exact version from strangers who have no session.
- **Notification key (session 11):** it will be an optional field in
  `PairRequest` and `PairReply`, a growth-only change. Phones paired before
  then get an authenticated endpoint instead of pairing again.
- **Fixtures** for building the phone side: `vector-pair.json` and
  `vector-auth.json`, with known keys and signatures.
- **Still untested:** a real phone scanning the QR code, and the Local
  Network permission prompt (session 5). The Developer ID Keychain
  behaviour (session 13).

#### Session 5: The client and pairing in the app [tempest-mobile] — done 2026-12-04

- Vendor the schema and fixtures; Codable types for them, with `unknown`
  cases; decode tests over every fixture.
- `CompanionClient` (an actor): pinned TLS, the signed challenge,
  requests, and the events WebSocket with resume.
- Pairing: scan the QR code, make the Secure Enclave key (can require
  Face ID), pair, keep the Mac in the Keychain. Find Macs on the local
  network with Bonjour. Allow more than one Mac.
- Gate features on `hello`.

Done: pair a real iPhone with this Mac and see the raw agent list arrive.

Decisions made in session 5:
- **The contract is vendored from tempest3 `1a32a9a` (Tempest 0.30.0).**
  The schema and fixtures are identical at 0.33.0. `Contract/README.md`
  names the commit; CLAUDE.md gives the steps for updating it.
- **Keys:**
  - One Secure Enclave P-256 key per paired Mac, made at pairing. Its
    access is `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` with
    `.privateKeyUsage` only.
  - No biometry on each use. An optional Face ID lock on opening the app
    is a session 12 item.
  - The key's blob is a Keychain generic password (data protection
    keychain, never synchronised). Removing a Mac, cancelling a pairing
    or a failed pairing deletes it.
  - A software key is used only in the Simulator and `swift test`.
  - Because the key works only while the phone is unlocked, it can't
    sign while the phone is locked. This matters for session 11.
- **Paired Macs are Keychain JSON keyed by the certificate fingerprint:**
  name, addresses, port, phone id, key reference and the last good
  address. Several Macs are allowed.
- **Choosing an address:**
  - The client races `GET /v1/hello` across the candidates: the last good
    address, then Bonjour's, then the QR code's.
  - The pinned certificate decides, so a Bonjour answer from another Mac
    is simply refused.
  - The winner is remembered.
  - Bonjour runs only while the app is active and has a paired Mac.
- **Sessions:**
  - A new session starts 60 s before the old one expires. Concurrent
    callers share one sign-in.
  - A `401` is retried once with a new session.
  - Every failure becomes a typed `CompanionError` with a message for
    the user.
- **Events:**
  - `events()` is an `AsyncStream` that resumes with `epoch` and `since`.
  - It starts over from a snapshot on a gap in `seq`, on a heartbeat
    ahead of it, or on a `400` to the resume.
  - It handles close code 4401, a 45 s silence and backoff from 0.5 to
    30 s.
  - It ends on `not_paired`, and when `hello` doesn't serve this API.
- **Features are gated on `hello`'s list:** events if offered, otherwise
  polling the agent list; pairing only if `pairing` is offered.
- **Tests at three levels:**
  - every fixture decoded;
  - the client against an in-process fake daemon with real TLS;
  - a real `tempest-companion` on a scratch hc session, skipped without
    `TEMPEST_COMPANION_BIN`.
- **Building for the Simulator:** a Keychain needs an ad hoc signed build.
  Debug builds take `-TempestPairingCode`, `-TempestOpenPairing` and
  `-TempestOpenMac` in place of a camera. CLAUDE.md has the details.
- **The real iPhone, 2026-12-04:**
  - Tempest Dev (dev channel, port 7420) paired over the local network on
    the first try.
  - iOS showed the Local Network prompt during pairing. Its wording
    wasn't noted; the app's text is `NSLocalNetworkUsageDescription` in
    `project.yml`.
  - The agent list arrived and matched `tempest agent list --all`.
  - That list includes agents still running in the background with no
    tab open on the Mac. `Agent` has no field to tell them apart, so how
    to show them is for session 6, and it needs a contract change.
- **Still open:**
  - iOS names the phone generically (`UIDevice.name` is the model without
    an entitlement).

### Phase B: features (both repositories)

#### Session 6: The agent list [both] — done 2026-12-09

- Daemon: whatever the list still lacks (status from `attention.rs`,
  unseen turns, SSH host terminals under their host folders).
  Also a way to tell background agents (no tab open on the Mac) from
  the rest; session 5 found that the phone shows them all alike.
- App: worktrees with their agents and terminals, live; status dots that
  mean what the desktop sidebar's mean; a "Needs you" section at the top,
  the phone's version of ⌘⇧A; a clear "not connected" state and when it
  was last seen.

Done: start and stop agents on the Mac, and the list follows within a
second.

Decisions made in session 6. The daemon half is tempest3 PR #81, merged as
`6616562` (Tempest 0.36.0); it is described in tempest3's
`docs/companion-api.md`. The app vendors its contract from that commit.
What the app half decided:
- **The list is a model in TempestKit** (`AgentListModel`), built from the
  live state with no SwiftUI, so `swift test` covers it.
  - Repositories come in the daemon's order. An SSH host's folder that
    belongs to one of them sits with it, tagged with the machine.
  - Then each other SSH host, with its plain folders and repositories.
  - Then "Other folders": agents and terminals in no known worktree.
  - Worktrees hidden on the Mac fold under "Hidden". Within a worktree,
    the oldest agent or terminal is first.
- **Dots use the desktop sidebar's colours:** red needs input, green
  working, blue finished unseen, grey idle or unknown.
  - No dot when the agent or terminal has exited, or `reportsStatus` is
    false.
  - A worktree with nothing to say gets the sidebar's empty ring.
  - Every dot has an accessibility label.
- **"Needs you"** holds needs input, then finished unseen, oldest first,
  and is hidden when empty. Unlike ⌘⇧A it leaves out working agents.
- **Background agents** are drawn in grey with "No tab open" or
  "Orphaned". An unknown `placement` counts as no tab.
- **Not connected** replaces the list: the reason and when the Mac was last
  seen (kept in the Keychain), never the old list. With several Macs, the
  title menu switches between them.
- **Older daemons:** terminals show only if `hello` offers `terminals`. A
  missing `dot` falls back to `status`, and a missing `reportsStatus` to
  the status itself. A copy of session 5's fixtures tests this.
- **Unknown event kinds that carry a `seq` count as seen.** Before, each
  one looked like a gap and made the app start over from a snapshot.
- **A failed `hello` looks for the Mac at every address.** It used to retry
  only the remembered one, even after a restart.
- **Tapping a row** opens a placeholder until session 7.
- **Speed:** against a scratch daemon, to the view model: a new agent in
  about 0.14 s, a status change in 0.02 s, a new shell in 0.02 s, and a tab
  opened in 0.24 s (the daemon checks saved tabs every 250 ms).
- **The real iPhone, 2026-12-09:** checked by the user against Tempest Dev
  0.43.0, and the list worked, an SSH host's terminal included.
  Unplugging the cable to the Mac left the
  app stuck on error -1004, which led to the `hello` fix above; with it,
  the app connects over Wi-Fi with the cable out.
- **Still open, for tempest3:**
  - `Worktree` has no `title`, so the phone shows its `name` where the
    sidebar shows a title the user set. An optional field would do.
  - Tempest Dev opened from a terminal inside Tempest inherits
    `TEMPEST_CONFIG_DIR` and `HC_SESSION`, and runs on the real app's data
    and session. Open it from Finder.

#### Session 7: Reading and answering an agent [both] — done 2026-12-20

- Daemon: `read` (screen and recent history), `send` and `reply` through
  `tempest-control` with its header rules, `keys`, `interrupt`, and
  marking a turn seen.
- App: the agent screen with selectable text; a reply box; a row of keys
  for prompts (Enter, Esc, ↑, ↓, Tab, Ctrl-C, Interrupt). Reading on the
  phone clears the unseen dot on the desktop too.

Done: answer a real Claude permission prompt from the phone, and the
desktop shows the agent working again.

**The daemon half** is tempest3 PR #147 ("Let phones read and answer
agents"), merged as `f6b726c`. The app's contract is vendored from
`16aa217` (Tempest 0.52.0), which also gives `Worktree` a `title` and adds
the `vibe` agent kind.

**The app half, as built:**

- **Gating:** the agent screen needs `read` in `hello`; the reply box and
  keys need `input`, and marking seen needs `seen` (neither counts without
  `read`). Without `read` a row opens session 6's placeholder; with `read`
  alone the screen is read-only. A copy of session 6's fixtures tests
  this. Terminals that are not agents still open the placeholder.
- **The worktree title** is shown where the sidebar shows one, in the list
  and in the agent screen's header. `Agent` does not carry it; the app
  looks it up in the worktree list.
- **Screen refresh:** while the screen is in front (showing, and the app in
  the foreground) the app asks for the screen once a second with `since`,
  and at once after its own input and after an `agent` event for it. When
  a read fails it backs off to every 5 s and a bar says the screen is old
  and since when; input is off until a read succeeds. Nothing is polled
  off screen or in the background.
- **History** is asked for when the screen opens, when a turn ends or
  settles, and from the menu ("Load earlier output"), never on a timer. The
  phone joins it to the screen where their lines overlap. When the daemon
  says it is not complete, a line above the text says so.
- **The text** is a selectable `UITextView` in a scroll view, monospaced
  12 pt scaled with Dynamic Type. Long lines wrap by default; the menu
  turns wrapping off and the screen then scrolls sideways. It stays at the
  end unless the user has scrolled up, and keeps a selection across a
  redraw. Control characters are drawn as control pictures, bidi controls
  dropped, and symbols such as ⏺ drawn as text rather than emoji.
- **Answering is `send`.** The API has no separate reply. The box takes up
  to five lines; a message over 16 KiB is refused on the phone.
- **The keys row:** Enter, Esc, ↑, ↓, Tab, ⇧Tab, 1 2 3, y, n, Space, ⌫, ←,
  →, 4–9, 0, PgUp, PgDn, scrolling sideways. Every key goes with the
  `screen` the user is looking at.
- **Confirmations:** Interrupt and Ctrl-C are not in the row. A red stop
  button at its end, apart from the other keys, opens a dialog with
  "Interrupt", "Press Ctrl-C" and Cancel.
- **Never twice:** each user action gets a new lowercase UUID. One input
  is in flight at a time. If it gets no answer the app tries once more
  after a second with the same id, then shows "Try again", which reuses the
  id for ten minutes; after that it says the input may or may not have
  arrived and sends nothing. `epoch_changed` on a first try resends a
  message or interrupt under a new id with the new epoch; a key is not
  resent, since its screen is gone, and on a retry nothing is.
- **`screen_changed`:** the app reads the screen, shows it, and says "The
  screen changed. Nothing was pressed." It never presses again by itself.
- **Seen** is sent only while the screen is in front, only when the screen
  reply itself says `finished_unseen`, with the `turn` from that reply, and
  once per turn (again after 5 s if it failed). So a turn that finishes
  after the phone's last read is never marked: the next read reports it
  first. Opening the list does not mark anything.
- **Error messages** say what happened and what to do: typed input is off
  for shells (turn it on in Tempest's settings on the Mac); the agent has
  stopped; the agent is at a prompt, so answer it with the keys first (the
  message stays in the box); the SSH host cannot be reached; the message
  has several lines this agent cannot take safely, with "Send as one
  line". An unknown kind shows "The Mac couldn't do that" with the daemon's
  own message and claims nothing about what was typed.
- **A shell where the agent was** (`inputRefused: shell_input_off`): the
  reply box is off, and Esc, ⌫ and stop stay, since they are how a user
  leaves an agent's `!` mode and the daemon passes them.
- **Pairing a Mac again** deleted the new key: stopping the old connection
  saved its record over the new one. Found in the Simulator and fixed.
- **Checked in the Simulator** against a scratch daemon and a stand-in
  agent: a permission prompt answered with Enter, a reply sent, a typed
  message refused at the prompt, light, dark and the largest type.
- **The real iPhone, 2026-12-20:** checked by the user against the
  installed Tempest 0.52.0 (no Tempest Dev needed, since the daemon half
  has shipped since 0.46.0). A Claude permission prompt was answered from
  the phone, a reply sent, and the blue dot cleared on the desktop after
  reading on the phone. The daemon's log showed no errors.
- **Awkward in the contract, none of it blocking:**
  - `inputRefused: shell_input_off` does not say whether the terminal is a
    plain shell or an agent in `!` mode, so the phone offers the leaving
    keys in both.
  - History has no mark of where the screen begins, so the phone joins the
    two by matching lines.
  - The worktree title is on `Worktree` only.

#### Session 8: Live terminals [both] — done 2026-12-30

- Daemon: the terminal stream WebSocket over `terminal.attach` in a mode
  that does not resize the desktop's terminal (check what `observe`,
  `display` and `resize_notifications` do, and write it down in
  `docs/companion-api.md`). Reattach after a `restarted` event, behind the
  phone's back.
- App: SwiftTerm's `TerminalView` on that stream; a keyboard accessory
  bar (Esc, Ctrl, Tab, arrows, paste).
- Measure the time from a key pressed to its echo, on Wi-Fi and over
  Tailscale on cellular.

Done: watch a build scroll by in real time, and type into a shell.

**The daemon half** is tempest3 PR #178 ("Companion: live terminal streams
and typing, with a switch for shells"), merged as `79e1412`. The app's
contract is vendored from that commit. Releases have it since 0.53.0.

**The app half, as built:**

- **Gating:** a shell opens live with `terminal-stream`, and an agent's
  screen gets a "Live terminal" button; the keyboard needs
  `terminal-input`. Without `terminal-stream` a shell keeps the
  placeholder and an agent keeps session 7's screen. A copy of session 7's
  fixtures tests this.
- **Fitting the size:** both were tried. The terminal is drawn at the
  Mac's columns and rows in one fixed font and scaled as a whole, never
  reflowed, and the phone never resizes the Mac. It opens fitted to the
  phone's width, but no smaller than 6 pt letters by itself (a terminal
  wider than about 110 columns starts there and pans); a pinch zooms from
  the whole width up to 2.5×, and More → Fit to width switches to the
  font's own size with panning. Fit is the default: an 80 to 100 column
  terminal reads at once, and panning a build's output sideways does not.
  The view follows the cursor's row unless the user has panned away.
- **The emulator's own answers** (its size, colours, cursor position,
  focus) are never sent: the terminal on the Mac answers its program.
  Touches select and scroll; they are not the Mac's mouse.
- **The bar above the keyboard:** esc, a sticky ctrl (lit, for one key),
  tab, ← ↓ ↑ →, del (forward delete: the phone's keyboard has only
  Backspace), then paste, `|` `~` `/` `-` by scrolling, and a key that
  hides the keyboard. The arrows follow the program's cursor-key mode. The
  keys are sized so that all up to del show on an iPhone Duo's outer
  screen, the narrowest.
- **Room for the keyboard** is SwiftUI's to make, but the terminal also
  measures what the keyboard still covers and stays above it, so that the
  prompt is not hidden when SwiftUI misses it.
- **Paste:** one line with no line break is typed at once. Anything with a
  line break asks first, saying how many lines and whether they will run
  as commands (bracketed paste or not). A paste goes in one frame (16 KiB)
  or not at all, since the Mac judges each frame by itself. An end marker
  inside a bracketed paste is taken out. Ctrl, and a paste waiting to be
  confirmed, do not outlive the connection or the program they were for.
- **Watch-only:** a shell takes keys only when `hello`'s `shellInput` and
  the stream's own `input` message both allow it. `hello` is asked with a
  session (only then does it say `shellInput`), again when the app comes
  to the front, and again while the two disagree. Otherwise there is no
  keyboard, and a line under the terminal says where the switch is on the
  Mac and that the phone cannot turn it on. An agent whose prompt is in
  shell mode keeps its keyboard and says only Esc, ⌫ and Ctrl-C are typed.
- **Reconnecting:** the stream is open only while its screen is in front.
  A 4401 means a new session and a new stream at once; a drop is retried
  with the client's backoff under the session it has, which is replaced
  when the daemon says it has ended. Each new connection starts from the
  repaint, takes no key until that has begun to arrive, and what was typed
  while it was down is not sent later. A refusal before the stream opens
  is known only by its HTTP status: 404 is final ("No longer on the Mac"),
  409 and 503 are said and retried. The end of the stream (exited, with
  its code, or lost) keeps the last screen, dimmed, with "Open again".
- **Copying:** SwiftTerm's selection, and More → Copy screen (the rows on
  the screen, not the history above them) and Select all.
- **Latency, key to echo,** by a Debug-only measurement (More → Measure
  key to echo, or `-TempestMeasureEcho <count>`: `x` then Backspace, timed
  to the next output). Loopback, Simulator to a scratch daemon on the same
  Mac, 100 keys: median 1.5 ms, 95th percentile 1.9 ms. An iPhone Duo to
  the installed Tempest, 100 keys each:

  | Network | Median | 95th percentile | Slowest |
  | --- | --- | --- | --- |
  | Wi-Fi | 10.7 ms | 74.4 ms | 197.0 ms |
  | Cellular, over WireGuard | 57.4 ms | 220.3 ms | 581.7 ms |

  The user's VPN is WireGuard, so Tailscale has not been measured.
- **Checked in the Simulator** against a scratch daemon: a build
  scrolling, typing into a stand-in agent and into a shell, the switch
  turned off while watching, a window resized on the Mac, the paste
  question, light and dark.
- **The real iPhone, 2026-12-30:** checked by the user on an iPhone Duo
  against the installed Tempest 0.61.0. Scrolling 100,000 lines, typing
  into an agent and the shell switch all worked. Once, on the first fold
  with the keyboard up, the prompt was left behind the keyboard; it did not
  happen again. The same picture came from turning SwiftUI's keyboard room
  off in the Simulator, and the terminal's own measuring (above) puts it
  right there. The fold itself was not reproduced. A terminal with the run
  pane open under it on the Mac is shorter on the phone too: it has the
  Mac's rows, on purpose.
- **Left as they are, on purpose:**
  - Fit to width stops at 6 pt letters: a terminal more than about twice
    the phone's width starts at half scale and pans. A pinch brings all
    of it in.
  - A plain drop keeps its session, and only a 4401 or a 401 asks for a
    new one: a session the daemon still honours is not thrown away.
  - Output the phone cannot draw fast enough waits in memory. Dropping
    frames on the phone would spoil the screen; the daemon's limits on
    slow consumers are session 10's.
  - The latency measurement times a key to the next output, whatever it
    is, so it is for a quiet shell at its prompt.
  - A change of the stream's `input` hint clears a refusal's notice: the
    line under the terminal then says what is and is not typed.
  - SwiftTerm prints what is typed when `SWIFTTERM_TEXT_INPUT_DEBUG=1` is
    in the environment. The app turns that off when a terminal opens.
- **Awkward in the contract, none of it blocking:**
  - A refusal before the stream opens carries its `kind` in the HTTP body,
    which `URLSessionWebSocketTask` cannot read: the phone has the status
    only, so 409 cannot tell "ended" from "replaced", nor 503 "busy" from
    "unreachable".
  - `hello` says `shellInput` only to a session, so the phone asks it
    twice: once to learn the features, once to learn the switch.
  - As in session 7, `input`'s `shell_input_off` does not say whether an
    agent's prompt is in `!` mode or a shell has its terminal.

#### Session 9: Starting work [both] — done 2027-01-01

- Daemon: `launch` and `worktree create` through `tempest-control`; the
  repos and the agents on offer.
- App: new agent (worktree, agent, model, effort, plan mode, prompt);
  new worktree with an agent (repo, name, branch). After launching, open
  the new agent.

Done: start a worktree and an agent from the phone, and see it appear in
the desktop sidebar.

**The daemon half** is tempest3 PR #406, in Tempest since 0.62. The app's
types for it came with the contract of 0.63.0.

**The app half, as built:**

- **One form, two places.** "+" in the list's toolbar (⌘N) opens it, with a
  switch between "In a worktree" and "New worktree"; "+" on a worktree in
  the list opens it with that worktree chosen. The keyboard is up and the
  prompt is first, so the common case is: +, say it, Start. A new
  worktree's name is made from its title or the prompt's first words until
  one is typed.
- **It begins with the last choices:** the place, the worktree and
  repository used last (then those of the newest agents), the agent, and the
  model and effort used last with that agent. Plan mode, "no agent" and
  everything written are for one piece of work and are not remembered. A
  prompt is removed from the phone once the Mac says that it started.
- **An agent's normal start is called "Your default".** What it does is the
  user's own setting on the Mac. Bypass is not mentioned.
- **`StartModel` in TempestKit has all the rules** and no SwiftUI. There is
  one for each Mac, made when the app opens, so that a start the app was
  closed on is asked about whether the user looks for it or not.
- **Never twice:** the request and its id are on the phone before they are
  sent. The same id is sent again only to hear what came of it, while the
  daemon can still know it: ten minutes after the tap, or fifty once it has
  said `working` (it keeps ids for an hour). After that, or after
  `epoch_changed`, or paired again, nothing is sent: the app looks for an
  agent with the `requestId`, then for the worktree by its name. A refusal
  ends an id, and starting again is a new one that only the user asks for.
- **The lists are asked for, not taken from the event stream,** when looking.
  A daemon that has just started sends a snapshot before it knows of any
  agent, while `/agents` and `/worktrees` are refused until it does. A
  repository's own folder is always one of its worktrees, so none at all
  means that it has not looked yet, and the app waits up to 20 s.
- **While it goes on** the sheet says so and offers "Leave it running".
  After that, or with the app closed, a card under the list shows it and
  then how it ended, until it is opened or put away. Only a start the user
  is still waiting for takes them anywhere when it ends.
- **`agentError`** puts the form back with the new worktree chosen and the
  prompt as it was, so Start then is a launch there and never makes the
  worktree again. A worktree found after a restart without its agent is
  treated the same, and it is said that its prepare script may have been cut
  short.
- **`delivery_unknown`,** and any error kind this build does not know, shows
  the list and "It may have started".
- **What is kept is readable once the phone has been unlocked since it
  started,** not only while it is unlocked: the answer to a start often
  comes with the phone locked in a pocket, and the stricter protection made
  the app lose it. It is in no backup.
- **A new agent is "starting" for its first seconds.** Until the login shell
  has become the agent, the daemon refuses input as it does for a shell. An
  agent under 20 s old with no status says "The agent is starting…" in place
  of the words about shells.
- **Beside an open agent the list is narrow,** and iOS put "+" into a "…"
  menu. It is pinned there from iOS 27 on, which every iPhone Duo has. CI's
  Xcode 26 does not know that placement, so it is behind `#if compiler`.
- **Tested against the real daemon** (0.63.0): an agent started once and its
  trust question answered; a slow worktree with the app closed in the middle;
  a daemon killed while it made a worktree, and restarted after it started an
  agent; a branch that is not there; an agent that fails in a new worktree.
  The other refusals are tested against the fake. A daemon killed during the checkout leaves no
  worktree, since git takes it back; killed during the prepare script, it
  leaves the worktree without its agent.
- **Looked at in the Simulator** on an iPhone and the Duo's outer screen, in
  both themes, at the default and the largest text. The Simulator cannot be
  unfolded without its window, so the inner screen was a resizable session of
  the same size (CLAUDE.md says how), a prompt half written while it changed
  size included.
- **The real iPhone, 2027-01-01:** checked by the user on an iPhone Duo
  against their own Tempest. What the check asked for all worked: an agent
  in an existing worktree, a new worktree with an agent, both in the
  desktop's sidebar without Tempest coming to the front, Claude in auto
  mode, and the phone locked in the middle of a slow start.
- **Left as it is:** a start that meets a dropped connection waits for the
  list's own connection to come back. On this branch that is session 5's
  retry, and session 10 makes it quick.

#### Session 10: Staying connected

- Daemon: resume from the last event across reconnects, heartbeats, and
  limits on slow consumers.
- App: reconnect with backoff on network changes (`NWPathMonitor`), on
  returning to the foreground, and after the Mac sleeps. Never show stale
  state as live.
- Errors people can act on: the daemon is off, the Mac is asleep or
  unreachable, the phone was removed, the app is too old.
- Tests with a transport that drops on purpose.

Done: walk out of Wi-Fi range and back, with Tailscale on, and the app
recovers by itself.

#### Session 11: Notifications [both]

**Delivery is by CloudKit** (decided 2027-01-01). The evidence, the
measurements and what is still unknown are in
`docs/notifications-decision.md`; read it first. A push relay comes later,
if at all (section 6).

The daemon sees every status change, so it decides *when* to notify:
- Which events notify (needs input, finished, exited), chosen in the app
  and kept by the daemon. **One choice for all of the user's devices**, not
  one per phone: with CloudKit each device on an Apple ID gets what any of
  them subscribed to.
- Quiet hours.
- Not notifying about an agent you are looking at on the desktop.
- Collapsing a burst of events into one notification.

Then it hands the notification to one small "deliver this" interface, with
CloudKit behind it, so that a relay can be added beside it. The daemon
writes a record to the user's private iCloud database, and a subscription
turns it into a push. This adds no port, socket or process on the Mac.

- **The daemon's own app.** Only an app can hold the iCloud entitlement, so
  `tempest-companion` moves into a small nested `.app` in
  `Tempest.app/Contents/Helpers`, with its own entitlements and Developer
  ID profile. launchd runs it from there. Its signing identifier changes,
  so the update must register the daemon again, or launchd refuses to
  start it.
- **Names.** The daemon's App ID is `net.gotempest.companion`, from the
  domain Tempest owns, like the phone's. Its launchd label stays
  `com.tempest.app.companion`. The App ID is permanent and not registered
  yet: ask the user before the first step that creates anything in the
  Apple account. The container
  `iCloud.net.gotempest.Mobile` exists and can never be deleted. Its
  production schema has one record type, `Notice`, with `sealed` (the
  encrypted text) and `thread` (a random id per agent).
- **Encryption.** The daemon seals the text ("claude in tempest-mobile
  needs you") with the notification key, and the app's Notification
  Service Extension (`net.gotempest.Mobile.NotificationService`) opens it.
  `encryptedValues` cannot be used in a push. Keep the sealed text under
  2,500 characters. One record reaches every device, so the key has to be
  one that all the phones paired with that Mac hold: settle how it is
  given out, and how it changes when a phone is removed.
- **The subscription** has one fixed id for the whole Apple ID and is saved
  once, never again at each launch: saving it again can lose
  notifications for about a minute. `collapseIDKey` names `thread`, so an
  agent has one notification, updated in place. A new shape of
  subscription, like a new field, must be made in the development
  environment and deployed before a release can use it.
- **Dealt with on the Mac:** the daemon deletes the record, and a silent
  push removes the notification. Apple may hold silent pushes back, so this
  is a courtesy, not a promise.
- **Pushes can be late or lost.** The app always reads the real state from
  the daemon when it opens. Record when the daemon sends each notification
  and when it reaches the phone, so that a late one can be explained: one
  spell on cellular had delays of up to 3 minutes, and the cause is not
  known.
- **Say why when it cannot work:** no iCloud account on the Mac, or a phone
  on another Apple ID. Dev builds have no notifications (decided); only a
  build signed with the Developer ID certificate does.

Done: a notification arriving on a locked phone within a few seconds of an
agent asking for input, with Tempest itself closed. CI cannot test
delivery, so check it by hand.

#### Session 12: Polish [tempest-mobile] — done 2026-12-31

- iPad: a `NavigationSplitView` with the list beside the agent or
  terminal; a hardware keyboard in the terminal.
- Tempest's dark and light palettes (tempest3
  `crates/tempest-ui/src/theme.rs`; the terminal's colours are in
  `crates/tempest-term/src/palette.rs`).
- The app icon: done 2026-12-30, ahead of the session. `ios/Art/AppIcon.svg`
  is the Mac icon's own artwork, filling the square.
- Accessibility: Dynamic Type, VoiceOver labels for status dots,
  contrast. Haptics for sending and interrupting.
- An optional Face ID lock on opening the app (session 5 chose no
  biometry on each key use).

It was done before sessions 9 to 11, which it does not depend on.

Decisions made in session 12:

- **What is open is a model,** `Navigator` in TempestKit, not SwiftUI's own
  state. The split view, the one column of a narrow window, the keyboard
  shortcuts and debug arguments all read and change it, so folding cannot
  lose what is open. **`navigator.open(agent:on:live:)`** opens an agent
  from anywhere else: session 9 calls it for the agent it started, session
  11 for the one in a notification. It answers false for a Mac that is not
  paired, closes any sheet, and works before the list has loaded.
- **Room for session 9:** the trailing end of the list's toolbar is empty,
  for "new agent" and "new worktree". Macs and settings are in one menu at
  the leading end.
- **Folding** moves a whole column out of its window and back, and iOS
  takes the keyboard away as it does. The message box and the terminal ask
  for it again if they had it just before. The top line of the text screen
  and the place and zoom of the terminal are noted as the user scrolls, not
  read back afterwards: unfolded, everything may fit, and the scroll view
  then forgets.
- **On screen or not** is read from the window, with `onScreen` in
  `Theme.swift`, never from `onAppear`, `onDisappear` or `task`. In the one
  column of a narrow split view SwiftUI calls the first two together each
  time but the first, with the view in plain sight. The first try on the
  phone found it: an agent opened again was never read. SwiftUI also says
  "the list" for any step back, so `Navigator.back()` takes one at a time.
- **One window only.** Two windows on one terminal or one draft would need
  rules nobody has asked for.
- **A hardware keyboard** is read key by key before SwiftTerm sees it, with
  a port of the desktop's `tempest-term/src/keys.rs`, so that a key sends
  what it would on the Mac, including the kitty protocol where a program
  asks for it. Option is always Meta (as on the desktop), ⌘. is Esc for
  keyboards that have none, and Page Up and Down go to the program while
  Shift with them scrolls. Everything goes through session 8's gate on who
  may type. With a keyboard attached the key bar and the Keyboard button
  are gone, and an open terminal takes keys without being touched first.
- **Repeating a held key** is done here, for arrows, Backspace, Delete and
  paging. SwiftTerm keeps the end of a press to itself, so each repeat
  first checks that the press is still going on.
- **Shortcuts:** ⌘⏎ sends the message, ⌘L switches between text and live
  terminal, ⌘⇧A opens the next agent that needs you, ⌘⇧] and ⌘⇧[ the next
  and previous in the list, ⌘, the settings. Holding ⌘ on an iPad lists
  them.
- **Colours** are the desktop's, as pairs in TempestKit with a test of
  their contrast (4.5 to 1 for words). The status dots are unchanged. A
  live terminal is dark in both themes, as on the desktop, with the
  desktop's 16 colours. Increase Contrast darkens the quiet text.
- **Text size:** everything read scales to the largest size, the terminal's
  text included (a fit never chooses less than 6 to 15 pt, by the text
  size; a pinch now zooms up to 4×). Bars and keys stop growing part way,
  since they would leave no room for what is under them, and show the
  system's large label when held.
- **VoiceOver and a live terminal:** it is one element. Its value is the
  line the cursor is on; it can be read line by line, and a "Read the
  screen" action reads it all. Output is never read as it arrives: a build
  or an agent's redraws would talk without end. Only a change of status or
  of the connection is announced. The agent's text screen is the better
  place to read, and has "Read the last lines". SwiftTerm itself posts a
  layout-changed notification with every frame it draws, with no way to
  turn that off.
- **Haptics:** a light tap when the Mac has accepted a message (not when
  the button is pressed), a heavier one for an interrupt or Ctrl-C.
  Nothing for other keys.
- **The lock** is off by default. It asks at every launch, and on coming
  back after **a minute** or more in the background: long enough to look
  something up or copy a code from another app, short enough that a phone
  put down is locked. Once locked it stays so until it is answered. Face
  ID or Touch ID, then the passcode. It asks to be turned on and to be
  turned off. If
  the passcode is removed from the phone the lock turns itself off and says
  so, since it could never open again.
- **The lock is a window above everything,** sheets included, and takes
  the hardware keyboard while it is up. With the lock on, the app switcher
  shows a padlock. An agent behind it does not count as seen, and no
  terminal stream is open. It guards the screens only: the pairing keys are
  as session 5 left them, and the setting says so.
- **An agent's text is laid out for the phone,** not shown as the Mac's
  terminal broke it. The first look was plain monospaced text, and on the
  phone it was the one screen the user did not like: a sentence broken at
  140 columns breaks again at 50. `ScreenReader` in TempestKit joins the
  sentences again and tells apart what was asked, said, done and answered
  by the signs agents put before them (`❯`, `⏺`, `⎿`). It is for drawing
  only: no word is left out, no state is read from it, and what it does not
  know keeps its columns. With "Wrap long lines" off, everything does.
- **All of it is in Menlo,** the user's choice over the system's font for
  words: Tempest's terminals and theirs use Meslo, which is Menlo with
  other line spacing. The app's own words and keys are in the system's font.
- **An agent's own colours** came right after this session (2026-12-31),
  once Tempest 0.63 sent them: `colors` beside the text of `/screen` and
  `/history`, always, which the user chose over asking for them. The layout
  stays the app's (cards, sizes, indents), and the ink and the weight are
  the agent's: when they are known, the app adds no emphasis of its own.
  When they are not (an older Tempest, or a screen the daemon could not
  get them for), or when the text has none at all, it looks as it did.
  - A paragraph that stands on one background, as a line of a diff does,
    has it from edge to edge. What the user said keeps the app's card.
  - Colours 0 to 15 are the desktop's. A colour that would be hard to read
    is moved towards white or black until it has a contrast of 4.5 on what
    is behind it, or 7 with Increase Contrast; on a mark behind a word,
    where the agent chose both colours, 3 and 4.7. With Increase Contrast
    plain text is white, so that what is dim still looks dim beside it.
  - Blinking text, and a background past the end of a line, are not sent.
- **Icons of a Nerd Font** (in a status line, mostly) are left out where the
  phone has no glyph for them. Before, each was a boxed question mark. The
  font is not shipped with the app for this.
- **An agent's text is dark in both themes,** as a live terminal is (the
  user's choice, over a switch). Agents pick exact colours for Tempest's
  terminals, which are always dark, and on a light ground some could not be
  read. Only the text's own room is dark: the bars follow the system, and
  so does the strip beside it where a folded iPhone Duo has its clock.
- **Keys** are round caps 32 points tall, in the system's font, like the
  other buttons on iOS 26. What a finger can hit is still 44. The user
  tried them on the phone, in case they were too small, and kept them.
- **On the user's iPhone Duo** (2026-12-31) the lock was tried both ways,
  and the rest of what the check asked for worked. It found the agent that
  was never read again, and the look above.

#### Session 13: Release

- App: privacy manifest; App Store text; screenshots from a demo setup
  (never real data, as on the tempest3 website); export compliance (TLS
  only, exempt); a workflow that archives and uploads to TestFlight.
- tempest3: the first Tempest release that ships the daemon. Its schema
  becomes the base the growth-only test checks against. A "Phone app" page
  on gotempest.net.
- A compatibility check that stays: tempest3's CI decodes the fixtures of
  the oldest app version still supported, so a Tempest release can never
  break a phone that hasn't updated.

## 6. Later

- Past agent sessions (tempest3's history), read only, through
  `tempest-history` in the daemon.
- Pages and markdown that agents ask Tempest to show (`tempest.show`).
- Read-only diffs of a worktree's changes.
- Android: `android/`, Kotlin and Jetpack Compose, built from
  `docs/companion-api.md` and the same fixtures. Plan its sessions when
  iOS has shipped to TestFlight. Its notifications need the relay, since
  CloudKit does not reach it.
- **A push relay**, when one of these is worth hosting for: Live Activities
  for an agent that is working, Android, different events for each device,
  or a phone and a Mac on different Apple IDs. It goes beside CloudKit,
  behind the same interface in the daemon.
  - APNs accepts pushes only from someone holding Tempest's APNs signing
    key, and that key cannot ship inside Tempest. Anyone who pulled it out
    of the bundle could send pushes to every Tempest phone, and Apple would
    revoke it. So the relay is a second executable,
    `tempest-push-relay`, that holds the key and runs somewhere we host.
  - **Registration.** The phone registers its APNs token with the relay,
    which returns an opaque handle and a secret. The phone passes both to
    its daemon over the paired, pinned connection. The relay never learns
    which Mac, user or repository a handle belongs to.
  - **Encryption** as in session 11. The relay forwards ciphertext, and
    sees only a handle, a size and a time.
  - **Abuse limits.** A handle can be revoked by the phone, a secret is
    needed per handle, there is a per-handle rate limit, and the relay
    keeps nothing beyond the handle table.
  - **Live Activities** use ActivityKit push tokens, and Android goes
    through FCM.
  - **Hosting** is the real cost. `docs/notifications-decision.md` compares
    a Cloudflare Worker with Fly.io and prefers the Worker. Decide then, and
    check the prices again, along with who pays and how the key is stored.

## Appendix A: the ssh design (the fallback if the exception is refused)

No new process on the Mac. The phone uses ssh (Citadel, on SwiftNIO SSH)
with a Secure Enclave P-256 key. In `authorized_keys`, that key is tied
to a forced command: a small wrapper that allows only two things, and
turns off port forwarding and the shell:
- `hc connect --session <tempest session>`, for `events.subscribe`,
  `terminal.read`, `terminal.attach` (observe mode), `send`, `keys`,
  `interrupt` and `label`.
- A fixed list of `tempest … --json` commands (`worktree create`,
  `agent launch`, `repo list`).

The app then reads `tempest.*` labels itself, so the phone depends on
herdr-core's preview API and on Tempest's label rules. That dependency is
the cost the daemon was proposed to remove. Pushes still need a relay or
CloudKit. With no daemon, the only thing on the Mac that could send them
is `tempest-hook`, which already runs whenever an agent's status changes.
