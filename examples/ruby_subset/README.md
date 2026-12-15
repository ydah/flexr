# Ruby subset lexer

## What this example demonstrates

The specification defines a keyword list and an identifier pattern. Its
actions convert keywords to symbols, interpolate identifiers into strings,
and remove the quotes around string tokens.

## Run and validate

```sh
ruby -Ilib -rflexr -e 'require "json"; path = "examples/ruby_subset/lexer.flexr"; Object.class_eval(Flexr::Source.ruby_source(path), path); puts JSON.generate(RubySubset::Lexer.new(%q(class Foo "ok" end)).tokens)'
flexr check examples/ruby_subset/lexer.flexr --format json
flexr examples/ruby_subset/lexer.flexr -o /tmp/ruby_subset_lexer.rb
```

The identifier token has the value `Foo:identifier`.
