# ADR: Keep native DFA scanning opt-in

- Status: Accepted
- Decision date: 2026-12-05
- Related: [20260809_what_pure_ruby_means.md / Decision](20260809_what_pure_ruby_means.md#decision), [20260809_accel_not_scanner.md / Decision](20260809_accel_not_scanner.md#decision)

## Context

Flexr 2.3's generated and runtime scanners use the same byte transitions,
longest-match rule ranking, and Ruby action contract. A CRuby extension can
use that DFA to scan long inputs and materialize common token streams while
keeping the build dependency outside the standard Flexr gem.

## Decision

Amend the Ruby deployment boundary to allow the separate `flexr-native`
gem. The default runtime and standalone artifacts remain deployable with
Ruby and its standard library. Prism continues to read specifications
during generation.

Applications activate `flexr-native` 0.1.0 on CRuby with
`require "flexr/native"` and can disable it with `Flexr.native = false`.
`Flexr::Native::Table` owns an immutable copy of a validated little-endian
table, which can be shared across Ractors. Its scanner preserves the DFA's
winning rule and exclusive byte offset.

The generation hook in `flexr/native/generator` records simple action
descriptors. A fresh generated array lexer can materialize a full token
stream with these descriptors while preserving its cursor and last lexeme.
The Ruby scanner handles context-sensitive rules, resource guards, opaque
actions, recovery, and invalid input. Generated artifacts still run with
the pure Ruby gem alone.

## Alternatives considered

Bundling C in the standard gem would require a compiler in deployments that
can use the Ruby scanner. Keeping acceleration in Ruby alone would avoid
maintaining native code and leave token materialization in the Ruby
per-token loop.

## Consequences

The standard Ruby gem and its deployment requirements stay the same. The
native gem adds a C build and a separate bounds and differential test suite.
Native throughput depends on how much work the generated action descriptors
can cover.
