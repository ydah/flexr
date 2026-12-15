# Choose rules by the previous token

Some tokens depend on what came before them. In JavaScript-like languages,
`/` after an operand divides, and `/` elsewhere starts a regexp literal. Use
`after_token:` and `not_after_token:` to make a rule eligible only after, or
only not after, certain token types.

## Write the rules

Save this specification as `script.flexr`:

```text
%%
[ \t\n]+        skip
"//"[^\n]*      [channel: :comment] emit :COMMENT
[A-Za-z_]\w*    emit :IDENT
[0-9]+          emit :NUMBER
"="             emit :ASSIGN
"("             emit :LPAREN
")"             emit :RPAREN
"/"             [after_token: [:IDENT, :NUMBER, :RPAREN, :REGEX]] emit :DIV
"/"(?:[^/\\\n]|\\.)+"/"[a-z]*  [not_after_token: [:IDENT, :NUMBER, :RPAREN, :REGEX]] emit :REGEX
%%
class Script < Flexr::Lexer
end
```

Save this script as `show.rb`:

```ruby
require_relative "script"

ARGV.each do |input|
  tokens = Script.new(input).tokens.map { |type, text| "#{type} #{text}" }
  puts "#{input.inspect} => #{tokens.join(" | ")}"
end
```

```sh
flexr generate script.flexr -o script.rb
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
apply only among the rules that are eligible at that point. To inspect the
tokens for just the regexp example, run this command.

```sh
ruby -e 'require "./script"; p Script.new("x = /b c/g").tokens'
```

```text
[[:IDENT, "x"], [:ASSIGN, "="], [:REGEX, "/b c/g"]]
```

## Catch a filter that can never match

`flexr check` warns when no possible previous token satisfies a filter. Add
this rule after the `DIV` rule:

```text
"%"  [after_token: :COMMENT] emit :MOD
```

```sh
flexr check script.flexr
```

```text
warning[FLEXR-W027]: rule "%" is never eligible under after_token: [:COMMENT]
  --> script.flexr:10:1
   |
10 | "%"  [after_token: :COMMENT] emit :MOD
   | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  help: name a type that a default-channel rule emits, or remove the filter
  note: the previous token can be the start of input, :error, :IDENT, :NUMBER, :ASSIGN, :LPAREN, :RPAREN, :DIV, :MOD, :REGEX; :COMMENT only appear on non-default channels, which do not count
```

`COMMENT` tokens are on the `:comment` channel, so they never become the
previous token. Remove the rule before you continue.

## Review the change

`flexr diff` compares each lexical state once for each previous token that a
filter names, the start of input, and any other token. Save the lexer as it
was before the filters, with a plain `"/"  emit :DIV` and no `REGEX`
rule, as `nofilter.flexr`:

```text
%%
[ \t\n]+        skip
"//"[^\n]*      [channel: :comment] emit :COMMENT
[A-Za-z_]\w*    emit :IDENT
[0-9]+          emit :NUMBER
"="             emit :ASSIGN
"("             emit :LPAREN
")"             emit :RPAREN
"/"             emit :DIV
%%
class Script < Flexr::Lexer
end
```

```sh
flexr diff nofilter.flexr script.flexr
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
