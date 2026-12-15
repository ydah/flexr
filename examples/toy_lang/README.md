# Toy language lexer

## What this example demonstrates

This lexer defines `DIGIT` and `IDENT` once, then reuses them as `{DIGIT}` and
`{IDENT}` inside longer patterns.

## Run and validate

```sh
ruby -Ilib -rflexr -e 'require "json"; path = "examples/toy_lang/lexer.flexr"; Object.class_eval(Flexr::Source.ruby_source(path), path); puts JSON.generate(ToyLang::Lexer.new("answer + 12").tokens)'
flexr check examples/toy_lang/lexer.flexr --format json
flexr examples/toy_lang/lexer.flexr -o /tmp/toy_lang_lexer.rb
```

The generated lexer produces the same token stream.
