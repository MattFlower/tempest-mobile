# Vendored companion API contract

The JSON Schema (`v1.json`) and recorded fixtures (`fixtures/`) from
tempest3's `crates/tempest-companion/schema/`, copied unchanged at a pinned
Tempest version. The phone is built against this copy, never against
whatever tempest3 has today.

| | |
|---|---|
| tempest3 commit | `934e1cc` (tag `v0.63.0`, 2026-12-31) |
| Tempest version | 0.63.0 (`Cargo.toml` at that commit) |
| Vendored | 2026-12-31, after session 12 |

What it adds to the copy before it: an agent's colours (tempest3 PR #407,
`b1cb49c`: `colors` in `AgentScreen` and `AgentHistory`, with `TextColors`,
`StyleRun`, `TextStyle` and `TextColor`), and starting work from the phone
(PR #406, `45e9dca`, released in 0.62: features `launch` and
`create-worktree`, `LaunchOptions` and what it holds, `LaunchRequest`,
`CreateWorktreeRequest`, `StartReply`, and `requestId` in `Agent`), for
session 9.

Earlier: `79e1412` (Tempest 0.52.0, PR #178: live terminals), vendored
2026-12-20 in session 8; `16aa217` (Tempest 0.52.0, PR #147 `f6b726c`: reading and
answering an agent, a worktree's `title`, `vibe`), vendored 2026-12-20 in
session 7; `6616562` (Tempest 0.36.0, PR #81), vendored 2026-12-06 in
session 6; `1a32a9a` (Tempest 0.30.0), vendored 2026-12-03 in session 5.

`swift test` decodes every file in `fixtures/` (a test walks the folder, so
a new fixture is covered without a new test), and reproduces
`vector-pair.json` and `vector-auth.json`.

Updating it is a deliberate step, like upgrading a dependency. CLAUDE.md
says how.
