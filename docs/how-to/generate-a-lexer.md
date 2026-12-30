# Generate a lexer

Generate a Ruby artifact from a `.flexr` specification:

```sh
flexr path/to/lexer.flexr -o path/to/lexer.rb
```

A [rule file](../reference/cli.md#lex-style-rule-files) contains definitions,
rules and a Ruby class. Separate those sections with `%%`. Save this example
as `lexer.flexr` and run `flexr generate lexer.flexr -o lexer.rb`.

```text
DIGIT [0-9]
%emits INTEGER
%%
[ \t\r\n]+  skip
{DIGIT}+    emit :INTEGER, text.to_i
%%
class Lexer < Flexr::Lexer
end
```

The generator expands named patterns, compiles the DFA and embeds it in the
class. It preserves Ruby actions and methods for execution when the generated
lexer runs. If a pattern depends on data available only at runtime, define a
[Ruby lexer class](run-a-lexer-at-runtime.md) in your application.

## RBS signatures

```sh
flexr generate path/to/lexer.flexr -o path/to/lexer.rb --rbs sig/lexer.rbs
```

`--rbs` writes a signature for the lexer class. `token_type` is a union of the
Symbol kinds the lexer can emit. Flexr reads them from `emit :KIND` actions, `[emits: ...]`
attributes, `%emits` declarations, keyword tables and
indentation tokens. The signature types `next_token`, `tokens`,
`each_token`, and `racc_next_token` with that union, so Steep reports a
misspelled kind in an `expect:` array. Token values are `untyped`.

If a rule action can emit a kind Flexr cannot read, and the lexer has no
`%emits` declaration, `token_type` is `Symbol`. Declare the kinds with `%emits`
to narrow it. Flexr uses the declaration as the list of kinds such actions can
emit.

To check code that calls a generated lexer, generate the calculator example
with a signature. Run these commands in a new directory, with `FLEXR` set to a
Flexr checkout:

```sh
mkdir -p lib sig
cp "$FLEXR/examples/calculator/lexer.flexr" lib/calculator.flexr
flexr generate lib/calculator.flexr -o lib/calculator_lexer.rb --rbs sig/calculator_lexer.rbs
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

Commit generated files to spare consumers a generation step, or
generate them in the build when the source is the only artifact you distribute.
The opening comment names the Flexr version and the source file to edit.
The payload digest, Unicode version, backend, and other generation settings
appear at the end of the Ruby code, before any `__END__` data.

## Check committed files in CI

Add `--check` to the command that generates your files:

```sh
flexr generate lib/lexer.flexr -o lib/lexer.rb --rbs sig/lexer.rbs --check
```

The command writes nothing. It exits with status 1 and names each output file
that is missing or differs from what it would write:

```text
error: lib/lexer.rb is out of date; run the same command without --check
```

Keep the options and the specification path the same as when you generate, and
run the command from the same directory. The output depends on them and on the
Flexr version, so pin the version in `Gemfile.lock`. A file that Git checked
out with CRLF line endings still matches.

`flexr export` accepts `--check` too, for a committed
[editor grammar](export-editor-grammars.md).
