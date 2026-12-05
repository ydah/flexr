# Editor grammar export validation

`Flexr::Export` holds the exporter framework. `Target` reads and checks the
specification, builds ordered entries, and runs the checks named by
`semantics`. `Rouge` keeps the previous output, and `Source::RougeExporter`
now refers to it. `LineTarget` adds regions, character runs, and the line
checks for `TextMate` and `Monarch`. `RegexpSource` writes a parsed regexp for
Onigmo, Oniguruma, or ECMAScript. `EcmascriptCheck` compares anchored match
lengths in Node.js and Onigmo. See
[20261205_verify_exports_against_target_semantics.md / Decision](../adr/20261205_verify_exports_against_target_semantics.md#decision)
for the decision.

## Environment

The measurements on 2026-12-05 used Ruby 4.0.10 (arm64-darwin25) and Node.js
26.13.1. They also used vscode-textmate 9.3.2 and vscode-oniguruma 1.7.0 from
the Visual Studio Code application bundle, and the Monarch modules of
monaco-editor 0.56.0. Bundler could not resolve `lrama ~> 0.8.0` on this
machine, so specs ran with `ruby -Ilib` and the installed gems.

## Editor engine checks

`spec/export_engines_spec.rb` exports specifications through `Flexr::CLI` and
tokenizes documents in the editor engines. It compares the scope of every byte
except line feeds with Flexr runtime tokens. It runs when `FLEXR_TEXTMATE_ENGINES`
points to a directory with the `vscode-textmate` and `vscode-oniguruma`
packages, and `FLEXR_MONARCH_DIR` points to
`monaco-editor/esm/vs/editor/standalone/common/monarch`. Otherwise it is
skipped. The scripts in `spec/support/export_engines/` load the engines.

The corpus covers multiline block comments and escaped strings, priority
between `NUMBER`, `FLOAT`, and `HEX`, and a case-insensitive hex rule. It also
covers UTF-8 and UTF-16 offsets for `é` and `🙂`, U+2028 inside a `.` comment,
a final line without a line feed, character runs across lines, and Monarch
`push`, `begin_state`, and `pop`. All 9 examples passed in both engines.

Line feeds are excluded from the comparison. Monarch does not start a token
at a line feed, so the last token on a line covers it. Before that exclusion,
the only differences were those line feed bytes.

## Repository examples

`exe/flexr export examples/NAME/lexer.flexr.rb --to TARGET` gave these results.

| Example | Rouge | TextMate | Monarch |
|---|---|---|---|
| calculator, json, ruby_subset, sql, toy_lang | opaque rule action | opaque rule action | opaque rule action |
| toml | differs for `"true-"` | differs for `"true-"` | differs for `"true-"` |
| graphql, with_lrama, with_racc | exported | exported | exported |

Before character runs were added, every example stopped at its whitespace rule
for TextMate and Monarch. For example, `/\s+/` can match `"\n\t"`.

The exported GraphQL grammar was run on a 555-byte document with 89 tokens of
17 kinds. The document had escapes, comments, Unicode, and every punctuator.
The racc and lrama grammars were run on 22-byte documents with CRLF and blank
lines. Each token kind had its own scope. Both engines matched every byte
outside line feeds.

## Divergences the line checks prevent

Disabling `LineTarget#verify_lines!` and exporting showed both differences in
both engines:

- `rule(/"[^"]*"/, emit: :STRING)` followed by `rule('"', emit: :QUOTE)` on
  `a " b`. Flexr returns `QUOTE` and an identifier. vscode-textmate and Monarch
  highlight `" b` as a string.
- `rule(/\t+x/, emit: :KEYWORD)` before `rule(/[ \t\n]+/, skip: true)` on
  `" \n\tx"`. Flexr skips the whitespace and returns `x` as an identifier. Both
  engines highlight `\tx` as a keyword.

## Onigmo and ECMAScript

Random regexps over `a`, `b`, alternation, and repetition were parsed by Flexr
and rendered for both engines. Each was matched at every offset of 60 random
inputs. With seed 1, 21 of 300 differed. With seed 2, 27 of 300 differed. Every
difference had a repetition whose body can match the empty string. One was an
optional: `(?:(?:ab){0,2}|(?:a|ab)*)?` matches 0 characters of `a` in Onigmo
and 1 in ECMAScript. Without such repetitions, seed 1 had 0 differences in 116
regexps and seed 2 had 0 in 124. The sample check had not reported
`x(?:ab|a?)*y`, so the Monarch exporter now rejects those repetitions
outright.

## Known limits

- `EcmascriptCheck` samples inputs. It finds differences, but it does not
  prove that none exist.
- The proof uses Onigmo. TextMate runs Oniguruma. The rendered subset uses
  only literals, code point classes, groups, alternation, and greedy counted
  repetition, so only escapes differ. The engine checks cover this subset
  with vscode-oniguruma.
- The line model assumes LF line endings and a final line feed. See the
  [CLI reference](../reference/cli.md#export-an-editor-grammar).
- Monarch's default `maxStack` is 100, and Flexr's default `max_state_stack`
  is 1024. Monarch throws on input that nests states more deeply than its
  limit, where Flexr continues.
