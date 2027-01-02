# Runtime reference

`Flexr::Lexer` includes the runtime methods below. Runtime mode and generated
mode expose the same consumer-facing methods.

## Runtime compilation

With the disk cache disabled, runtime `:table` and `:direct` lexers validate
their specification at initialization and construct DFA transitions as
they encounter input. Lexer instances of the same class reuse transitions.
The default DFA state limit can be reached while scanning.

`Lexer.compile!`, `Lexer.dfa`, and `Lexer.recognizer` request the complete
graph. The disk cache, explicitly enabled acceleration, automatic
backend selection, and explicit DFA state limits also use complete tables.

## Compilation cache

Set `Flexr.cache_dir` before compiling a specification to reuse compiled
DFA tables in later Ruby processes.

```ruby
require "flexr"

Flexr.cache_dir = "tmp/flexr-cache"
```

The cache starts disabled. Set `Flexr.cache_dir = nil` to disable it again.
Missing, corrupt, or inaccessible entries fall back to compilation.

Flexr keys each table by its patterns, rule priority, encoding and DFA
state limit, as well as the flexr and Unicode versions. It still validates
the current specification and uses its actions and diagnostics. Cache
files can be deleted at any time.

## Initialization

```ruby
Lexer.new(input,
  filename: nil,
  error_mode: :raise,
  max_token_size: 16 * 1024 * 1024,
  max_lookahead_size: nil,
  max_buffer_size: 64 * 1024 * 1024,
  max_state_stack: 1024,
  max_steps: nil,
  cancellation: nil,
  retain_input: true,
  freeze_input: true,
  chunk_size: 64 * 1024)
```

