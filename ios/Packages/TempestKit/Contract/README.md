# Vendored companion API contract

The JSON Schema (`v1.json`) and recorded fixtures from tempest3's
`crates/tempest-companion/schema/`, copied at a pinned Tempest version.
Empty until session 5 vendors the first copy. Updating it is a deliberate
step, like upgrading a dependency: record the Tempest version it came from
here, and keep every fixture decoding in `swift test`.
