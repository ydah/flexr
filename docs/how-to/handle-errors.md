# Handle errors

There are two error layers: specification diagnostics and input-time lexical
errors.

## Validate the specification

```sh
flexr check lexer.flexr --format json --warn all
```

The command returns status 0 when the specification compiles, even when it has
warnings. Add `--warn-as-error` in CI to make warnings fail the check, and
`--format github` to show them on the pull request in GitHub Actions. Syntax,
unsupported regexp, and compile-limit failures return status 1; malformed CLI
usage returns status 2.

## Choose input error behavior

```ruby
Lexer.new(input, error_mode: :raise)
Lexer.new(input, error_mode: :token)
Lexer.new(input, error_mode: :panic)
```

`:raise` raises `Flexr::LexError`, `:token` emits `[:error, text]`, and `:panic`
skips the unmatched byte and continues. You can override the decision for one
instance with `lexer.on_error = ->(error) { :skip }`, `:raise`, `:token`, or
`:halt`. The callback receives the `LexError` and may inspect its filename,
byte position, line, and text.

To continue after errors, use `:token`, `:panic`, or `on_error`. They take time
in proportion to the input. If you rescue `LexError` and call `next_token`
again instead, each unfinished literal can read the rest of the input once more.

`error!` creates the same error from an action. `max_token_size` protects the
runtime from unexpectedly large tokens and raises `FLEXR-E012` before the
action runs. Lookahead, buffer, step, state-stack, cancellation, and progress
guards likewise raise structured runtime errors; their stable codes are listed
in the [diagnostics catalog](../reference/diagnostics.md).
