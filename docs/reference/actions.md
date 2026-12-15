# Action context reference

Rule blocks, `on_eof` blocks, and generated action bodies run with the lexer
instance as `self`.

## Token methods

| Method | Contract |
|---|---|
| `emit(type, value = text)` | Queue one token; `type` may be `nil` |
| `skip` | Queue no token for the current match |
| `echo` | Equivalent to `emit(nil, text)` |
| `error!(message)` | Apply the configured input error policy to a `LexError` |

## Match and position methods

| Method | Contract |
|---|---|
| `text` | Matched text, including a `more` prefix when present |
| `text_bytesize` | Byte size of `text` |
| `captures` | Frozen hash of named groups from the original rule match |
| `last_location` | A `Runtime::Location` for the current text span |
| `lineno` / `line` | One-based current line number |
| `byte_pos` | Current byte offset |
| `beginning_of_line?` | Whether the current position is at line start |
| `state` | Current state symbol |
| `binary_input` | Input as a binary string |

`text` is memoized for the current action. `last_location` uses the same span;
`more` makes the span include all joined matches.
See [named captures](regexp.md#captures) for group values and match bounds.

`push_input(input, filename: nil)` queues another source for the next token
boundary. The current action keeps its match text and location. See
[input stack](runtime.md#input-stack) for EOF and location behavior.

## Delegate a capture to another lexer

`delegate(ChildLexer, capture: :name)` scans the exact byte range of a named
capture with a new child lexer. Call it from a default-channel rule action
that has the named capture. An optional group that did not match contributes
no tokens. An empty capture is an empty child input, so its EOF action can
still emit a token.

The child starts in its initial state. Its default-channel tokens are
inserted in order before any ordinary token emitted by the parent action.
The parent keeps its lexical state and original match. If the action uses
`less`, the delegated range must fit inside the final match.
An indentation-aware parent treats the delegating rule as one content match.

Both lexers need the same encoding. A parent with `token_kind :struct`
requires a structured child. Child token locations, attached trivia, and
lexical errors use the original byte offsets and coordinates in the parent
file. The child reads only the capture. Its beginning of line and EOF
conditions are relative to that input. Attempts to switch to another input
with `push_input` raise `ArgumentError`. Parent array and yield modes return
their usual token pairs.

A child uses the parent's error mode and scan limits. Delegated work counts
toward the parent's step limit, with a maximum of 32 nested children. Custom
error handlers stay with the lexer on which they were installed. The action
receives `nil` from `delegate` after staging the child tokens.

For a small HTML lexer, use an absence group to keep the closing tag out of
the capture. Put each lexer in its own source file for generation.

Save this child lexer in `js.flexr`.

```text
%token_kind struct
%%
[a-z_][a-z_0-9]*  emit :JS_IDENT
[ \t\r\n]+  [channel: :space] emit :SPACE
%%
class JsLexer < Flexr::Lexer
end
```

Save the parent in `html.flexr`.

```text
%token_kind struct
%%
"<script>"(?<js>(?~"</script>"))"</script>"  delegate JsLexer, capture: :js
[^<]+  emit :HTML_TEXT
%%
require_relative "js"

class HtmlLexer < Flexr::Lexer
end
```

Generate both lexers in regular mode. Loading `html.rb` also loads `js.rb`.

```sh
flexr js.flexr -o js.rb
flexr html.flexr -o html.rb
ruby -r ./html.rb -e 'p HtmlLexer.new("foo<script>bar</script>").tokens.map(&:type)'
```

The result is `[:HTML_TEXT, :JS_IDENT]`. A standalone parent still needs
any files it explicitly requires, including the child's runtime dependencies.
Use `%option delegation` when the call to `delegate` happens in an external helper.

## State methods

| Method | Contract |
|---|---|
| `push(name)` / `push_state(name)` | Save the current state and enter `name` |
| `pop` / `pop_state` | Restore the previous state, or `:initial` when the stack is empty |
| `begin_state(name)` / `state=` | Enter `name` without changing the stack |

## Flex-compatible methods

| Method | Contract |
|---|---|
| `less(count)` | Keep only the first `count` bytes of the current match |
| `more` | Join the next match into the current token text |

`less` cannot exceed the current matched byte count. In UTF-8 mode its result
must also be a codepoint boundary. Returning to the same byte and state is a
non-progress error; state-changing rescan cycles are detected as well. `more`
is finalized after the action; call `emit` only after the complete text has
been assembled.

## `reject!`

`reject!` abandons the current match and runs the action of the next
candidate that starts at the same byte, like flex's `REJECT`. Candidates rank
the way longest match does: longer total matches (including trailing context)
first, then higher priority, then earlier rules. Among matches of one rule
with the same total length, the longer body comes first. The same rule at a
shorter end is a separate candidate. Each candidate runs at most once, and
none ends past the rejected match, including its trailing context. Parser
expectations (`expect:` and `parser_state:`) and `after_token:` filters apply
to candidates as they do to the first match. When no candidate remains, the
start byte is unmatched input and follows `error_mode` or `on_error`.

```ruby
rule(/a+/) { text.bytesize > 2 ? reject! : emit(:RUN) }
rule("aa", emit: :PAIR, priority: 1)
```

On `aaa`, `RUN` rejects the three-byte match and `PAIR` takes `aa`.

### Effects

`reject!` is allowed only before the action changes the lexer. These calls
are effects:

- `emit`, `echo`, and `error!`
- `push`, `push_state`, `pop`, `pop_state`, `begin_state`, and `state=`
- `less` and `more`
- `push_input` and `delegate`
- `scan_until` and `scan_until_line`

After an effect, `reject!` raises `Flexr::RejectAfterEffectError`, a
`Flexr::Runtime::RejectError` with code `FLEXR-E013`. Its `effect` names the
first effect. An effect counts wherever it runs, including in a helper method
or a block the action passes to another method. Code after `reject!` does not
run. An effect that runs while `reject!` leaves the action, for example in an
`ensure` clause, raises the same error. If the action rescues the error, the
next effect or the end of the action raises it again, so the lexer stops.
Reading `text`, `captures`, or locations is not an effect, and neither is
`skip`.

Flexr tracks only its own effects. The caller is responsible for changes made
in Ruby before `reject!`, such as appending to an array, setting instance
variables, or writing to IO. They remain after the next candidate runs. As
with `pure_actions: true`, flexr cannot detect or undo them.

### Candidate limit

A rejection replays the lexical state's DFA from the token start and ranks
every candidate up to the end of the rejected match. Lexers that enable
`reject!` accept `max_reject_candidates:` in `new` and `push`. It bounds the
candidates one rejected match may rank. The default is 4,096. Exceeding it
raises `Flexr::Runtime::RejectLimitError`, a `ResourceLimitError` with code
`FLEXR-E013`, before flexr records another candidate. The replay counts
toward `max_steps` and `cancellation`, and candidates with trailing context
are subject to `max_lookahead_size`. The replay reads no input past the
rejected match, so a streaming lexer retains no more input than the first
match needed. Lexers that do not enable `reject!` reject the
`max_reject_candidates:` keyword.

### Where `reject!` works

Flexr enables `reject!` in the lexical states whose rule blocks call it. A
rule declared for `:initial` also covers inclusive states. Actions in other
states run unwrapped and record no candidates. A lexer that calls `reject!`
only from a helper method needs `option :reject`, which enables every state.

The `firstmatch` backend has no ranked candidates, so a specification that
uses `reject!` with it fails to compile with `FLEXR-E013`. `reject!` is also
rejected in `match: :shortest` states, in EOF actions, and outside actions.
Lexers that never call `reject!` keep their scan paths unchanged. Enabled
lexers wrap each action in an enabled state, which costs some throughput
even when no action rejects.

Incremental documents rescan a lexer that enables `reject!` in full, even
with `pure_actions: true`. Parallel scanning uses the serial path for its
rule blocks. `flexr diff` reports each state where a rule can call `reject!`
as inconclusive.

## Dynamic delimiters

Call `scan_until(delimiter)` or `scan_until_line(delimiter)` from a matched
rule's action. Both start at the current `byte_pos` and return the bytes before
the first matching delimiter. A delimiter at the cursor returns an empty
string. The scan consumes the delimiter and extends the current match, so
call `emit` afterwards to give the token the full location. `text` includes
the rule's original match, the body, and the delimiter.

`scan_until` matches a literal string at byte boundaries in binary mode and
at UTF-8 scalar boundaries in UTF-8 mode. `scan_until_line` requires the
delimiter to occupy a whole line starting at the beginning of that line. It
consumes the following LF or CRLF when present and accepts a delimiter on the
last line at EOF. Line endings in the returned body are preserved.

Pass a nonempty string. UTF-8 lexers require a valid UTF-8 delimiter, and a
line delimiter may contain neither LF nor CR. A missing delimiter returns
`nil` and leaves the current match and position unchanged. A streaming buffer
can load bytes while looking for it. Token, buffer, and work limits still
apply. Call `error!` to report a missing required delimiter through the
configured error policy.

For a tagged heredoc, use a named capture from the opener to select the
closing line at run time.

```ruby
rule(/<<(?<tag>[A-Z_]+)\r?\n/) do
  body = scan_until_line(captures[:tag])
  if body
    emit :HEREDOC, body
  else
    error!("missing heredoc terminator")
  end
end
```

`less` can adjust where the scan starts or shorten its result. `more` can
carry the extended match into the next action. Standalone generation embeds
these helpers when the lexer source calls them. Add `option :dynamic_delimiters`
for indirect calls that generation cannot see.
