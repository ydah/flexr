# Choose rules by the previous token

Some tokens depend on what came before them. In JavaScript-like languages,
`/` after an operand divides, and `/` elsewhere starts a regexp literal. Use
`after_token:` and `not_after_token:` to make a rule eligible only after, or
only not after, certain token types.

## Write the rules

Save this specification as `script.flexr.rb`:

```ruby
require "flexr"

class Script < Flexr::Lexer
  OPERANDS = %i[IDENT NUMBER RPAREN REGEX].freeze

  rule(/[ \t\n]+/, skip: true)
  rule(%r{//[^\n]*}, emit: :COMMENT, channel: :comment)
  rule(/[A-Za-z_]\w*/, emit: :IDENT)
  rule(/[0-9]+/, emit: :NUMBER)
  rule("=", emit: :ASSIGN)
  rule("(", emit: :LPAREN)
  rule(")", emit: :RPAREN)
  rule("/", emit: :DIV, after_token: OPERANDS)
  rule(%r{/(?:[^/\\\n]|\\.)+/[a-z]*}, emit: :REGEX, not_after_token: OPERANDS)
end
```

Save this script as `show.rb`:

```ruby
require_relative "script.flexr"

ARGV.each do |input|
  tokens = Script.new(input).tokens.map { |type, text| "#{type} #{text}" }
  puts "#{input.inspect} => #{tokens.join(" | ")}"
end
```

```sh
ruby show.rb "a / b / c" "x = /b c/g" "(a) / 2" "n = a // half
/ 2"
```

```text
"a / b / c" => IDENT a | DIV / | IDENT b | DIV / | IDENT c
"x = /b c/g" => IDENT x | ASSIGN = | REGEX /b c/g
"(a) / 2" => LPAREN ( | IDENT a | RPAREN ) | DIV / | NUMBER 2
"n = a // half\n/ 2" => IDENT n | ASSIGN = | IDENT a | DIV / | NUMBER 2
```

The previous token is the last token on the default channel. In the last
input, the comment and the line break do not change it, so the `/` on the
second line still follows `IDENT a` and divides. Longest match and priority
apply only among the rules that are eligible at that point. A generated lexer
produces the same tokens:

```sh
flexr generate script.flexr.rb -o script.rb
ruby -e 'require "./script"; p Script.new("x = /b c/g").tokens'
```

```text
[[:IDENT, "x"], [:ASSIGN, "="], [:REGEX, "/b c/g"]]
```

## Catch a filter that can never match

`flexr check` warns when no possible previous token satisfies a filter. Add
this rule after the `DIV` rule:

```ruby
rule("%", emit: :MOD, after_token: :COMMENT)
```

```sh
flexr check script.flexr.rb
```

```text
warning[FLEXR-W027]: rule "%" is never eligible under after_token: [:COMMENT]
  --> script.flexr.rb:14:3
   |
14 |   rule("%", emit: :MOD, after_token: :COMMENT)
   |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  help: name a type that a default-channel rule emits, or remove the filter
  note: the previous token can be the start of input, :error, :IDENT, :NUMBER, :ASSIGN, :LPAREN, :RPAREN, :DIV, :MOD, :REGEX; :COMMENT only appear on non-default channels, which do not count
```

`COMMENT` tokens are on the `:comment` channel, so they never become the
previous token. Remove the rule before you continue.

## Review the change

`flexr diff` compares each lexical state once for each previous token that a
filter names, the start of input, and any other token. Save the lexer as it
was before the filters, with a plain `rule("/", emit: :DIV)` and no `REGEX`
rule, as `nofilter.flexr.rb`:

```ruby
require "flexr"

class Script < Flexr::Lexer
  rule(/[ \t\n]+/, skip: true)
  rule(%r{//[^\n]*}, emit: :COMMENT, channel: :comment)
  rule(/[A-Za-z_]\w*/, emit: :IDENT)
  rule(/[0-9]+/, emit: :NUMBER)
  rule("=", emit: :ASSIGN)
  rule("(", emit: :LPAREN)
  rule(")", emit: :RPAREN)
  rule("/", emit: :DIV)
end
```

```sh
flexr diff nofilter.flexr.rb script.flexr.rb
```

```text
state initial at the start of input:
  "/" at byte 0
  left  :DIV("/") (1 byte, rule 7)
  right no match
state initial after :IDENT:
  no change
state initial after :NUMBER:
  no change
state initial after :RPAREN:
  no change
state initial after :REGEX:
  no change
state initial after other tokens:
  "/" at byte 0
  left  :DIV("/") (1 byte, rule 7)
  right no match
```

After an operand, `/` still divides. Elsewhere, a lone `/` is now unmatched
input because a regexp literal needs at least one character before its
closing slash. Decide whether that input should be an error or needs its own
rule.

See [`rule`](../reference/dsl.md) in the DSL reference for how keyword
tables, delegation, indentation, and nested inputs set the previous token.
