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

## Editor engine checks

Install the pinned TextMate and Monarch engines and run the same examples as
GitHub Actions.

```sh
npm ci --prefix spec/support/export_engines --ignore-scripts
FLEXR_REQUIRE_EDITOR_ENGINES=1 bundle exec rspec spec/export_targets_spec.rb spec/export_engines_spec.rb spec/rouge_export_spec.rb
```

The checked versions are vscode-textmate 9.3.2, vscode-oniguruma 1.7.0, and
monaco-editor 0.56.0. The local run used Ruby 4.0.10 and Node.js 26.13.1 on
arm64 Darwin. CI sets `FLEXR_REQUIRE_EDITOR_ENGINES=1` so missing engines fail
the job. The default Ruby suite leaves these checks pending when the packages
are absent.

The tests export through `Flexr::CLI` and compare the scope of every visible
UTF-8 byte with Flexr's tokens for the normalized document. They run the same
fixtures with LF, CRLF, and bare CR, with and without a final separator. The
fixtures include multiline comments and escaped strings, priority, `/i`,
`é`, `🙂`, U+2028 inside a `.` comment, and character runs across lines. A
separate test reproduces the scope assigned by TextMate when a pattern sees a
synthetic LF at EOF. Monarch tests exercise line-end behavior, state changes,
and 128 named pushes and pops across two lines.

The comparison excludes line feed bytes. The engines display line contents
and the last emitted token can cover an LF that no rule directly colored.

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
The racc and lrama grammars were also run on 22-byte documents with blank
lines. Each token kind had its own scope. Both engines matched every visible
byte in those comparisons.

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
- The line model compares normalized lines. Raw line-ending bytes are not
  highlighted, and incomplete regions can stay colored through the end of
  the document. See the [CLI reference](../reference/cli.md#export-an-editor-grammar).
- In Monaco 0.56.0, the 100-entry `maxStack` check applies to the special
  `@push` action. The exporter uses named `next` actions, which passed the
  128-level test and do not enforce Flexr's `max_state_stack` setting.
- The Monarch harness raises the editor's configurable line-length limit so
  the tests measure grammar behavior. In the editor, oversized lines can
  skip tokenization.
