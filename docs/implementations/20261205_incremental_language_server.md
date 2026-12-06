# Incremental semantic tokens

The language server asks incremental scanning for positioned tokens. A
positioned snapshot keeps unchanged token and boundary spans with their
coordinate offsets. It resolves shifted locations when the server reads a
span. Standalone artifacts embed the eager incremental core. Ordinary
incremental snapshots return a frozen token array.

The server keeps each document's line index and relative semantic token
stream. A one-line edit updates the line index and re-encodes the changed
tokens through the first reusable token on a later line. The additional
token restores the relative coordinate base for the rest of the stream.

## Verification

The stdio specs start a real server for both a Ruby specification and a
generated lexer. They apply UTF-16 edits across a supplementary character,
reconstruct delta responses, and check multiline ranges, lexical diagnostics,
and a batch of edits. The position tests also exercise UTF-8 and UTF-32.

VS Code 1.148.0 opened a TOML file in an isolated extension host. Its semantic
token command requested tokens from a temporary stdio client and returned
variable, operator, and string classifications. The test checks the tokens
reported by the editor API.

## Latency

```sh
ruby --yjit benchmark/lsp_edits.rb
ruby --disable=yjit,zjit benchmark/lsp_edits.rb
```

The benchmark opens 10,000 TOML lines and sends a change notification
followed by a delta request. One set replaces four-byte values with other
four-byte values. The other alternates four- and five-byte values. Each
set uses 10 warmups and 100 measured edits across seeded line positions.
Every returned delta is applied to the previous token stream and compared
to the expected token data. The clock covers sending the edit and receiving
the delta response. The gate is p95 at or below 16 ms in both sets.

Ruby 4.0.10 ran on an Apple M4 Pro MacBook Pro with macOS 26.3. The host
was shared and its one-minute load average was 7.15 at setup.

| Engine | Edit | Median (ms) | p95 (ms) | Range (ms) |
|---|---|---:|---:|---:|
| Interpreter | Fixed width | 0.499 | 1.528 | 0.298–2.614 |
| Interpreter | Changing width | 1.162 | 4.598 | 0.538–5.561 |
| YJIT | Fixed width | 0.429 | 2.648 | 0.255–11.240 |
| YJIT | Changing width | 0.739 | 3.405 | 0.346–13.933 |

In a separate instrumented run before offset reuse, rebasing the unchanged
suffix took up to 429 ms on a width-changing edit. The same instrumentation
showed that rebuilding the line index and scanning for diagnostics accounted
for most of the fixed-width edit cost.
