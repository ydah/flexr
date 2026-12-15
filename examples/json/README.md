# JSON lexer example

## What this example demonstrates

This lexer uses the `direct` backend and converts JSON tokens to Ruby values.

## Check, generate and run

```sh
flexr check examples/json/lexer.flexr --format json
flexr examples/json/lexer.flexr -o /tmp/json_lexer.rb
ruby -Ilib -rjson -r/tmp/json_lexer.rb -e 'puts JSON.generate(JsonExample::Lexer.new(%q({"answer":42})).tokens)'
```

Expected output:

```json
[["LBRACE","{"],["STRING","answer"],["COLON",":"],["NUMBER",42.0],["RBRACE","}"]]
```

Use `--standalone` to generate a lexer that runs without the flexr gem.
