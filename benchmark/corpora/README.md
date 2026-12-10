# Benchmark corpora

The 10MB JSON corpus is deterministic and generated on demand so the repository
does not need to carry a large derived blob:

```sh
ruby benchmark/corpora/generate_json.rb > benchmark/corpora/json_10mb.json
```

The default size is exactly 10,000,000 bytes. Set `FLEXR_JSON_BYTES` to produce
a different deterministic size for local experiments. Set `FLEXR_JSON_NEWLINES=1`
to put each record on its own line, so line tracking is part of the measurement.

Parsers read one token at a time. Pass `--api next_token` to `benchmark/run.rb`
to measure that path instead of `tokens`:

```sh
FLEXR_JSON_NEWLINES=1 FLEXR_JSON_BYTES=1000000 ruby benchmark/corpora/generate_json.rb > tmp/json_lines.json
ruby benchmark/run.rb --input-file tmp/json_lines.json --api next_token
```

## Regexp acceptance

Run `bundle exec rake corpus:regexp` to produce a JSON report. The task uses
Rouge 5.1.0 and downloads three upstream specifications on its first run.
The revision and SHA-256 of each specification are pinned in
`tools/regexp_corpus.rb`. Later runs read the verified bytes from
`tmp/regexp-corpus`.

The task attempts every registered Rouge lexer. It counts each effective
state's regular-expression entries, including inherited entries. Mixins
link to rules already counted in their own states. The report names lexers
without a RegexLexer state DSL and states Rouge could not build.

The Rexical samples exercise macro expansion, state prefixes, and the
`ignorecase` option. The Oedipus sample is RuboCop AST's node-pattern lexer.
The task resolves static regexp macros without evaluating lexer actions.
Acceptance is the share of extracted patterns that `Flexr.parse_pattern`
accepts. Unknown rule forms and unresolved interpolation are reported as
exclusions. The rate covers the patterns measured from each source.

The starting run on Flexr `33b2604` and Ruby 4.0.10 accepted 7,596 of 8,360
Rouge rule entries (90.86%). Four Rouge lexers had no RegexLexer state DSL
and three states could not build. The Rexical samples accepted 23 of 45
rules. The Oedipus lexer accepted 16 of 17 measured rules, with one rule
excluded for interpolation.
