# flexr with Lrama

## What this example demonstrates

The lexer declares grammar-facing names with `%emits`. The example runs the
Ruby lexer and shows the token kinds and values available to a parser.

## Check, generate and run

```sh
flexr tokens examples/with_lrama/lexer.flexr
flexr check examples/with_lrama/lexer.flexr --format json
flexr examples/with_lrama/lexer.flexr -o /tmp/with_lrama_lexer.rb
ruby -Ilib -r/tmp/with_lrama_lexer.rb -e 'p WithLrama::LramaLexer.new("12 - 3").tokens'
```

See the [Lrama integration guide](../../docs/how-to/integrate-with-lrama.md)
for the C parser build flow and a complete calculator project.
