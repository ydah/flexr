# ADR: Record required capabilities and packed tables in artifact schema 3

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20261122_ruby_34_minimum.md / Decision](20261122_ruby_34_minimum.md#decision), [20260809_what_pure_ruby_means.md / Decision](20260809_what_pure_ruby_means.md#decision), [Artifact schema 3 implementation record](../implementations/20261205_artifact_schema_3.md)

## Context

A non-standalone generated file passes a payload to
`Flexr::Generated.install_compiled!` and runs on the runtime that the
application installed. flexr 2.3.0 writes artifact schema 2 for runtime ABI 2.
`Generated.validate_artifact!` compares the schema, runtime ABI, and Unicode
versions and raises `FLEXR-E020` on a mismatch.

Features added during 2.x were checked separately. `Generator#generate_static`
in 2.3.0 could insert fifteen guard lines before the payload, one per feature,
such as
`Flexr::Generated.incompatible_artifact!("runtime does not support token channels") unless defined?(Flexr::Runtime::Channels)`.
A runtime reported only the first missing feature, and each new feature added
another guard to the generator. `Flexr::Capabilities.derive` already names the
features that a lexer uses, but 2.3.0 artifacts list those names only in a
header comment that the runtime does not read.

Schema 2 stores rule metadata as an array of hashes that repeats every key for
every rule. Transition tables are Ruby array literals by default.
`--table-format packed` writes row-packed tables as Base64 strings of 32-bit
integers, and the `direct` backend's flattened table stays a Ruby literal in
both formats.

## Decision

Generated files use artifact schema 3 for runtime ABI 3. A replacement
implementation must preserve this payload contract.

- The `artifact` hash has `schema_version: 3`, `runtime_abi_version: 3`,
  `compiler_version`, `unicode_version`, and `capabilities`. `capabilities` is
  a sorted Array of the Symbols that `Capabilities.derive` returns, the same
  names as the `# capabilities:` header.
- The runtime rejects another schema or runtime ABI version with `FLEXR-E020`
  and a note that names the first differing field, for example
  `schema_version=2 (expected 3)`. It rejects recorded capabilities that it
  does not know or cannot provide with one `FLEXR-E020` that names all of them
  in recorded order, for example `missing capabilities: captures, channels`.
  The check does not load modules that are set to autoload. Generated files
  contain no per-feature guards.
- `rules` is a Hash of columns with one Array per field and one entry per
  rule. `index`, `patterns`, `pattern_conditions`, `trailing`, `action`,
  `states`, `bol_only`, and `end_anchor` are always present. Other fields are
  present only when a rule uses them, with `nil` for the other rules.
- `--table-format packed` is the default. A packed table is a Hash with
  `encoding: :base64` and `bits: 16` or `bits: 32`. Each array is a Base64
  string of little-endian signed integers of that width, and `-1` marks a
  missing transition. The generator uses 16 bits when every value fits. The
  `direct` backend keeps one flattened table, `nxt` with its `classes` count,
  and the format applies to that table in the same way. `--table-format
  literal` writes the same tables as Ruby arrays.
- Output bytes depend only on the specification, the options, and the flexr
  version, not on the time zone, locale, or operating system.
- Standalone files embed a runtime generated for the artifact and do not run
  the capability check.

## Out of scope

- A `flexr check` mode that reports schema 2 migration findings is a separate
  change. Its owner has no record yet.
- Splitting the runtime so that generated lexers do not load the compiler is a
  separate change. This decision only requires that the capability check does
  not trigger autoloads.
- Packing the accept tables and the other DFA arrays. The owner is undecided.
- Reading packed tables from a native scanner. The owner is undecided.

## Alternatives considered

Keeping the per-feature guards would have kept schema 2. A runtime would still
report only the first missing feature, and the generator would gain a guard
for each new feature.

Raising the runtime ABI for each new feature would reject every older
artifact, including artifacts that do not use the feature.

Keeping literal tables as the default avoids decoding at load time. The
16-bit Base64 encoding produced smaller files than literals for every example
measured, for example 48,029 instead of 70,867 bytes for the SQL example.
Compiling and decoding them took less time than compiling the literals of the
large examples. Loading was at most 0.02 ms
slower for small examples and faster for larger tables, as the implementation
record shows.

Base64 of 32-bit integers alone, the 2.3.0 packed encoding, produced larger
files than literals: 77,803 instead of 70,867 bytes for the SQL example, 28,104
instead of 25,066 bytes for the JSON example with the `direct` backend, and
717,265 instead of 501,905 bytes for a 600-keyword `direct` lexer.

Raw binary strings would make generated Ruby source depend on its encoding
comment and on tools that handle non-ASCII bytes. Base64 keeps generated files
ASCII. `Marshal` data depends on the Ruby version and is unsafe to load from a
file that is not trusted.

## Consequences

Users regenerate non-standalone schema 2 files. A flexr 2.3.0 runtime rejects
schema 3 files with `FLEXR-E020` and the note `schema_version=3 (expected 2)`,
so regenerated files must be deployed with the runtime that reads them.
Standalone files keep loading because they embed their runtime.

A runtime that does not know a recorded capability reports its name instead of
reading a payload that it cannot interpret.

Loading decodes each Base64 table once. The decoded arrays hold one slot per
entry, as literal arrays do, and the Base64 strings are not retained after
loading. Generated table diffs are Base64 strings unless
`--table-format literal` is used.
