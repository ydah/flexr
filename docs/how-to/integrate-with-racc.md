# Integrate with Racc

flexr exposes the conventional `racc_next_token` method, so a parser can use a
lexer without an adapter. Save the following rules as `lexer.flexr`.

```text
%emits INTEGER PLUS
%%
[ \t\r\n]+  skip
[0-9]+      emit :INTEGER
"+"         emit :PLUS
%%
class Lexer < Flexr::Lexer
end
```

Run `flexr generate lexer.flexr -o lexer.rb` and load the generated file.

```ruby
require_relative "lexer"
lexer = Lexer.new("12 + 3")
lexer.racc_next_token # => [:INTEGER, "12"]
```

At EOF the method returns `[false, "$end"]`. Keep the names in `%emits` aligned
with the `token` declarations of the grammar. Compare the names with
`flexr check lexer.flexr --grammar parser.y`.

A parser adapter that already knows which terminals are valid at its current
position can pass their Symbols to `lexer.racc_next_token(expect: terminals)`.
The adapter needs to provide this array for each request. See
[parser-driven lexing](parser-driven-lexing.md) for examples.

## Show where a syntax error is

Racc gives `on_error` only the value of the token. Write `%token_kind struct`
before the first `%%` line of the rule file, and keep the last token in the
parser to get its location.

```ruby
---- inner

def parse(lexer)
  @lexer = lexer
  do_parse
end

def next_token
  @token = @lexer.next_token
  @token ? [@token.type, @token.value] : [false, "$end"]
end

def on_error(_id, _value, _stack)
  raise Racc::ParseError, "unexpected end of input" unless @token

  location = @token.location
  raise Racc::ParseError, "#{location.line_begin}:#{location.column_begin}: unexpected #{@token.value.inspect}"
end
```

## Use parser state contexts

A lexer generated with `--racc-grammar` selects the terminal set of the
parser's current LR state. Generate the lexer and the parser from the same
grammar with the same Racc version so their state numbers agree. The racc gem
is needed at generation time only.

```sh
flexr generate lexer.flexr --racc-grammar parser.y -o lexer.rb
racc -o parser.rb parser.y
```

Include `Flexr::RaccIntegration` in the parser and request tokens with
`next_token_from`:

```ruby
---- header
require "flexr/racc_integration"

---- inner
include Flexr::RaccIntegration

def parse(lexer)
  @lexer = lexer
  do_parse
end

def next_token
  next_token_from(@lexer)
end
```

`next_token_from` passes `racc_parser_state` to
`lexer.next_token(parser_state:)` and returns `[false, "$end"]` at EOF.
Literal terminals such as `'+'` use `:+` in the lexer, and the integration
returns them to Racc as `"+"`. Racc's C parse loop does not expose its state
stack, so `do_parse` from the integration uses Racc's Ruby parse loop, which
is slower. `yyparse` keeps the default loop and cannot use parser states.

The terminal sets follow the [Lrama rules](integrate-with-lrama.md#use-parser-state-contexts),
including default reductions and `nonassoc` errors. Check for ties before
generating the lexer:

```sh
flexr check lexer.flexr --racc-grammar parser.y --warn-as-error
```

The complete executable lexer is in
[examples/with_racc](../../examples/with_racc/README.md). Generate the lexer
before running a parser build if the parser should consume a committed Ruby
artifact.

Generate a complete working example with `flexr new NAME --parser racc`.
Follow the [calculator tutorial](../tutorial/build-a-calculator-parser.md#racc)
to build and test it.
