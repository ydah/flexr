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
ruby -rflexr/native/generator -S flexr generate examples/json/lexer.flexr.rb -o json_lexer.rb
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
