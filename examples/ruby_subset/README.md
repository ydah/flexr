# Ruby subset lexer

## What this example demonstrates

The specification defines a keyword list and an identifier pattern. Its
actions convert keywords to symbols, interpolate identifiers into strings,
and remove the quotes around string tokens.

## Check, generate and run

```sh
flexr check examples/ruby_subset/lexer.flexr --format json
flexr examples/ruby_subset/lexer.flexr -o /tmp/ruby_subset_lexer.rb
ruby -Ilib -rjson -r/tmp/ruby_subset_lexer.rb -e 'puts JSON.generate(RubySubset::Lexer.new(%q(class Foo "ok" end)).tokens)'
```

The identifier token has the value `Foo:identifier`.
