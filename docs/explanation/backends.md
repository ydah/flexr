# Backends

## `table`

The stable default. It stores DFA transitions by byte class and can apply row
compression. It is the clearest reference for semantics and is the comparison
target for `firstmatch`.

## `direct`

The stable dense-dispatch backend. It emits one flattened transition structure
and avoids retaining a second packed or row table. It can reduce lookup
overhead at the cost of artifact size and preserves the table backend's
leftmost-longest behavior.

## `auto`

The stable selection policy. At compile time it compares estimated dense bytes,
packed bytes, and lookup cost for each lexical-state machine. It selects `direct`
if states × byte classes exceed 16,384 slots in total, as they do with `\p{L}`,
because `direct` scans such tables faster. Standalone lexers always use `direct`,
because standalone `table` lexers have no fast loop. The effective backend is recorded
in the generated metadata.

## `firstmatch`

Stable compatibility behavior selected explicitly with `backend :firstmatch`.
Runtime and generated lexers select the first matching rule in source order,
even when a later rule could consume more text. `FLEXR-W010` reports potential
differences from longest-match backends. See
the [first-match compatibility record](../adr/20261122_stable_explicit_firstmatch.md#decision) for the decision.

## Acceleration and packing

Region acceleration and packed tables are representations, not semantic
backends. `accel` can be disabled for debugging or equivalence tests. Table
compression and packed Base64 output trade source size against loading cost.
The generated Ruby scanner uses the same loop for `direct` and packaged
`table` machines. The selection made by `auto` still determines the stored
representation.

For a retained String snapshot, a packaged `table` lexer can materialize
rows on first use when the sum of states × byte classes across its machines
fits in 16,384 slots. If 256 columns per state also fit, it caches those
byte-indexed rows for the scan loop. The extra rows use at most 128 KiB of
slots on 64-bit Ruby, plus array headers. Above 16,384 slots, the loop builds
a row when a scan first enters its state, so unused states take no memory.
The `direct` backend uses its existing flat table.

The loop selects the current lexical state after each action. When a scan
enters a state requiring backup memoization, it retries that match through
the memoizing scanner. Streaming input, parser expectations, recovery,
and resource guards retain their ordinary checks. For simple actions,
`tokens` collects tokens in batches. It leaves each token with an opaque action
to `next_token`, so that user code runs exactly once, and then continues the batch.
If fewer than about four tokens lie between such tokens, it stays with `next_token`.

Both loops check `^`, `$`, `\b`, and lookaround only at the last accepting state,
because a longer match wins. They leave a match whose conditions all fail to the
general scan. A lexer with lookahead uses the
loops only if the whole input fits in `max_lookahead_size`.

With trailing context, a shorter text can win, so the loops compare each accepting
state that the match passes. They leave a match to the general scan if it reads more
than 64 bytes of context, or if the context contains an anchor, `\b`, or lookaround.
Runtime lexers do the same with a limit of 256 bytes for each token.

Explicit `accel :strscan` also derives complete-token expressions from the DFA.
For each starting-byte branch, all accepting states must select the same rule.
The reachable graph may have self-loops but no other cycles, and every edge
must consume ASCII bytes. Outgoing byte sets are disjoint because they come
from deterministic transitions. A greedy self-loop cannot consume an exit
byte; greedy optional exits therefore find the longest accepted prefix without
adopting the original Ruby regexp's alternation priority. Unproven branches
fall back to DFA traversal.

Expression expansion is capped at 32 states per path and 4 KiB per expression.
Plans are shared by lexer instances through their compiled machine. Native
scans use `StringScanner#skip`, retaining byte lengths without materializing
matched text. The fast path is disabled for mutable or streaming input,
non-retained buffers, token/step/cancellation guards, anchors, trailing context,
and `firstmatch`. These restrictions preserve the DFA's boundary and resource
checks.


## Profile-selected whole-token expressions

`flexr generate --profile` can select additional whole-token expressions in
`accel :auto` mode. A starting byte needs at least two observed matches
averaging 384 bytes or more. The compiler groups UTF-8 transitions into
scalar ranges and requires every reachable accepting state to select the
same rule. It can lower a single-entry cycle with one internal successor
per state to greedy complete iterations and a longest accepting final
partial iteration.

The compiler compares the resulting ordered regexp against the
starting-byte DFA with the semantic diff engine. It also compares real
`StringScanner` scans on skeleton inputs and deterministic combinations of
those inputs. Regions with unbounded DFA backup, inconclusive comparisons,
or expressions outside the size bounds stay on the DFA. Default generation
and explicit `accel :strscan` retain their existing eligibility rules.

The generated scanner checks the UTF-8 validity of a frozen, retained input
once. Invalid UTF-8 uses the ordinary scanner, which keeps its byte-level
error and recovery behavior.
