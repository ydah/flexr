# ADR: Allow candidate rejection only before lexer effects

- Status: Proposed
- Decision date: 2026-12-05
- Related: `20260809_leftmost_longest.md`, `20261122_parser_token_expectations.md`, `20261124_reuse_lexing_across_input_edits.md`, `20261124_verify_parallel_lexer_joins.md`, `20261124_compare_selected_lexer_rules.md`

## Context

Flex lets an action call `REJECT` to continue with the next-ranked match from the same start.
The [flex manual](https://westes.github.io/flex/manual/Actions.html) runs that match after the effects of the rejecting action have occurred.
Flexr actions emit tokens, change lexical states, move the cursor with `less`, queue included input, delegate captures, and consume delimiters.
If one of these effects ran and then the lexer switched to another candidate, the caller would see effects from a match the lexer discarded.

The [REJECT probe in the performance log](../perf-log.md#reject) showed three open points.
The action contract had to say which effects block rejection.
Retry work had to be bounded: recording every acceptance took 1,026 entries for 1,024 `a` bytes.
Streaming input had to stay within the retention a normal scan needs.
`expect:` filters rules before an action runs, so it cannot replace rejection.

## Decision

`Flexr::Lexer#reject!` abandons the current match and runs the action of the next candidate at the same start position.
A candidate is a (rule, end position) acceptance from the lexical state's DFA.
Candidates rank as [longest match](20260809_leftmost_longest.md) does: total length including trailing context, then `priority:`, then rule order.
For one rule with equal total lengths, the longer body ranks first.
Each candidate runs at most once.
[Parser expectations](20261122_parser_token_expectations.md) and `after_token:` filters apply to candidates.
After the last candidate, the start byte is unmatched input.

The lexer counts effects while an action can still reject.
The effects are `emit`, `echo`, `error!`, `push`, `push_state`, `pop`, `pop_state`, `begin_state`, `state=`, `less`, `more`, `push_input`, `delegate`, `scan_until`, and `scan_until_line`.
`reject!` after an effect raises `Flexr::RejectAfterEffectError`, a `Flexr::Runtime::RejectError` with code `FLEXR-E013`.
An effect that runs while `reject!` leaves the action raises the same error.
Once raised, the error is raised again by the next effect or when the action returns, so rescuing it does not let the lexer continue.
Changes made in Ruby, such as instance variables, application objects, and IO, are the caller's responsibility, as they are for `pure_actions: true`.

A rejection replays the DFA from the token start to the rejected match's total end.
No lower-ranked candidate can end later, so the replay reads no input beyond the rejected match.
The replay counts toward `max_steps` and `cancellation`.
`max_reject_candidates:` (default 4,096) bounds the candidates one rejection ranks.
Exceeding it raises `Flexr::Runtime::RejectLimitError` with code `FLEXR-E013` before another candidate is recorded.

Flexr enables the action wrapper and candidate replay only in lexical states whose rule blocks call `reject!`.
A rule declared for `:initial` also covers inclusive states.
`option :reject` enables every state for calls through helper methods.
Generated artifacts record the enabled states.

`firstmatch` specifications that call `reject!` fail to compile, because Ruby regexp order does not rank alternatives by length.
Incremental documents rescan these lexers in full, even with `pure_actions: true`.
Parallel scanning uses the serial path.
`flexr diff` reports each enabled state as inconclusive.

## Out of scope

Rejection in `match: :shortest` states and EOF actions raises `Flexr::Runtime::RejectError`.
The owner of shortest-match rejection is undecided.

## Alternatives considered

Flex semantics run the next candidate after the rejecting action's effects.
That would let a discarded match emit tokens or change states, and generated and runtime lexers would have to agree on partially applied effects.

Restoring a checkpoint after an effect would undo lexer state but not tokens already returned through callbacks, delegated scans, or caller-visible Ruby changes.

Recording the whole acceptance history during every scan would charge lexers that never reject.
Replaying only after a rejection keeps ordinary scans unchanged.

A smaller default limit of 1,024 would reject the 1,026 candidates of a 1,024-byte run with three accepting rules.
On Ruby 3.4.13 (arm64-darwin25), `benchmark/reject_candidates.rb` measured about 2.6 µs and 8 allocated objects per candidate when every candidate rejects.
The flex manual's word-count example ranked at most 5 candidates per rejection over the repository's Ruby sources.
At 4,096, the worst token costs about 11 ms on that machine.

## Consequences

Specifications migrated from flex can keep `REJECT` logic when it runs before effects.
Tokens, lexical states, and input positions never reflect a discarded candidate.
Lexers that enable `reject!` wrap actions in enabled states, which costs throughput even when nothing rejects.
Incremental reuse and parallel scanning lose their speedups for these lexers.
Static comparison cannot prove equivalence for enabled states.
