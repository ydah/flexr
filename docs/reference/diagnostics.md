# Diagnostics catalog

Diagnostics have a code, severity, message, optional location, help, and note.
Use `flexr check SPEC --format json` to consume the structured form.

## Source context in human output

When a diagnostic has a source range, human output includes the file, line,
column, source line, and carets. For example, given `lexer.flexr`:

```text
%%
[a-z]+  skip
if  skip
%%
class Lexer < Flexr::Lexer
end
```

`flexr check lexer.flexr --color never` prints:

```text
warning[FLEXR-W001]: rule /if/ is unreachable (shadowed by rule /[a-z]+/)
  --> lexer.flexr:3:1
  |
3 | if  skip
  | ^^^^^^^^
  help: remove it, reorder the rules, or make its language distinct
  note: example: "if" selects rule /[a-z]+/ (same length, earlier rule wins)
```

Line and column numbers are one-based. Columns count characters rather than
UTF-8 bytes. A multiline range shows its first source line; an empty range
gets one caret. Tabs are preserved, but wide or combining characters can make
caret alignment differ from terminal display widths.

Source ranges are available for:

- Rule-file syntax errors (`FLEXR-E010`).
- Invalid rule patterns, trailing context, or token filters (`FLEXR-E018`).
- Rule compilation errors, including empty matches (`FLEXR-E005`), repetition
  limits (`FLEXR-E007`), misplaced anchors (`FLEXR-E009`), and unsupported regexp
  constructs (`FLEXR-E014`), including errors in trailing context.
- Rule warnings: `FLEXR-W001`, `FLEXR-W003`, `FLEXR-W010`, `FLEXR-W012`,
  `FLEXR-W013`, `FLEXR-W014`, `FLEXR-W027`, `FLEXR-W028`,
  `FLEXR-W029`, `FLEXR-W030`, and `FLEXR-W031`.
- Rule overlap information: `FLEXR-I001`, pointing to the lower-ranked rule.
- State and specification diagnostics: DFA state limits (`FLEXR-E006`), empty
  states (`FLEXR-W002`), large transition tables (`FLEXR-W011`), and slow DFA
  construction (`FLEXR-W016`).

Rule diagnostics highlight the complete rule declaration. `FLEXR-W010` points
to the later rule in the reported pair. It reports a pair only when the earlier
rule can match where the later rule would win under longest match. `FLEXR-W014` points to the first rule
emitting the undeclared token, with one warning per token.

Compiler diagnostics identify rules by their patterns rather than numeric
indices. Regexp options, quoted strings, arrays of patterns, and `followed_by:`
context are preserved in these labels. For longest-match specifications without
trailing context, `FLEXR-W001` also names the patterns that shadow the unreachable
rule; otherwise, its example identifies the verified winner. `FLEXR-E006` lists
the patterns in the state being compiled. String trailing context is shown as
its compiled literal regexp. These labels also appear in JSON messages and when
source ranges are unavailable.

A rule that names several states, such as `<A,B>x`, gets one `FLEXR-W001`, and only if
it is unreachable in all of them. A rule after `^x` or `x$` is reachable if it wins where
the anchor fails.

`FLEXR-W001` notes include a shortest nonempty input, measured in bytes, and
the rule selected for that input. Examples for named lexical states
include the state name. Control characters and binary bytes are escaped, and
the same note is preserved in JSON and generated artifacts.

For `firstmatch`, the candidate is checked with the scanner's regexp matcher
without running actions. The note identifies the first rule selected and its
matched byte count, which can be shorter than the example input. For example,
`"ab"` can select an earlier `/a/` rule with a one-byte match.

For states using trailing context, the candidate includes the shortest trailing
input and is checked using the active rules. Longest-match states compare
the combined body and lookahead length. Shortest-match states choose the
shortest body with eligible trailing context. `firstmatch` uses rule order.
The note separates consumed bytes from lookahead bytes. For example, two rules
with body `/a/` and trailing context `/b+/` produce this note with backend `table`:

