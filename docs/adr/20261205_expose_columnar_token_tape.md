# ADR: Expose token kinds and byte ranges through a token tape

- Status: Proposed
- Decision date: 2026-12-05

## Context

Parsers and editors often need the kind and extent of each token. Building a value, location and token object for every match costs allocations even when the consumer discards them.

## Decision

Expose Lexer.tape with integer type IDs and half-open byte ranges into an input snapshot. Support lazy lookup of text and locations, preserve action-produced values, and materialize the existing token representation with to_tokens.

## Consequences

Callers may retain a tape after mutating their input. Retaining a tape also retains its input so that text remains available.
