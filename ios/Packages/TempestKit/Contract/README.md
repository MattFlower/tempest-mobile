# Vendored companion API contract

The JSON Schema (`v1.json`) and recorded fixtures (`fixtures/`) from
tempest3's `crates/tempest-companion/schema/`, copied unchanged at a pinned
Tempest version. The phone is built against this copy, never against
whatever tempest3 has today.

| | |
|---|---|
| tempest3 commit | `6616562` (Companion: everything the sidebar shows, PR #81) |
| Tempest version | 0.36.0 (`Cargo.toml` at that commit; the API guide calls what it added "from 0.37", the release it goes into) |
| Vendored | 2026-12-06, session 6 |

Earlier: `1a32a9a` (Tempest 0.30.0), vendored 2026-12-03 in session 5.

`swift test` decodes every file in `fixtures/` (a test walks the folder, so
a new fixture is covered without a new test), and reproduces
`vector-pair.json` and `vector-auth.json`.

Updating it is a deliberate step, like upgrading a dependency. CLAUDE.md
says how.
