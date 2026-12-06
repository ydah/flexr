# Tokens and locations

## Token kinds

| `token_kind` | `next_token` / `tokens` | `each_token` |
|---|---|---|
| `:array` (default) | `[type, value]` | Yields one array |
| `:struct` | `Flexr::Runtime::Token` | Yields one `Token` |
| `:yield` | `[type, value]` | Yields `type, value` as separate arguments |

For `:struct`, `Token` has `type`, `value`, and `location` members. `emit(nil,
value)` is valid and produces a token whose type is `nil`. `skip` produces no
token.

In v2, `Token` and `Location` are immutable `Data` records. The `:struct`
option name is retained. Attribute readers and read-only indexing by member
name or index remain available; field writers and `[]=` are removed. Replace
values with `token.with(value: replacement)` or `location.with(...)`.
Immutability is shallow: custom token values can still be mutable.
Lazy columns use a frozen pair without mutating the record or retaining the
lexer; `to_h` returns the resolved columns.

## Token tapes

`Lexer.tape(input, channels: :default, filename: nil)` scans a String or
readable IO into a frozen `Flexr::TokenTape`. Each row holds an integer token
type ID and an inclusive start and exclusive end byte offset. A tape keeps
the input snapshot so you can read text and locations when you need them.

```ruby
tape = Lexer.tape(input, filename: "source.txt")
tape.each do |type_id, byte_begin, byte_end|
  highlight(tape.token_types.fetch(type_id), byte_begin, byte_end)
end
```

Use `size`, `type(i)`, `type_id(i)`, `byte_begin(i)`, and `byte_end(i)`
to read row metadata with a zero-based index. `text(i)` slices the original
bytes and `value(i)` returns the emitted value. `location(i)` returns a
`Location` with the same one-based columns as ordinary structured tokens.

`Lexer.token_types` starts with the types named by `emits`. It adds types
from the rules and indentation configuration. A tape appends any remaining
types that its actions emit, in first-seen order. Use `tape.token_types` to
resolve its IDs when a lexer can emit types dynamically.

`tape.to_tokens` materializes the same token kinds and values as
`Lexer.new(input, filename:).tokens(channels:)`. Use `channels: :all` to
include emitted trivia and `channel(i)` to read a token's channel.
Structured tokens retain their leading trivia. A nested input uses its own
byte offsets and filename while delegated tokens use the parent's coordinates.

Simple DFA lexers using only `emit:` and `skip:` can build position rows
without allocating per-token strings or token objects. Firstmatch still
allocates during regexp matching. Keyword tables, layout, channels, and user
actions can require materializing tokens during the scan. Tape construction requires a source range for each result and
raises `ArgumentError` if a custom scanner returns a token without one.

## Trivia channels

Retain whitespace and comments in named channels when writing a formatter or
source tool alongside a parser.

```ruby
class Lexer < Flexr::Lexer
  token_kind :struct
  rule(/#[^\n]*/, channel: :comment)
  rule(/[ \t\n]+/, channel: :whitespace)
  rule(/[a-z_][a-z0-9_]*/, emit: :IDENT)
end

input = "# note\nname"
token = Lexer.new(input).next_token
token.leading_trivia.map(&:channel) # => [:comment, :whitespace]
Lexer.new(input).tokens(channels: :all).map(&:value).join == input # => true
```

Structured tokens expose their `channel` and a frozen `leading_trivia` array
of structured tokens. The array contains the trivia between this token
and the previous default-channel token. An emitted EOF token can carry
any trailing trivia. Use `tokens(channels: :all)` to collect trailing trivia
when there is no EOF token. Lexical error recovery tokens and EOF emissions
use the default channel. For `more`, the rule that emits the combined text
determines its channel. `Token#with` preserves this metadata, and its
three data members stay the same. Array and yield tokens retain their
two-element shape.

Joining values reconstructs the original input when rules preserve the
matched text, retain every byte, and emit it once. Discard rules, actions
that change values, and synthesized tokens can alter the reconstructed text.

## Locations

`Flexr::Runtime::Location` has these public members:

| Member | Meaning |
|---|---|
| `filename` | The `filename:` value passed to the lexer |
| `byte_begin` | Inclusive byte offset of the token |
| `byte_end` | Exclusive byte offset of the token |
| `line_begin` / `line_end` | One-based line range |
| `column_begin` / `column_end` | One-based character columns for UTF-8, byte columns for binary input |

Line and column positions are tracked incrementally while input is consumed,
so creating locations does not rescan the input prefix. Column members are
filled lazily by default; `option :eager_columns` fills them while the location
is created. The end line and column identify the position after the token's
last byte, so a token ending at the start of the next line may have an end
column of 1.

`more` extends the location from the first match to the final match. Trailing
context is not part of the location because it is not consumed.
