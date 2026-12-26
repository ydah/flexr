# Tagged DFA programs for named captures

The recognition DFA can accept the same token body through capture paths
with different subgroup boundaries. For example, swapping the alternatives in
`(?<head>a|aa)(?<tail>a+)` changes the capture split on `aaa`. The public
contract defines the selected token body and Ruby's subgroup precedence.
[Named capture ADR](../adr/20261122_named_captures_of_selected_rule.md#decision)

The tagged compiler records group boundaries on ordered epsilon paths. The
deterministic program delays a write until the following byte selects a
surviving path. At an accepting endpoint it applies the remaining writes to
the chosen path. Register transfers copy from the previous state before
writing the next state. A cursor can take a capture snapshot at a provisional
endpoint and continue scanning.
[A closer look at TDFA](https://arxiv.org/abs/2206.01398)

The cursor returns half-open byte ranges for the selected body. An unmatched
group has a nil range. A group that matched no bytes has an empty range.
The compiler and cursor can be tested independently of the lexer scan loop.
Ruby retains a named group's last capture when a later repetition skips it.
For duplicate names, Ruby uses the highest-numbered participating group.
The compiler also records whether a zero-byte iteration changed a capture.
Ruby uses this state when deciding whether to continue a nullable repeat
and when a group can keep a prior value.
[Ruby regexp interpreter](https://github.com/ruby/ruby/blob/master/regexec.c)

The compiler returns a program or a reason it could not construct one.
It bounds the deterministic graph, register bank, and intermediate compiler
work. Contextual assertions and nullable repetitions with larger bounds return
explicit reasons that the scanner can use to keep replay.

The compiler tests compare ranges with the anchored reference expression used
by capture replay. They cover ordered alternatives and repetitions, duplicate
names, empty and absent groups, UTF-8 and binary byte offsets, and snapshots
at successive accepting endpoints. The fixed seed covers both accepted and
rejected complete bodies.

```sh
bundle exec rspec spec/tagged_capture_programs_spec.rb
```

## Lexer scans

Through Flexr 4.4.0, scanners updated the tag registers for each byte. Every token of
a lexer with named captures paid for that, also if its action did not read
them, and the lexer could not use the fixed-source loop. The measurements at
the time already showed that replay was faster: 87 to 90 milliseconds for one
group around a word, and 94 to 119 for two groups.

The scanners now record only the winning pattern. When an action calls
`captures`, the lexer matches the body again with the anchored reference
regexp. `Regexp.linear_time?` tells the compiler whether Ruby can do that
without exponential backtracking. The compiler builds a tagged program only
if it cannot, and the lexer then runs the cursor over the body. Both read the
bytes as they are at that time, so an action that edits the input first gets
captures of the edited text.

Generated rules store compact runs of equivalent byte classes for tagged
patterns. Standalone artifacts with those programs include the cursor and
loader. The artifact field is optional. Artifacts from older versions call the
former tracking method only if the runtime defines it, so they use this path too.

## Trailing context

Each accepted body can start a `followed_by:` DFA at its end. The scanner
stores that byte offset as a tag and advances the active trailer states
alongside the body DFA. When paths from the same rule and starting line
condition reach the same trailer state, their future matches are equivalent.
Keep the later body offset and its capture registers so the scanner can
return the longest body when the total match lengths tie.

The scanner only consumes the selected body. Trailing bytes contribute to
rule selection and stay in the input for the next token. Flexr uses the
per-body matcher for inputs with custom byte access, while the input can
grow, or when a step limit or cancellation callback is active. It also uses
that matcher if the remaining bytes could exceed the token or lookahead
limit.
