# flexr with Racc

## What this example demonstrates

`RaccLexer` exposes the two-element `racc_next_token` protocol expected by Racc.
Racc is needed to build the parser.

The calculator in `parser.y` also uses Racc parser states. The lexer reads
`-3` as one `INTEGER` where the parser expects an operand, and reads `-` as
`MINUS` after an operand. Longest match alone would read `4-1` as two
integers, `4` and `-1`.

## Run and inspect

```sh
ruby -Ilib -rflexr -e 'path = "examples/with_racc/lexer.flexr"; Object.class_eval(Flexr::Source.ruby_source(path), path); lexer = WithRacc::RaccLexer.new("12 + 3"); p lexer.racc_next_token; p lexer.racc_next_token; p lexer.racc_next_token; p lexer.racc_next_token'
flexr tokens examples/with_racc/lexer.flexr
flexr check examples/with_racc/lexer.flexr --format json
```

Compare the names printed by `flexr tokens` with the grammar's `%token` list.

## Parse with parser-state masks

Generate the lexer and the parser from the same grammar, then run the
calculator:

```sh
mkdir -p tmp/with_racc
flexr generate examples/with_racc/lexer.flexr --racc-grammar examples/with_racc/parser.y \
  -o tmp/with_racc/lexer.rb --rbs tmp/with_racc/lexer.rbs
racc -o tmp/with_racc/parser.rb examples/with_racc/parser.y
ruby -Ilib examples/with_racc/calculator.rb tmp/with_racc '12 - -3 + 4-1'
```

The calculator prints `18`. `tmp/with_racc/lexer.rbs` types the token kinds
as `:INTEGER | :PLUS | :MINUS`.

See the [Racc integration guide](../../docs/how-to/integrate-with-racc.md).
