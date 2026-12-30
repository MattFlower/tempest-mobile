# Vendored companion API contract

The JSON Schema (`v1.json`) and recorded fixtures (`fixtures/`) from
tempest3's `crates/tempest-companion/schema/`, copied unchanged at a pinned
Tempest version. The phone is built against this copy, never against
whatever tempest3 has today.

| | |
|---|---|
| tempest3 commit | `79e1412` (main on 2026-12-20) |
| Tempest version | 0.52.0 (`Cargo.toml` at that commit) |
| Vendored | 2026-12-20, session 8 |

What it adds to the copy before it: live terminals (tempest3 PR #178,
`79e1412`: features `terminal-stream` and `terminal-input`, the stream's
`StreamMessage` with its `ScreenReason` and `EndReason`, the seven
`stream-*.json` fixtures, and `shellInput` in `hello`; the API guide calls
it "from 0.53", the release it will ship in).

Earlier: `16aa217` (Tempest 0.52.0, PR #147 `f6b726c`: reading and
answering an agent, a worktree's `title`, `vibe`), vendored 2026-12-20 in
session 7; `6616562` (Tempest 0.36.0, PR #81), vendored 2026-12-06 in
session 6; `1a32a9a` (Tempest 0.30.0), vendored 2026-12-03 in session 5.

`swift test` decodes every file in `fixtures/` (a test walks the folder, so
a new fixture is covered without a new test), and reproduces
`vector-pair.json` and `vector-auth.json`.

Updating it is a deliberate step, like upgrading a dependency. CLAUDE.md
says how.
