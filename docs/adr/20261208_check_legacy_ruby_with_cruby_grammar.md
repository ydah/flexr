# ADR: Check legacy Ruby syntax with tables built from CRuby grammar

- Status: Proposed
- Decision date: 2026-12-08
- Related: [Require the parser gem only when generating for legacy Ruby](20261205_make_legacy_ruby_parser_optional.md)

## Context

Flexr checks both the lexer specification and the generated standalone source when targeting Ruby 2.5 or 3.0. The previous check required a second parser on the generator host. Prism checks the generator's Ruby syntax. It offers version modes beginning with Ruby 3.3.

## Decision

Load Syntrix when the generator selects a legacy target. Syntrix uses Prism tokens with tables built from the target CRuby release. Pass the first error diagnostic to `FLEXR-E035` and use its byte offsets for source diagnostics. Report `FLEXR-E037` if Syntrix is missing.

## Consequences

Legacy generation requires Syntrix on the generator host. Existing standalone artifacts retain the embedded runtime. CI uses Ruby 2.5 and 3.0 to verify that new artifacts compile, load, and produce equivalent tokens.
