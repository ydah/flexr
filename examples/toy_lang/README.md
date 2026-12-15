# Toy language lexer

## What this example demonstrates

This lexer defines `DIGIT` and `IDENT` once, then reuses them as `{DIGIT}` and
`{IDENT}` inside longer patterns.

## Check, generate and run

```sh
flexr check examples/toy_lang/lexer.flexr --format json
flexr examples/toy_lang/lexer.flexr -o /tmp/toy_lang_lexer.rb
ruby -Ilib -rjson -r/tmp/toy_lang_lexer.rb -e 'puts JSON.generate(ToyLang::Lexer.new("answer + 12").tokens)'
```

The input produces an identifier, a plus sign and an integer.
