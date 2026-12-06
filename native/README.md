# flexr-native

`flexr-native` is an optional scanner for CRuby 3.4 and later. It supports
Flexr versions from 2.3 up to 4.0, exclusive. Load it explicitly in an
application with both gems installed.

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
DFA table to the extension. Regenerate Flexr 2 lexers with Flexr 3 when
upgrading to the new artifact schema.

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
string operations. Other actions, invalid input, verbose Ruby warnings, and
calls on a lexer that has consumed part of the input still use the ordinary
token loop. The generated artifact can also be loaded without the native gem.

## Test packed artifacts across Flexr versions

Build the extension with the `native` workflow's commands from the repository
root. Then supply a Flexr compiler and runtime checkout for each schema. The test
generates JSON lexers using the `table` and `direct` backends, verifies that
both native token APIs run, and compares the complete streams with the Ruby
scanner. Flexr 2 packs the row table and uses a literal direct table. Flexr 3
packs both formats and decodes them before handing them to the extension.

```sh
FLEXR_NATIVE_TEST_SCHEMA=2 ruby -I/path/to/flexr-v2/lib -Inative/lib -Itmp/native-build native/test/lexer_test.rb
FLEXR_NATIVE_TEST_SCHEMA=3 ruby -I/path/to/flexr-v3/lib -Inative/lib -Itmp/native-build native/test/lexer_test.rb
```
