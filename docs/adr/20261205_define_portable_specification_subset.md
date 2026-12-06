# ADR: Require equivalent token streams for portable specifications

- Status: Proposed
- Decision date: 2026-12-05
- Related: [CLI portability check](../reference/cli.md#check-portability)

## Context

A target outside Ruby can interpret flexr transition tables. It cannot
execute arbitrary lexer callbacks with Ruby's behavior. Callers need to
know whether the same specification keeps its token kinds, positions,
text, and values when they switch targets.

## Decision

Classify portability from the compiled byte tables and the statically
known effects of each rule. Support rules whose transitions and predicates
the target can run. Include declarative channels, keyword remapping,
shortest-match states, and EOF emissions in that contract.

Lower value expressions only when their operation and operands have a
defined equivalent in the target. Report `FLEXR-E038` at the source location
when a rule needs a Ruby-only operation.

## Alternatives considered

An export that omits computed values can reproduce coloring and still
change a parser's input. Requiring exact values keeps the portability
result usable for lexers that feed parsers.

## Consequences

`check --portable` can find Ruby-specific constructs before generation.
Adding an operation to the subset requires defining its portable value or
state effect and checking it against Ruby.