`input` must be a `String` or an object responding to `read`. `filename` is
copied into locations and lexical errors. `error_mode` is `:raise`, `:token`,
or `:panic`; unknown values raise `ArgumentError` at initialization.
`max_lookahead_size` defaults to `max_token_size`. `max_steps: nil`
leaves the step count unbounded; `cancellation` may be a callable accepting
zero arguments or the lexer. Size limits are non-negative, and `chunk_size`
must be positive. Lexers that enable [`reject!`](actions.md#reject) also
accept `max_reject_candidates: 4096`.

The lexer takes a frozen snapshot of each mutable String at initialization
or when `push_input` queues it. It reuses an already frozen String.
Pass `freeze_input: false` to borrow the supplied mutable String. With
`retain_input: false`, compaction can detach the retained window from that
String. [Streaming input](#streaming-input) describes how the lexer reads an IO.
For a `Pathname`, pass `path.read` or an open file.

### Input in other encodings

A UTF-8 lexer reads the bytes of a String as UTF-8, whatever its encoding is.
Text in another encoding raises `Flexr::LexError` at the first character that
UTF-8 writes differently. Convert it when you read it:

```ruby
Lexer.new(File.read(path, encoding: "Shift_JIS:UTF-8"))
Lexer.new(File.read(path, mode: "rb", encoding: "BOM|UTF-16LE:UTF-8"))
Lexer.new(File.read(path, encoding: "BOM|UTF-8")) # Drops a byte order mark.

File.open(path, "r:Shift_JIS:UTF-8") { |file| Lexer.new(file).tokens }
```

Locations then count bytes in the converted text, not in the file.

Token text has the encoding of the String. The exception is UTF-8 text in a
String that is marked as US-ASCII, which `File.read` returns under `LANG=C`:
its token text is UTF-8. This does not apply with `freeze_input: false`.

## Consumption

| Method | Result |
|---|---|
| `next_token(expect: nil, parser_state: nil)` | One default-channel token, or `nil` at EOF |
| `tokens(channels: :default)` | Array containing the remaining default-channel tokens |
| `tokens(channels: :all)` | Array containing the remaining tokens from every channel in input order |
| `each_token` | Enumerator without a block; otherwise yields tokens and returns `self` |
| `racc_next_token(expect: nil)` | `[type, value]`, or `[false, "$end"]` at EOF |
| `input` | The currently retained input string |
| `buffer` | Internal buffered input object; use only for integrations that need it |
| `filename` | The configured filename |
| `error_mode` | The configured default input error mode |
| `max_token_size` | The configured token-size limit |
| `max_lookahead_size` | The configured lookahead limit |
| `steps` | Work units consumed by scanning |

`each_token` yields two arguments instead of one when `token_kind :yield` is
selected. `tokens` always returns an array of token values.
With trivia channels, `each_token` and `racc_next_token` expose the default
channel just like `next_token`. Collect all channels from a fresh lexer to
preserve the full stream. A lexer instance advances as tokens are consumed.
When a rule delegates, its child contributes the default-channel token stream.
Structured delegated tokens preserve the child's attached trivia.
Checkpoints include queued child tokens. Seeking clears that queue.

## Push input

Use `Lexer.push(**options)` when the application receives chunks and controls
when they arrive. Runtime, generated, and standalone lexers support this form.

| Method | Result |
|---|---|
| `feed(bytes)` | Accepts a String and returns the tokens that became decidable. An empty chunk returns no tokens. |
| `finish` | Signals EOF, returns the remaining tokens, and runs any EOF actions. A later call returns no tokens. |

With a block, each method yields tokens and returns the push lexer. A lexer
configured with `token_kind :yield` yields the type and value as two arguments.
Without a block, the methods return arrays. A finished lexer rejects further
calls to `feed` with `IOError`.

Chunk boundaries can fall inside tokens, UTF-8 scalars, and trailing context.
Flexr suspends an in-progress scan or rule action when it needs another byte.
The same scanner resumes with the next chunk, so a rule action runs once.
An ordinary lexer checkpoint captures state at a token boundary. The suspended
scan also holds the in-progress DFA and action state.

The options match `Lexer.new`, with `retain_input: false` as the default.
Each feed snapshots the chunk's bytes in the lexer's configured encoding.
With a finite DFA
backup bound, an unconditional longest-match scan limits refills after its last
acceptance to the remaining backup distance plus one byte to test for a failed
transition. This bound applies to bytes beyond the accepted body. The live
lexeme, input before the first acceptance, contextual lookahead, and unbounded
backup use the ordinary token, lookahead, and buffer limits.

Call `feed` and `finish` from the thread that created the push lexer.
Token callbacks run in the calling fiber, including a fiber running under a
scheduler. Rule actions run in the scanner's blocking fiber. A scan error or
an interruption of a token callback closes the push lexer.

## Edit a token stream

`Lexer.incremental(input, filename: nil, error_mode: :raise, pure_actions: false)`
creates a document with `input` and `tokens` readers. Runtime, generated, and
standalone lexers return the same tokens for the same source.

```ruby
document = Lexer.incremental("12 34")
edit = Flexr::Runtime::Edit.new(start_byte: 3, end_byte: 5, replacement: "6")
updated = document.relex(edit)
updated.input # => "12 6"
```

Edit offsets are bytes in the old input. The range includes `start_byte` and
excludes `end_byte`. Equal offsets insert text. An empty replacement deletes
the range. In UTF-8 mode, source and replacement must be valid UTF-8, and
both offsets must fall on scalar boundaries. The original document stays
available after an edit.

An edit restarts from the last token boundary whose prior scans have not read
the edited bytes. A scan can read beyond a token to test a longer match,
trailing context, or an assertion. When the new scan reaches the old suffix
with equivalent lexer state and left context, it reuses the remaining tokens
and adjusts structured locations, including attached trivia.

Rules with only `emit:` and `skip:` can reuse checkpoints automatically.
Opaque rule blocks, custom scanner methods, or EOF actions cause a full scan.
`pure_actions: true` allows reuse for rule blocks that depend only on their
match and the recorded lexer state. Such blocks can use named captures and
change the lexical state or stack. They must avoid side effects, custom
instance state, reading beyond the match, and putting source coordinates into
token values. The default is suitable for actions that need those capabilities.
A lexer that enables `reject!` always uses a full scan.

## Scan a String in parallel

`Lexer.parallel_tokens(input, workers: 2, min_bytes: 1_048_576, filename: nil)`
returns the default-channel tokens in source order, with the same values and
locations as `Lexer.new(input, filename:).tokens`. It accepts an in-memory
String. The caller specifies a positive number of workers and a nonnegative
minimum input size in bytes.

On CRuby 4.0.6 and later, table and direct lexers with declarative `emit:` and
`skip:` rules can use Ractors. In a generated lexer, an action can also emit
`true`, `false`, `nil`, `text.to_i`, `text.to_f`, `text.upcase`, or
`text.byteslice(1...-1)`, as in `emit :NUMBER, text.to_i`. Flexr chooses one of these methods:

- **Separate slices.** Generated lexers use this method when no rule depends on
  text around its match. Standalone lexers use it for `:array` tokens. Flexr cuts
  the input after newlines where every token must end, and each worker scans one
  slice. A token that can contain a newline, such as `"[^"]*"`, can leave no such
  place. The scan is then serial.
- **A serial scan.** Other lexers whose tokens `tokens` collects in one fast loop
  use it. Workers would take longer. Most runtime lexers belong here, and so do
  most generated lexers with anchors, lookaround, or trailing context.
- **Joined scans.** For the remaining lexers, each worker sees the entire input
  and scans from a proposed start position. The coordinator checks the state and
  context at the join and relexes from the last confirmed boundary when a proposal
  fails. EOF has the same meaning for all workers.

Earlier CRuby versions and other Ruby engines use ordinary serial scanning.
Small inputs, a single worker, ordered `firstmatch` lexers, and opaque actions
also use the serial path. Lexical errors are reported by a scan from a
confirmed boundary.

On Windows with CRuby 4.0, a call also uses the serial path while the program
has another live thread, such as the one that `Timeout.timeout` starts. That
CRuby can wait forever for a Ractor in this case, so do not start a thread
during the call. CRuby 4.1 fixes the problem.

## Parser token expectations

Pass an array of token Symbols as `expect:` to select rules for one token
request. A rule with `emit:` is eligible when its type is expected. For a
keyword-table rule, flexr checks the exact spelling at each candidate's end
and uses the resulting type. A rule with `emits:` is eligible when any of its
declared types is expected. Skip and trivia rules and action blocks without
annotations remain eligible. Use `nil` to make every rule eligible.

Flexr applies the backend's usual ordering to eligible matches. For a
longest-match lexer this includes trailing context and the usual tie
breakers. A `firstmatch` lexer retains Ruby regexp alternative order and rule
order. If no eligible rule matches input, normal error recovery applies.
EOF actions also retain their normal behavior.

Expectations restrict rule selection. A dynamic action can still emit any
type it chooses, and a parser can validate the returned token in its current
state. An empty array leaves skip, trivia, and unannotated rules eligible.

In an indentation lexer, newline rules and configured bracket lexemes
remain eligible. When the parser requests an indent or dedent, the lexer
can use ordinary rule selection for the first content token of the line.
That token stays queued while the lexer returns the layout tokens. A later
expectation applies when the lexer scans new input.
See [Ruby slash and JavaScript template examples](../how-to/parser-driven-lexing.md).

A lexer generated with [Lrama parser contexts](../how-to/integrate-with-lrama.md#use-parser-state-contexts)
also accepts `next_token(parser_state: state_id)`. Use the parser's current LR
state number. Each call uses the precomputed terminal set for that state with
the same rule eligibility as `expect:`. Supply one of the two keywords in a
call. An unknown state number raises `ArgumentError`.

## Indentation tokens

Use [`indentation`](dsl.md) to insert layout tokens as the lexer reads the
first visible token of each line. Spaces and tabs establish an indentation
width even when their rules skip them or send them to a trivia channel. The
first line starts at width zero and can introduce an indent. A dedent must
return to a previous width, or the lexer raises `Flexr::LexError` at the
first visible token of the line.

Blank lines, comment-only lines, and newlines inside configured brackets
yield no newline or layout tokens. A matching closing bracket resumes
layout processing on the next line. Trivia attached to a suppressed newline
carries forward to the next visible token. With `tokens(channels: :all)`,
trivia tokens remain visible and layout still uses the default-channel stream.

Layout tokens have a `nil` value. With `token_kind :struct`, they have a
zero-width location at the first visible token of the line. The lexer reads
that token before returning the layout tokens. At EOF, outstanding dedents
have a zero-width location at the end of the input and precede ordinary
tokens emitted by an `on_eof` action. An EOF action can emit the configured
newline to close the last line before the dedents. EOF adds no implicit newline.

## Checkpoint and seek

Use these methods between token reads.

| Method | Result |
|---|---|
| `checkpoint` | An immutable, opaque bookmark for this lexer |
| `restore(bookmark)` | Restores the bookmark and returns the lexer |
| `seek(byte_position)` | Moves to an absolute byte offset and returns the lexer |

A bookmark includes the cursor and its line and column, the lexical state and
stack, any buffered token or accumulated `more` text, and EOF and halt state.
Replay runs the same actions again. Application state and mutable token
values stay under the caller's control. Keep the input bytes unchanged while
using a bookmark. The work counter continues to count actual scanning work.

`seek` recalculates line, column, and start-of-line status without running
rules. It keeps the selected state and stack and clears the previous match,
pending token, accumulated text, halt state, and per-state EOF bookkeeping.
The next read can run an EOF action again.

For IO, both methods use the bytes the lexer already has. Checkpoints allow
the lexer to release bytes according to `retain_input`. Restore raises
`RangeError` if its cursor or accumulated text has been discarded. Seek
requires a retained byte offset with known coordinates. Its coordinate origin
is the current cursor, the beginning of the input when retained, or the start
of retained `more` text. Seek raises `RangeError` outside that range and
`ArgumentError` at an interior UTF-8 byte or a buffered edge with an
incomplete scalar. A bookmark from another lexer also raises `ArgumentError`.
On a lexer with an input stack, `seek` addresses the active input. A bookmark
can be restored only while its original input is active. It records the cursor
and playback state for that input.

An indentation lexer includes pending layout tokens and levels in its
checkpoint. `seek(0)` clears that layout state. Use a checkpoint to restore
another offset because its layout depends on preceding tokens.

## Action-free recognition

Use `Lexer.recognizer(state: :initial)` to obtain a reusable, immutable
`Flexr::Recognizer` for one lexical state. Runtime, generated, and
standalone lexers expose the same API.

```ruby
recognizer = GrammarLexer.recognizer
rule, finish = recognizer.match("word", 0)  # [:IDENTIFIER, 4]

recognizer.match("word", 0) do |identity, ending|
  consume_match(identity, ending)
end
```

The matcher starts at the given byte offset and returns the rule identity
and exclusive end byte. The identity is the symbol declared with `emit:`
or the zero-based source-rule index for other rules, including skips.
Keyword classification and dynamic actions belong to token emission.
Recognition reads the compiled tables without running actions, updating
state, or constructing a lexer instance.

Recognition follows the state's match policy. Longest match ranks the body
and trailing context together. Shortest match ranks eligible bodies by length.
The returned `finish` is the exclusive body end. Line anchors use the original
string. UTF-8 recognition respects full scalar boundaries. Binary recognition operates on
bytes. A no-match result or an offset at EOF returns `nil`. A non-EOF
zero-width match requires `allow_empty_match` and can return the incoming
offset, so the caller controls progress.

The block form yields both fields and returns the block's result. It avoids
allocating the result array. A recognizer is shareable across Ractors after
construction. Build it once and reuse it for matching.

Construction accepts `table`, `direct`, and `auto` lexers and raises
`ArgumentError` for `firstmatch` or an unknown state. `match` requires a
`String` and an `Integer` byte offset. An offset outside the input raises
`RangeError`. Use `Lexer.new` for streaming, recovery, and lexer-instance
limits.

## State and action context

The public action methods are collected in the [actions reference](actions.md).
State transitions are instance-local; changing one lexer does not change the
class or another lexer instance.

## Streaming input

The lexer reads a pipe, a socket, or another object that responds to `read` in
chunks, as tokens need them. By default, it reads a regular `File` or a
`StringIO` to the end on the first `next_token`, up to `max_buffer_size`, and
then scans it as fast as a String. Pass `retain_input: false` to read these in
chunks too. Once the lexer has read a whole IO, `input` returns a frozen String.

UTF-8 input is checked at codepoint
boundaries, while binary input is consumed byte by byte. Invalid UTF-8 becomes
an unmatched-byte error rather than being silently normalized. With
`retain_input: false`, bytes before the current token are released after each
match; `input` and `binary_input` then expose only the retained window.

`max_token_size` is checked before an action can shorten or materialize an
oversized match. `max_lookahead_size` separately bounds regexp lookahead
and trailing context. `max_buffer_size` bounds bytes retained at one time. `max_steps` and
`cancellation` bound CPU work cooperatively.

For ordinary longest-match scanning, flexr reuses failed DFA continuations
on frozen strings and append-only IO. The lexer keeps these records with
the input's buffer, so it can reuse them after a shorter match or after
returning from a pushed input. Records behind the active window expire as
the scanner advances. A checkpoint can still be restored while the
required bytes are retained.

The optimization applies to DFA body traversal. Trailing context and
rule actions can read additional bytes. The scanner uses direct traversal
when a caller can mutate the backing string or configures a step limit or
cancellation callback. Regenerate existing generated and standalone
lexers to pick up the optimization.

## Input stack

`push_input(input, filename: nil)` accepts a `String` or an object responding
to `read`. The lexer enters it at the next token boundary. A rule action can
queue an input and still emit a token using the current source and location.

```ruby
rule("@defaults") do
  push_input("enabled = true\n", filename: "defaults")
end
```

Each included input starts in `:initial` with an empty lexical state stack,
byte offset 0, and line and column 1. The given filename appears in its
token locations and lexical errors. Its normal `on_eof` action can emit
a token. Once that action finishes, the lexer resumes the suspended input
position, lexical stack, and accumulated text. If several inputs are queued
for the same boundary, the last one pushed is read first.

With indentation enabled, each input starts with a fresh layout stack.
A child emits its final dedents at its own EOF, before the lexer restores
the parent's indentation levels and bracket state. Any explicit child
EOF token follows the child's dedents, just as it does at root EOF.

Buffer and token limits apply to each input, and the work budget and error
policy are shared by the lexer. Invalid inputs and oversized strings fail
when pushed. IO is read lazily, so leave it open until the lexer has consumed
it. The caller owns the IO. A read error propagates while the failed input
is active.

Standalone generation embeds the input stack if the lexer source calls
`push_input`. Add `option :input_stack` when only external code or an
indirect call pushes inputs.
