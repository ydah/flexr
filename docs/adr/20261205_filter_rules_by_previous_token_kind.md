# ADR: Filter candidate rules by the previous default-channel token

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20261122_parser_token_expectations.md](20261122_parser_token_expectations.md), [20261122_classify_keywords_after_matching.md](20261122_classify_keywords_after_matching.md), [20261122_capture_delegation.md](20261122_capture_delegation.md), [20261122_post_lexical_indentation.md](20261122_post_lexical_indentation.md), [20261124_scope_regexp_left_context.md](20261124_scope_regexp_left_context.md), [20261124_compare_selected_lexer_rules.md](20261124_compare_selected_lexer_rules.md)

## Context

A slash can begin a regexp literal or denote division.
The type of the token before the slash decides which one the source means.
[`expect:`](20261122_parser_token_expectations.md#decision) solves this only when a parser drives the lexer.
Tokenizers, highlighters, and incremental editors have no parser state, but they can still see the previous token.
Comments and whitespace between the two tokens must leave the choice unchanged.

## Decision

`rule` accepts `after_token:` (an allow list) or `not_after_token:` (a deny list), but not both.
Each list holds Symbols, and a `nil` element names the start of input.
The filter removes ineligible rules before rule selection, at the same stage as `expect:`.
When both apply, a rule must pass both.
Longest match, `priority:`, and source order then rank the remaining rules.

The previous token is the last token the lexer produced on the default channel, counting tokens that are still queued.
Skipped input and other channels do not change it.
Its type is the type the lexer returns:

- A keyword table remaps the type first.
- A delegated capture counts as its last returned token, or the parent's token when the parent action also emits one.
- `indentation` counts `NEWLINE`, `INDENT`, and `DEDENT`. A rule matched while an `INDENT` or `DEDENT` is pending sees that type, because the layout token precedes the matched token in the stream. A `NEWLINE` that indentation drops on a blank line or inside brackets does not count.
- A recovered `:error` token counts. A token typed `nil` is an ordinary token, not the start of input.

`push_input` starts the pushed input at the start of input and restores the parent's previous token when the parent resumes.
This matches the per-source scope of [regexp left context](20261124_scope_regexp_left_context.md#decision).
`seek` also resets the previous token to the start of input.

`Runtime::TokenFilters::Table` groups the start of input, each named type, and all other types into contexts.
Kinds that enable the same filtered rules share a context.
Each lexical state keeps one DFA.
For each context, `Runtime::TokenFilters::DFAView` presents that DFA with the ineligible acceptances removed, so runtime, generated, and standalone scanners rank only eligible rules.
Checkpoints, incremental `Boundary` values, and parallel joins include the context.

Static checks follow the same model.
If the class declares `emits` or `keywords`, a filter type must be declared, emitted by a rule, `:error`, or an indentation type; otherwise compilation fails with `FLEXR-E018`.
When every default-channel rule states its types, `FLEXR-W026` reports a rule that no possible previous token makes eligible.
`flexr diff` compares each lexical state after each previous token kind.

## Out of scope

Counting a trivia channel as the previous token is undecided.
Profile-guided generation (`--profile`) and Rouge export reject these filters, because neither can express a choice that depends on the previous token.
A `next_token` override that renames tokens after the scan does not change the previous token.

## Alternatives considered

Building one DFA per lexical state and context would multiply construction time and table size by the number of contexts, even though the transitions are identical.
Tracking the token that the outermost `next_token` returns would miss scans that `indentation` and channel handling perform inside one call.
Treating INDENT and DEDENT as arriving after the matched token would make those types unobservable, because indentation emits them only before a token.

## Consequences

Lexers can separate division from regexp literals and similar cases without a parser.
A masked rule still extends the DFA walk, so filtered scanning can read past the eligible winner.
Parallel workers start each chunk at the start of input, so the coordinator joins a worker only after the contexts agree and otherwise rescans serially.
Lexers without filters do not include `Runtime::TokenFilters`, and their generated sources are unchanged.
