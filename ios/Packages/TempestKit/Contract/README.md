# Vendored companion API contract

The JSON Schema (`v1.json`) and recorded fixtures (`fixtures/`) from
tempest3's `crates/tempest-companion/schema/`, copied unchanged at a pinned
Tempest version. The phone is built against this copy, never against
whatever tempest3 has today.

| | |
|---|---|
| tempest3 commit | `1a32a9a` (Merge pull request #40, companion pairing) |
| Tempest version | 0.30.0 |
| Vendored | 2026-12-03, session 5 |

`swift test` decodes every file in `fixtures/` (a test walks the folder, so
a new fixture is covered without a new test), and reproduces
`vector-pair.json` and `vector-auth.json`.

Updating it is a deliberate step, like upgrading a dependency. CLAUDE.md
says how.
