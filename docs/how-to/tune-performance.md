# Tune performance

Measure a representative input before changing the backend:

```sh
ruby -Ilib benchmark/run.rb --spec examples/json/lexer.flexr
bundle exec rake bench:regression
```

Use `%token_kind yield` when the consumer streams tokens and does not need an
intermediate token array. Use generated mode to move DFA construction out of
application startup. Use `%backend auto` or `%backend direct` for patterns such as
`\p{L}` that need large tables. In measurements, `tokens` ran about four times as fast as with
`table`. `auto` also selects `direct` for standalone lexers, and compares memory and lookup costs
for the smaller tables of other lexers. `:table` and
`:direct` preserve the same longest-match semantics.

Use `emit :KIND` for tokens whose value is the unchanged matched text. For example,
`":"  emit :COLON` avoids invoking an action block for every separator.
Use Ruby expressions for value conversions and state transitions. The JSON example
uses this form for punctuation.

Acceleration is an optimization over the DFA, not a second matcher. `%accel
auto` selects an available safe path, while `:strscan`, `:regexp`, and `:none`
make the choice explicit. Trailing context disables region acceleration for the
affected rule and emits `FLEXR-W012` unless acceleration is disabled.

Explicit `%accel strscan` can also scan a complete token in one native call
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
`Lexer.tape` stores those as integer rows. With simple `emit :KIND` and `skip` rules,
it retains the input and builds text, values, and locations on demand. Save
this script as `tape.rb` in a Flexr checkout:

```ruby
require_relative "graphql_lexer"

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
ruby -Ilib exe/flexr generate examples/graphql/lexer.flexr -o graphql_lexer.rb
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
tape allocations: 97
tokens allocations: 240087
```

The allocation counts come from Ruby 4.0.10 and vary with the Ruby version.
Both scans cover the same 120,000 tokens. Lexers that use only `emit :KIND` and
`skip` rules get this saving; keyword tables, channels, and action blocks
can still build tokens during the scan. See
[Token tapes](../reference/tokens-and-locations.md#token-tapes) for the row
accessors.

## Generate from a representative corpus

`flexr generate --profile` measures how a corpus drives the DFA. For starting
bytes of long tokens, it can replace the DFA loop with a Ruby regexp scan
after proving that the scan ends at the same byte and selects the same rule.
Save this markup lexer as `markup.flexr`:

```text
%%
"<"\/?[a-z]+">"  emit :TAG
&[a-z]+;         emit :ENTITY
[^<&]+           emit :TEXT
%%
class Markup < Flexr::Lexer
end
```

Create a small corpus with long runs of UTF-8 text, then generate the lexer
with and without the profile:

```sh
mkdir -p corpus
ruby -e '3.times { |i| File.write("corpus/page#{i}.html", "<p>" + "Ünïcödé text runs " * 40 + "</p>\n<p>" + "naïve café résumé " * 40 + "</p>\n") }'
flexr generate markup.flexr --profile 'corpus/*.html' -o markup_profiled.rb
flexr generate markup.flexr -o markup_plain.rb
grep '^# profile-strategies' markup_profiled.rb
```

```text
# profile-strategies: {"loops":{},"whole_tokens":{"initial":[110,195]}}
```

`whole_tokens` lists the starting bytes that use a verified regexp scan:
110 is `n`, and 195 is the first byte of `Ü` in UTF-8. To compare both lexers
on a larger input, save this script as `compare.rb`:

```ruby
require "benchmark"

input = (File.read("corpus/page0.html") * 2000).freeze
results = %w[markup_plain.rb markup_profiled.rb].map do |path|
  scope = Module.new
  load "./#{path}", scope
  lexer = scope::Markup
  time = Array.new(5) { Benchmark.realtime { 10.times { lexer.new(input).tokens } } }.min
  [path, lexer.new(input).tokens, time]
end
puts "same tokens: #{results[0][1] == results[1][1]}"
results.each { |path, _, time| puts format("%-20s %.3fs", path, time) }
```

```sh
ruby compare.rb
```

```text
same tokens: true
markup_plain.rb      2.914s
markup_profiled.rb   0.602s
```

Times vary by machine. An empty `whole_tokens` object means the profile found
no region that qualifies for whole-token regexp scanning. See
[Profile-selected whole-token expressions](../explanation/backends.md#profile-selected-whole-token-expressions)
for the conditions.

## Try the optional native scanner

`flexr-native` is a separate gem with a C scanner for generated DFA lexers.
The `flexr` gem stays pure Ruby unless an application loads the native gem.
With a compatible version of Flexr installed, build and install the add-on
from a checkout with CRuby 3.4 or later and a C compiler:

```sh
cd native
gem build flexr-native.gemspec
gem install ./flexr-native-0.1.0.gem
cd ..
```

Generate the JSON example with the native action encoder. It lets
`Lexer.new(input).tokens` scan a whole input in C when the actions are simple:

```sh
ruby -rflexr/native/generator -S flexr generate examples/json/lexer.flexr -o json_lexer.rb
```

Save this script as `compare.rb`:

```ruby
require "benchmark"
require "json"
require "flexr/native"
require_relative "json_lexer"

input = JSON.generate(Array.new(20_000) { |i| { "id" => i, "name" => "item #{i}", "ok" => i.even?, "price" => i * 1.5 } }).freeze
results = [true, false].map do |native|
  Flexr.native = native
  time = Array.new(5) { Benchmark.realtime { JsonExample::Lexer.new(input).tokens } }.min
  [JsonExample::Lexer.new(input).tokens, time]
end
puts "tokens: #{results[0][0].size} same tokens: #{results[0][0] == results[1][0]}"
puts format("native %.3fs Ruby %.3fs", results[0][1], results[1][1])
```

```sh
ruby compare.rb
```

```text
tokens: 360001 same tokens: true
native 0.022s Ruby 0.141s
```

Times vary by machine and Flexr version. A lexer generated without the
encoder can still use the native scanner on eligible inputs to find token
boundaries. Ruby runs every action on that path. That can be slower than the Ruby scanner, so measure it
with `Flexr.native = false` as above. See the
[flexr-native README](../../native/README.md) for the inputs and lexers that
use the native path.
