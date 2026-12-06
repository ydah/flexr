# Tune performance

Measure a representative input before changing the backend:

```sh
ruby -Ilib benchmark/run.rb --spec examples/json/lexer.flexr.rb
bundle exec rake bench:regression
```

Use `token_kind :yield` when the consumer streams tokens and does not need an
intermediate token array. Use generated mode to move DFA construction out of
application startup. `backend :auto` compares dense memory, packed memory, and
lookup costs rather than using a fixed table-size threshold; `:table` and
`:direct` preserve the same longest-match semantics.

Use `emit:` for tokens whose value is the unchanged matched text. For example,
`rule(/:/, emit: :COLON)` avoids invoking an action block for every separator.
Keep blocks for value conversions and state transitions. The JSON example
uses this form for punctuation.

Acceleration is an optimization over the DFA, not a second matcher. `accel
:auto` selects an available safe path, while `:strscan`, `:regexp`, and `:none`
make the choice explicit. Trailing context disables region acceleration for the
affected rule and emits `FLEXR-W012` unless acceleration is disabled.

Explicit `accel :strscan` can also scan a complete token in one native call
when a conservative DFA check proves it safe. This path needs frozen String
input with retained bytes and no active scanning or token-size guard. Streaming
and mutable input, anchors, trailing context, and unproven patterns keep the DFA
path. Measure with your actual token lengths and Ruby/JIT configuration before
choosing `:strscan`; `:auto` keeps its region-selection policy.

The [performance log](../perf-log.md) records reproducible local observations,
and the [backend explanation](../explanation/backends.md) describes the memory
and compatibility trade-offs.

## Read token kinds and byte ranges

A highlighter or an indexer often needs only each token's kind and position.
`Lexer.tape` stores those as integer rows. With simple `emit:` and `skip:` rules,
it retains the input and builds text, values, and locations on demand. Save
this script as `tape.rb` in a Flexr checkout:

```ruby
load "examples/graphql/lexer.flexr.rb"

input = "query { user(id: 12) { name } }"
tape = GraphqlExample::Lexer.tape(input)
puts tape.size
tape.each.first(4).each do |type_id, byte_begin, byte_end|
  p [tape.token_types.fetch(type_id), byte_begin, byte_end]
end
p tape.text(4)
p tape.to_tokens == GraphqlExample::Lexer.new(input).tokens

big = "#{input}\n" * 10_000
GraphqlExample::Lexer.tape(big)
GraphqlExample::Lexer.new(big).tokens
GC.disable
before = GC.stat(:total_allocated_objects)
GraphqlExample::Lexer.tape(big)
puts "tape allocations: #{GC.stat(:total_allocated_objects) - before}"
before = GC.stat(:total_allocated_objects)
GraphqlExample::Lexer.new(big).tokens
puts "tokens allocations: #{GC.stat(:total_allocated_objects) - before}"
```

```sh
ruby -Ilib tape.rb
```

```text
12
[:NAME, 0, 5]
[:LBRACE, 6, 7]
[:NAME, 8, 12]
[:LPAREN, 12, 13]
"id"
true
tape allocations: 107
tokens allocations: 540019
```

The allocation counts come from Ruby 4.0.10 and vary with the Ruby version.
Both scans cover the same 120,000 tokens. Lexers that use only `emit:` and
`skip:` rules get this saving; keyword tables, channels, and action blocks
can still build tokens during the scan. See
[Token tapes](../reference/tokens-and-locations.md#token-tapes) for the row
accessors.
