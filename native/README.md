# flexr-native

`flexr-native` is an optional scanner for Flexr 4.x on CRuby 3.4 and later.
Installing it compiles a C extension, so it needs a C compiler.

```sh
gem install flexr-native
```

Load it explicitly in an application with both gems installed.

```ruby
require "flexr/native"

tokens = MyGeneratedLexer.new(input).tokens
Flexr.native = false
```

The extension receives a dense DFA table packed as little-endian 32-bit
integers. It validates all dimensions, byte classes, and transition targets
before scanning. It returns the winning rule index and exclusive byte offset.
The existing Ruby scanner continues to run actions and track source locations.

Generated lexers use the artifact schema and runtime ABI of the installed
Flexr version. Flexr loads the matching packed artifact before passing the
DFA table to the extension.

The adapter uses fully compiled, single-state DFAs on stable inputs. Streaming
input, lazy compilation, parser expectations, runtime guards, and recovery
paths use Flexr's Ruby scanner. The native scanner leaves Ruby's longest-match
ranking intact and preserves the existing backup handling.

To build the gem from a checkout of the repository:

```sh
cd native
gem build flexr-native.gemspec
```

## Materialize a whole input

Generate with the optional action encoder to use whole-input scanning through
`Lexer.new(input).tokens`.

```sh
ruby -rflexr/native/generator -S flexr generate lexer.flexr -o lexer.rb
```

```ruby
require "flexr/native"
require_relative "lexer"

tokens = MyGeneratedLexer.new(input).tokens
```

This path checks the same DFA and can emit array tokens for simple actions
such as `emit :TYPE`, `skip`, boolean and nil values, `text.to_f`, and
`text.byteslice(1...-1)`. It requires a single state and the standard Ruby
string operations. Other actions, invalid input, verbose Ruby warnings, and
calls on a lexer that has consumed part of the input still use the ordinary
token loop. The generated artifact can also be loaded without the native gem.

## Test packed artifacts

Build the extension with the `native` workflow's commands, then run the parity
tests from the repository root. They compare the generated `table` and `direct`
lexers with the Ruby scanner through both native token APIs.

```sh
bundle exec ruby -Ilib -Inative/lib -Itmp/native-build native/test/lexer_test.rb
```
