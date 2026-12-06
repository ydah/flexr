# ADR: Generate a self-contained ECMAScript lexer from portable specs

- Status: Proposed
- Decision date: 2026-12-05
- Related: [Portable specifications](20261205_define_portable_specification_subset.md)

## Context

Browser and Node.js callers need a lexer that preserves the source spec's
selection rules and values. Regenerating native JavaScript regular expressions
could introduce differences in rule priority, Unicode behavior, and match
length.

## Decision

Emit one ECMAScript module with packed byte transition tables, acceptance
predicates, value operations, and an embedded scanner. Expose byte offsets on
tokens and compute UTF-16 positions on demand. Use the same artifact in
Node.js and browsers.

## Consequences

The module carries the runtime code it needs. The conformance check compares
the artifact against generated Ruby using the same specification and inputs.
