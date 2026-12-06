# Generate a lexer

Generate a Ruby artifact from a `.flexr.rb` specification:

```sh
flexr path/to/lexer.flexr.rb -o path/to/lexer.rb
```

Generation is static by default. Prism reads the source, resolves supported
constant and expression forms, compiles the same DFA model used by runtime
mode, and replaces DSL calls with a compiled installation payload. Ordinary
Ruby constants, comments, requires, and non-DSL code remain in the file.

## Static expressions

The default path accepts regexp and string literals, arrays and hashes of
supported values, constants, ranges, interpolation whose values are static,
`.freeze`, and `Regexp.union`. Constants follow Ruby source order. A call whose value depends on runtime state raises
`FLEXR-E017`. See the [static-expression reference](../reference/generated-artifacts.md)
for the exact boundary.

## Dynamic specifications

```sh
flexr path/to/lexer.flexr.rb --eval -o path/to/lexer.rb
```

`--eval` executes the specification and is therefore limited to trusted build
inputs. It is useful when a pattern is assembled by a method or external
configuration, but it removes the static-analysis guarantee and can make the
artifact depend on the build environment.

## RBS signatures

```sh
flexr generate path/to/lexer.flexr.rb -o path/to/lexer.rb --rbs sig/lexer.rbs
```

`--rbs` writes a signature for the lexer class. `token_type` is a union of the
Symbol kinds the lexer can emit. Flexr reads them from `emit:`, `emits:`,
`emit :KIND` in rule actions, `emits` declarations, keyword tables, and
indentation tokens. The signature types `next_token`, `tokens`,
`each_token`, and `racc_next_token` with that union, so Steep reports a
misspelled kind in an `expect:` array. Token values are `untyped`.

If a rule action can emit a kind Flexr cannot read, and the lexer has no
`emits` declaration, `token_type` is `Symbol`. Declare the kinds with `emits`
to narrow it. Flexr uses the declaration as the list of kinds such actions can
emit. `--rbs` requires static generation.

To check code that calls a generated lexer, generate the calculator example
with a signature. Run these commands in a new directory, with `FLEXR` set to a
Flexr checkout:

```sh
mkdir -p lib sig
cp "$FLEXR/examples/calculator/lexer.flexr.rb" lib/calculator.flexr.rb
flexr generate lib/calculator.flexr.rb -o lib/calculator_lexer.rb --rbs sig/calculator_lexer.rbs
grep token_type sig/calculator_lexer.rbs
```

```text
    type token_type = :EQ | :ASSIGN | :IF | :IDENT | :INTEGER | :PLUS
    type token = [token_type, untyped]
    def next_token: (?expect: Array[token_type]?, ?parser_state: Integer?) -> token?
    def racc_next_token: (?expect: Array[token_type]?) -> (token | [false, "$end"])
```

Save a consumer with a misspelled kind as `lib/consumer.rb`:

```ruby
require_relative "calculator_lexer"

lexer = CalculatorExample::Lexer.new("x == 1")
lexer.next_token(expect: [:IDENT, :EQ])
lexer.next_token(expect: [:INTEGR])
```

Add a `Steepfile` that loads the generated signature and the signatures
shipped with the flexr gem:

```ruby
target :app do
  signature "sig"
  check "lib/consumer.rb"
  library "flexr"
end
```

```sh
steep check
```

The command exits with status 1 and reports the misspelled kind:

```text
lib/consumer.rb:5:25: [error] Cannot pass a value of type `::Array[::Symbol]` as an argument of type `(::Array[::CalculatorExample::Lexer::token_type] | nil)`
│   ::Array[::Symbol] <: (::Array[::CalculatorExample::Lexer::token_type] | nil)
│     ::Array[::Symbol] <: ::Array[::CalculatorExample::Lexer::token_type]
│       ::Symbol <: ::CalculatorExample::Lexer::token_type
│         ::Symbol <: (:EQ | :ASSIGN | :IF | :IDENT | :INTEGER | :PLUS)
│           ::Symbol <: :EQ
│
│ Diagnostic ID: Ruby::ArgumentTypeMismatch
│
└ lexer.next_token(expect: [:INTEGR])
                           ~~~~~~~~~

Detected 1 problem from 1 file
```

Steep 2.1.0 reports the call on line 5 and accepts line 4. Regenerate the
signature whenever the lexer's token kinds change.

## Reproducible builds

Commit generated files when downstream consumers should not need Prism, or
generate them in the build when the source is the only artifact you distribute.
The opening comment names the Flexr version and the source file to edit.
The payload digest, Unicode version, backend, and other generation settings
appear at the end of the Ruby code, before any `__END__` data. Use the digest
and `generated:verify` in CI to detect stale committed output.