```text
example: "ab" selects rule /a/, followed_by: /b+/ (longest total match, then rule order; matched 1 byte, looked ahead 1 byte)
```

If a checked candidate selects the supposedly unreachable rule in any lexical
state, W001 is omitted for that rule. No rule actions run during these checks.
An example is omitted when the candidate is empty, invalid in the specification's
encoding, or cannot be confirmed by the matcher. This includes trailing patterns
that the runtime cannot compile. Candidate generation does not search for an
alternative if anchor or encoding checks reject the shortest candidate.

`flexr check` and generation also find `firstmatch` rules that an earlier rule
always hides, such as `==` after `=`. A `firstmatch` class compiled at runtime
skips this search.

Static DSL errors highlight the offending DSL call. Unresolved expressions
point to the expression instead; ambiguous lexer selection points to the
second lexer class containing DSL calls.

State diagnostics point to the first declaration of the affected state.
`FLEXR-E006` identifies the state being compiled, while `FLEXR-W011` identifies
the state with the largest transition table. The implicit `initial` state
and the total construction time (`FLEXR-W016`) point to the lexer class.

Rules and states created directly through the runtime DSL do not carry source
ranges. Diagnostics without ranges, or whose source cannot be read, retain
the message, help, and note without a source excerpt.

For direct rendering, pass the matching source text and optional file path to
`DiagnosticSet#render(source: source, path: path)`. Without a path, the label is
`(source)`. JSON output keeps `location` as a pair of byte offsets with an
exclusive end; source excerpts are not added to JSON.

