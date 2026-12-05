# flexr-native

Optional CRuby scanner for Flexr. The `flexr` gem has no dependency on this
extension. Load it explicitly in an application with both gems installed.

```ruby
require "flexr/native"

tokens = MyGeneratedLexer.new(input).tokens
Flexr.native = false
```

The extension receives a dense DFA table packed as little-endian 32-bit
integers. It validates all dimensions, byte classes, and transition targets
before scanning. It returns the winning rule index and exclusive byte offset;
the existing Ruby scanner continues to run actions and track source locations.

The adapter uses fully compiled, single-state DFAs on stable inputs. Streaming
input, lazy compilation, parser expectations, runtime guards, and recovery
paths use Flexr's Ruby scanner. The native scanner leaves Ruby's longest-match
ranking intact and preserves the existing backup handling.

Build from the repository with CRuby and a C compiler.

```sh
cd native
gem build flexr-native.gemspec
```

## Materialize a whole input

Generate with the optional action encoder to use whole-input scanning through
`Lexer.new(input).tokens`.

```sh
ruby -rflexr/native/generator -S flexr generate lexer.flexr.rb -o lexer.rb
```

```ruby
require "flexr/native"
require_relative "lexer"

tokens = MyGeneratedLexer.new(input).tokens
```

This path checks the same DFA and can emit array tokens for simple actions
such as `emit :TYPE`, `skip`, boolean and nil values, `text.to_f`, and
`text.byteslice(1...-1)`. It requires a single state and the standard Ruby
string operations. Other actions, invalid input, verbose Ruby warnings, and calls on a lexer that has consumed
part of the input still use the ordinary token loop. The generated artifact can
also be loaded without the native gem.
