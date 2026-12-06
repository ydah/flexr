# ADR: Select verified regexp scanning from a generation profile

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20261122 explicit whole token acceleration](20261122_explicit_whole_token_acceleration.md)

## Context

StringScanner runs Ruby's ordered regexp engine. A DFA scanner instead selects the longest eligible match and breaks ties using rule priority. Replacing one with the other can change token boundaries.

## Decision

A profile may select a scanner only for a deterministic region whose endpoint and winning rule have been verified against the DFA. Retain the DFA path for all other regions and execution conditions.

## Consequences

A profile can change speed and generated code size. A failed equivalence check must leave tokenization available through the original scanner.
