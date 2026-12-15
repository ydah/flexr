# Profiling a lexer

Start with a repeatable input. A lexer can spend most of its time allocating token values even when the automaton is small. Record the Ruby version, JIT settings, backend, input size and token API together.

## Inspect the machine

From a checkout, use the same rule file for both commands.

```shell
bundle exec ruby exe/flexr stats examples/json/lexer.flexr
bundle exec ruby exe/flexr explain examples/json/lexer.flexr
```

Compare the state count with the number of byte classes and the size of each transition table. A change to a single character class can affect every row. The backup bound in the explanation measures how far the scanner may read after recording a match.

## Measure the consumer

Generate the lexer once, outside the measured loop. This example measures consumption by a parser and checks the number of tokens.

```shell
bundle exec ruby exe/flexr examples/json/lexer.flexr -o json_lexer.rb
```

```ruby
require_relative "json_lexer"

input = ('{"answer":42}' * 10_000).freeze
times = Array.new(7) do
  lexer = JsonExample::Lexer.new(input)
  count = 0
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  count += 1 while lexer.next_token
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  raise "unexpected token count" unless count == 50_000
  elapsed
end
puts "%.2f MB/s" % (input.bytesize / times.drop(2).sort[2] / 1_000_000)
```

If your application uses `tokens`, repeat the measurement with that API. It can batch simple actions. For a comparison across backends, check the token values and locations on a small input first.

See [performance measurements](https://github.com/ydah/flexr/blob/main/docs/perf-log.md) and the [benchmark suite](https://github.com/ydah/flexr/tree/main/benchmark).