An unmatched-input diagnostic with DFA continuation data (`FLEXR-E000`)
marks the unexpected input or the EOF insertion point. See
[DFA continuations](errors.md#dfa-continuations) for the repair byte offset
and shortest suffix.

Other runtime input diagnostics (`FLEXR-E003`, `FLEXR-E012`, `FLEXR-E013`,
and `FLEXR-E021` through `FLEXR-E027`)
use `[byte_pos, byte_pos]` to mark their reported position in the original
input. Guard notes identify the affected rule by its pattern when available,
using the same labels as compiler diagnostics. Pass the complete input to
`DiagnosticSet#render` to show its line and caret; see
[errors and recovery](errors.md). These offsets remain absolute
when a streaming buffer discards consumed input. If the CLI reports a runtime
input failure, it reads the error's `filename` for context, preserving the
input's original line endings. To bound memory use while reporting input
failures, the CLI omits excerpts for input files larger than 64 KiB. An absent
or unreadable input file also produces the diagnostic without an excerpt.

## Errors

Incompatible generated artifacts (`FLEXR-E020`) identify the start of the file
that installs the artifact, when that file exists. Direct installation calls
without a readable caller file still report the regeneration guidance. A
version mismatch names the first differing field in the note, for example
`schema_version=2 (expected 3)`. When the runtime lacks capabilities that the
artifact records, the message and the note, for example
`missing capabilities: captures, channels`, name all of them in recorded order.

| Code | Meaning | First fix to try |
|---|---|---|
| `FLEXR-E000` | Input could not be scanned | Use the continuation hint when available |
| `FLEXR-E001` | Regexp syntax is malformed | Correct the regexp syntax |
| `FLEXR-E003` | A state name is undefined | Declare the state before entering it |
| `FLEXR-E005` | A rule can match an empty string | Make it consuming or opt into `allow_empty_match` |
| `FLEXR-E006` | DFA state limit exceeded | Raise `max_dfa_states` or split rules |
| `FLEXR-E007` | Bounded repetition exceeds 1000 | Use a smaller bound or split the rule |
| `FLEXR-E009` | A pattern value begins with `^` | Use the anchored regexp directly as a rule pattern |
| `FLEXR-E010` | Rule-file syntax is invalid | Check the named directive, rule or section boundary |
| `FLEXR-E011` | Encoding is not UTF-8 or binary | Change `encoding` |
| `FLEXR-E012` | Runtime token exceeded the size limit | Raise `max_token_size` or split the token |
| `FLEXR-E013` | `reject` is not supported, or `reject!` ran after an action effect, outside a rule action, without `option :reject`, with `firstmatch`, or with more than `max_reject_candidates` candidates | Use `reject!` before any effect in a longest-match lexer, raise the candidate limit, or use states and `less` |
| `FLEXR-E014` | Regexp construct is not DFA-compatible | Follow the diagnostic alternative |
| `FLEXR-E018` | A rule pattern, trailing context, channel, priority, `emits:`, `after_token:`, or `not_after_token:` annotation is invalid | Check the accepted values for the option named in the diagnostic |
| `FLEXR-E020` | Generated artifact metadata is missing or incompatible, or the runtime lacks a recorded capability | Regenerate with the installed flexr version |
| `FLEXR-E021` | An action or state cycle made no input progress | Consume input or break the state cycle |
| `FLEXR-E022` | The retained streaming buffer is too large | Shorten tokens, raise the limit, or disable retention |
| `FLEXR-E023` | Runtime work exceeded `max_steps` | Raise the limit or simplify the specification |
| `FLEXR-E024` | An assertion or trailing context exceeded its lookahead limit | Bound the context or raise the limit |
| `FLEXR-E025` | The lexical state stack overflowed | Remove recursive pushes or raise the limit |
| `FLEXR-E026` | A cancellation callback stopped lexing | Resume with a new lexer when ready |
| `FLEXR-E027` | An error callback returned an unknown action | Return `:skip`, `:raise`, `:token`, or `:halt` |
| `FLEXR-E028` | A keyword spelling or declaration is invalid, or the default-channel base rule cannot consume the full spelling | Correct the spelling or widen a default-channel rule declared with the base `emit:` type |
| `FLEXR-E029` | A pattern operation has an empty language | Review the operands or the terminator |
| `FLEXR-E036` | `flexr export` cannot represent a rule in the target, or the target would select a different match | Rewrite the rule at the location, using the witness input when one is given |
| `FLEXR-E037` | The generator needs Syntrix 0.1.1 or later for `--target-ruby`, `--isolate-runtime`, or `__END__` | Add `gem "syntrix", "~> 0.1.1"` to the generator's Gemfile and run `bundle install` |
| `FLEXR-E038` | A construct is outside the [portable subset](cli.md#check-portability) | Use a portable construct or keep the lexer in Ruby |
| `FLEXR-E039` | An action or the Ruby section has a Ruby syntax error (`flexr check`) | Correct the Ruby code at the reported line |

### Pattern operations

An empty intersection or difference reports `FLEXR-E029` at the rule.
The diagnostic gives examples from the operand languages when they have
matches. A difference between disjoint operands reports `FLEXR-W021`
with an example accepted by the right operand.

`flexr stats` includes each evaluated DFA operation and its operand,
product, and result state counts. `FLEXR-W011` identifies a product that
visits at least 16 states and more than doubles the larger operand. The
`max_dfa_states` limit applies to operands, products, and the final DFA.

### Regexp rewrite help

For lazy `??` and `{n,m}?`, `FLEXR-E014`
shows a negated character class for unescaped, single-line quoted text:

```text
error[FLEXR-E014]: lazy or possessive quantifier is not supported by flexr
  help: for unescaped single-line quoted text, use a negated character class: rule(/"[^"\n]*"/); keep the action; removing lazy or possessive modifiers can change matches
```

For this form of quoted text, excluding the closing quote makes the match stop
at the first delimiter, so adjacent strings remain separate tokens. Escaped
quotes and multiline strings need a different pattern. Simply dropping a lazy
modifier can change which inputs match or how much text is consumed.

Flexr compiles `*?` and `+?` in the
[supported lazy forms](regexp.md#lazy-quantifiers). For any other `*?` or
`+?`, the help rewrites terminators of different lengths with a negative
lookahead:

```text
error[FLEXR-E014]: lazy quantifier outside a final repeat before terminators of one length is not supported by flexr
  help: for terminators of different lengths, rewrite rule(/x.*?(?:end|n)/) as rule(/x(?:(?!end|n).)*(?:end|n)/); keep the action; *? and +? are supported when the next character ends the repeat, or when only terminators of one length follow
```

The rewrite consumes a character only where no terminator starts, so it
stops where Ruby's lazy repeat stops. On `xend`, both match `xend`.
The rewrite can select a different terminator when one terminator is a prefix
of another, as in `(?:a|ab)`. Ruby tries `a` first, while longest match
selects `ab`.

Under `/i`, a lazy rule also reports `FLEXR-E014` when Ruby can match one
of its characters as several, or several as one. See
[case-insensitive lazy rules](regexp.md#case-insensitive-lazy-rules). The
help lists the one-character cases in a case-sensitive group:

```text
error[FLEXR-E014]: lazy quantifier where /i can fold one character to several is not supported by flexr
  help: Ruby's /i also lets `ss` match `ß`, but flexr folds case one character at a time; if the token does not need to match `ß`, rewrite rule(/x.*?ss/i) as rule(/x.*?(?-i:[Ssſ][Ssſ])/i); keep the action
```

When the prefix changes, the rewrite replaces `*?` with a negative
lookahead, such as `(?:(?!</(?-i:[Ssſ][Tt])yle>).)*` for
`%r{<style>.*?</style>}mi`. A class with more than eight cases gets help
without a rewrite.

Lazy quantifiers in pattern values and `followed_by:` show the lowering as
pattern algebra, such as `pattern('"') + (pattern(/.*"/) & upto('"'))`
for `/".*?"/`.

Flexr accepts an atomic group or possessive quantifier that
[matches like a plain one](regexp.md#atomic-groups). For any other, such as
`/(?>a|ab)c/`, the help shows an accepted form. Replacing the group with `(?:...)`
can change whether the rest of a pattern matches.

flexr expands a backreference such as `rule(/(a|b)\1/)` itself when the
capture has the [supported shape](regexp.md#backreferences). When a capture
has the supported shape but exceeds a size limit, the note names the limit: the
number of strings per capture, which `option max_backreference_expansion:`
can raise, 64 bytes per string, 256 combined alternatives, or the enumeration
work budget. For other backreferences, the help shows the same expansion
written by hand:
`rule(/(a|b)\1/)` or `rule(/(a|b)\k<1>/)` becomes `rule(/(?:aa|bb)/)` with the
same action. This accepts `aa` and `bb`, while rejecting `ab` and `ba`. If the
repeated text cannot be enumerated, split the rule into states and compare the
matched text in actions.

For a non-recursive subexpression call, the help shows
`rule(/(a|b)\g<1>/)` becoming `rule(/[ab]{2}/)` with the same action.
A call reuses the expression, not the previously captured text: this example
accepts `aa`, `ab`, `ba`, and `bb`. Recursive calls need a parser or a state
stack; they cannot be expanded by this example.

For the conditional example `rule(/(a)?(?(1)b|c)/)`, use `rule(/(?:ab|c)/)`
with the same action. The original matches `ab` when the optional `a` was
captured, or `c` otherwise. Other conditions need their own alternatives,
separate rules, or state checks.

Use `(?~X)` directly with a longest-match backend. `FLEXR-E014` recommends
that backend for an absence group in a `firstmatch` rule body. When the
excluded expression accepts the empty string, an unreachable rule may
report that the absence language is empty with `FLEXR-W001`. See
[absence groups](regexp.md#absence-groups) for the matching rules.

Inside a character class, `[\b]` matches backspace. The escapes `\A`, `\B`, `\G`, `\z`,
`\Z`, `\K`, `\g`, and `\X` inside character classes receive literal-character examples,
such as rewriting `rule(/[\A]/)` as `rule(/[A]/)` with the same action.

For `\G` at the start of a rule, rewrite `rule(/\Ga/)` as `rule(/a/)` and
keep the action. Every flexr rule already starts matching at the current
lexer position, including after earlier tokens. A `\G` inside a larger
pattern needs a separate rewrite.

For input without line feeds, `rule(/\Aa/)` can become `rule(/^a/)` with
the same action. This requires a guarantee about the entire input.
Ruby's `^` can also match after a line feed. Keep multiline input on
a state-based rule if it needs to distinguish the start of the source
from the start of a line.
[Ruby's line and string anchors](https://docs.ruby-lang.org/en/4.0/Regexp.html)

For the match-reset example `rule(/a\Kb/) { emit :B }` in `:initial`, the help
splits the prefix and suffix into separate rules:

```ruby
rule(/a/, followed_by: /b/) { begin_state :suffix }
state(:suffix) do
  rule(/b/) { begin_state :initial; emit :B }
end
```

The prefix is consumed only when `b` follows. The suffix rule returns to
`:initial` before running the original action, so `text` and the token location
cover only `b`. Keep the original action in place of `emit :B`, choose an unused
state name, and return to the original state when adapting the example.
Larger patterns and competing rules need a separate review; this is not an
automatic replacement for every `\K`.

For an unknown escape such as `\q`, use `rule(/q/)` only if `q` is the
intended literal character. Keep the original action and regexp options.
Inside a character class, `\1` matches the same control character as `\x01`.

A `Regexp.new` source such as `\c?` or `\c\x41`, without a fixed encoding,
changes meaning after Ruby matches a non-ASCII subject. For the DEL that the
regexp literal `/\c?/` means, the help rewrites `rule(Regexp.new('\c?'))` as
`rule(/\x7F/)`. Keep the action. For other escapes, write the hexadecimal code
of the intended byte. See
[control and meta escapes](regexp.md#control-and-meta-escapes).

## Warnings

| Code | Meaning | First fix to try |
|---|---|---|
| `FLEXR-W001` | Rule is unreachable or shadowed | Remove, reorder, or distinguish it |
| `FLEXR-W002` | Named state has no rules | Add rules or remove the state |
| `FLEXR-W003` | Trailing context has variable length | Make both parts fixed length |
| `FLEXR-W010` | `firstmatch` overlap may change semantics | Use the stable table backend |
| `FLEXR-W011` | Transition table is large | Use direct backend, compression, or split rules |
| `FLEXR-W012` | Trailing context cannot use region acceleration | Remove context or set `accel :none` |
| `FLEXR-W013` | Capturing group is treated as non-capturing | Use `(?:...)` |
| `FLEXR-W014` | Emitted token is not declared, in a lexer that uses `emits` | Add it to `emits` or accept the warning |
| `FLEXR-W016` | DFA construction took more than 0.5 seconds | Use generated mode for startup |
| `FLEXR-W017` | Grammar token is missing from `emits` | Declare and emit it, or remove it from the grammar |
| `FLEXR-W018` | Token in `emits` is missing from the grammar | Add a `%token` declaration, or `token` in Racc, or remove it from `emits` |
| `FLEXR-W022` | A competing rule shadows a spelling in a keyword table | Remove the redundant spelling or change the competing rule |
| `FLEXR-W023` | A lexical state has unbounded DFA backup | Inspect the example and eliminate the nonaccepting cycle where practical |
| `FLEXR-W024` | Two Lrama terminals tie at the winning match length | Inspect the example input and parser path |
| `FLEXR-W025` | The parser-state ambiguity check is incomplete | Inspect the reason in the diagnostic |
| `FLEXR-W027` | No possible previous token makes a filtered rule eligible | Name a type that a default-channel rule emits, or remove the filter |
| `FLEXR-W028` | A rule-file action enters a state that is not declared | Declare the state or correct its name |
| `FLEXR-W029` | The class body of a rule file sets up the lexer | Write a declaration such as `%token_kind struct`, or a rule |
| `FLEXR-W030` | A rule-file action uses `return` | Write `emit :TOKEN`, or `next` to leave the action |
| `FLEXR-W031` | A rule-file action is only a Symbol, such as `:ID`, so its text is skipped | Write `emit :ID`, or `skip` |
| `FLEXR-W032` | An action or a method assigns an instance variable that the runtime uses, such as `@buffer`, `@line`, or `@state` | Use another name |
| `FLEXR-W033` | A line such as `#.*  skip` in a rule file is a comment, not a rule | Write `\#.*` or `"#".*` |

`FLEXR-W028` reads `push_state`, `push`, `begin_state`, and `self.state =` with
a literal state name at the start of a statement, or after words such as `then`
and `else`, in rule and `<<EOF>>` actions.
It does not follow computed names or helper methods. Entering an undefined
state raises `FLEXR-E003` when the action runs.

`FLEXR-W029` reports calls such as `token_kind :struct` and `rule(...)` at the
first level of the class body. They work in a lexer written as a Ruby class. A
generated lexer loads its tables first, so there they raise
`Flexr::FrozenSpecificationError`.

An action is a Ruby block, so `return` raises `LocalJumpError` when it runs.
`FLEXR-W030` skips actions that contain a lambda or a method definition, where
`return` is valid.

`FLEXR-W032` reads assignments in the actions and in the instance methods of
the lexer class. It does not follow `instance_variable_set` or included modules.

`FLEXR-W033` reports only a `#` before a regexp that can match the empty string,
because a rule that is turned off with `#` can have any other form.

`FLEXR-E018` also rejects a rule that uses both `after_token:` and
`not_after_token:`. If the class declares `emits` or `keywords`, it rejects a
filter type that is not declared, emitted by a rule, `:error`, or an
indentation type. `FLEXR-W027` needs every default-channel rule to state its
types with `emit:` or `emits:`. Its note lists the possible previous tokens
and names filter types that appear only on non-default channels.

A rule in a binary lexer also reports `FLEXR-E018` if it contains a character
that UTF-8 encodes as several bytes.

`--warn all` includes `FLEXR-W023` for longest-match backends. Its note
shows the shortest prefix that visits a nonaccepting cycle after an
acceptance, followed by a byte sequence that can repeat in that cycle.
For `/a/` and `/a*b/`, the prefix is `"aa"` and the repeatable sequence is
`"a"`. The warning describes the rule-body DFA under the
[backup bounds](cli.md#commands) reported by `explain`.

Warnings are reported by `check` according to `--warn`. Use `--warn all`
to include the startup timing and DFA backup warnings. `--warn none`
suppresses warnings. `--warn-as-error` turns selected warnings into a failed
command.

## Informational diagnostics

`flexr check` reports `FLEXR-I003` when consecutive default-channel literal
rules can share the following default-channel identifier rule using `keywords`.
The rules must share a priority. The DFA must show that the identifier
accepts the full spellings without anchors in the same states.
`--warn none` hides this suggestion. `--warn-as-error` still permits checks
with informational diagnostics.

`flexr check --warn all` reports `FLEXR-I005` for named-capture patterns that
Ruby cannot match in linear time and that exceed the tagged DFA's state, work,
or register limit. Reading their captures can take exponential time.

`flexr check --warn all` reports `FLEXR-I007` for each rule regexp whose
[lazy quantifier](regexp.md#lazy-quantifiers) Flexr lowers. The note shows the
prefix, repeated character, and terminator taken from the regexp:

```text
info[FLEXR-I007]: lazy quantifier in /'.+?'/ stops at the first terminator
  note: lowered to `'` · `.` · ((`.`* · `'`) ∩ upto(`'`))
```

`flexr check --warn all` reports `FLEXR-I008` for each state in which some
characters start no rule. Input with such a character raises `Flexr::LexError`
there unless the lexer handles the error. The usual cause is a string or
comment state that leaves out its escape character:

```text
info[FLEXR-I008]: no rule in state :string starts with "\\"
```

The check looks only at the first character of a match. It does not report
matches that can fail later, such as an unfinished literal.

`flexr check --warn all` reports `FLEXR-I009` for each declared state that no
action and no code in the Ruby section names. Its rules never match unless
another file enters the state. The usual cause is a missing `push`:

```text
info[FLEXR-I009]: nothing in this file enters state :comment
  help: enter it with push :comment in an action, or remove it
```

`flexr check --target 3.0` includes `FLEXR-I006` with the artifact schema and
runtime ABI requirements. Flexr 3.0 rejects removed options while reading
the specification. See the
[v3 migration guide](../migration-v3.md).

`check --warn all` also reports `FLEXR-I001` when multiple rules match the same
input at the same length. This can happen even when both rules are reachable.
For example, `[ac]  emit :FIRST` followed by `[bc]  emit :SECOND` yields
the following diagnostic.

```text
info[FLEXR-I001]: rule /[bc]/ overlaps rule /[ac]/ at the same length
  help: reorder the rules if the later rule should take priority
  note: example: "c" selects rule /[ac]/ (1 byte, earlier rule wins)
```

Source context highlights the later rule. At most one shortest nonempty example
is reported for each later rule in each lexical state; this is not an exhaustive
list of overlapping rule pairs. Named states appear in the note, and lengths
are measured in bytes. Invalid input for the specification's encoding is omitted.

For `firstmatch`, the candidate is checked with the scanner's regexp matcher.
The diagnostic is emitted only if the first selected rule and the later rule
match the same number of bytes. For example, `/a|ab/` followed by `/ab/` does not
produce a tie for `"ab"`: the first rule matches one byte and the second matches
two. The note reports the actual matched byte count, including zero when empty
matches are allowed. No actions run during the check. If the shortest candidate
does not confirm a tie, no alternative candidate is searched.

For states using trailing context, the candidate combines the shortest body with
the shortest trailing input. In longest-match states, the check compares the
total length, so rules can overlap even when they consume different numbers
of bytes. In shortest-match states, the check compares body lengths after
verifying both rules' trailers. For example, in a longest-match state,
`a/bc  emit :FIRST` followed by `ab/c  emit :SECOND` yields this diagnostic.

```text
info[FLEXR-I001]: rule /ab/, followed_by: /c/ overlaps rule /a/, followed_by: /bc/ at the same total length
  help: reorder the rules if the later rule should take priority
  note: example: "abc" selects rule /a/, followed_by: /bc/ (same total length, earlier rule wins; matched 1 byte, looked ahead 2 bytes)
```

The winner is checked against the full candidate, including trailing matches
and end anchors. The note separates the bytes consumed from those looked ahead.
For `firstmatch`, it says `first match wins` and requires the selected rule and
the later rule to have equal total lengths. Empty input, invalid character
boundaries, and candidates the runtime's trailing matcher cannot verify are
omitted. A rejected shortest candidate does not trigger a search for alternatives.

This analysis covers `table`, `direct`, `auto`, and `firstmatch` states.
`--warn default` and `--warn none` omit this information, and
`--warn-as-error` does not turn informational diagnostics into failures.
Generation with `--warn all` also preserves the information in generated and
standalone artifacts.

### Emit shorthand

`flexr check SPEC --warn all` reports `FLEXR-I004` for action blocks consisting
solely of `emit :TOKEN` or `emit :TOKEN, text`. Use `emit: :TOKEN` on the rule
to take the shorthand emission path. Actions that transform the value or perform
other work stay as blocks.
