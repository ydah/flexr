# Build a calculator lexer

This tutorial takes one specification through runtime execution, diagnostics,
generation, and generated execution. The complete rule file is
[`examples/calculator/lexer.flexr`](../../examples/calculator/lexer.flexr).

## 1. Install flexr

```sh
gem install flexr
```

For a checkout, use the bundle and add `lib` to Ruby's load path:

```sh
bundle install
bundle exec ruby -Ilib exe/flexr check examples/calculator/lexer.flexr
```

## 2. Read the specification

```text
%emits EQ ASSIGN IF IDENT INTEGER PLUS
%%
[ \t\r\n]+        skip
"=="              emit :EQ
"="               emit :ASSIGN
"if"              emit :IF
[a-z_][a-z0-9_]*  emit :IDENT
[0-9]+            emit :INTEGER, text.to_i
"+"               emit :PLUS
%%
module CalculatorExample
  class Lexer < Flexr::Lexer
  end
end
```

`%emits` is a declaration used by diagnostics and parser integration. It does
not create constants and is not required for `emit` to work.

The `==` rule is longer than `=`, so it wins even though both rules are active.
The input `if` matches both the keyword and identifier rules with equal length;
the keyword rule appears first, so it wins. The input `ifx` is longer under the
identifier rule and therefore becomes one identifier token.

## 3. Run the rules in Ruby

```sh
ruby -Ilib -rjson -rflexr -e '
  path = "examples/calculator/lexer.flexr"
  Object.class_eval(Flexr::Source.ruby_source(path), path)
  puts JSON.generate(CalculatorExample::Lexer.new("if ifx == = 12 + 3").tokens)
'
```

Expected output:

```json
[["IF","if"],["IDENT","ifx"],["EQ","=="],["ASSIGN","="],["INTEGER",12],["PLUS","+"],["INTEGER",3]]
```

`Flexr::Source.ruby_source` turns the rule file into a Ruby class definition.
This example evaluates that definition in the current process, so only run it
on trusted files. The lexer compiles its DFA on first use.

## 4. Validate the specification

```sh
flexr check examples/calculator/lexer.flexr --format json
```

An empty JSON array means that the specification produced no errors or selected
warnings. Use `--warn all` to include the full warning catalog.

## 5. Generate Ruby

```sh
flexr examples/calculator/lexer.flexr -o /tmp/calculator_lexer.rb
```

The generator reads the patterns and directives before the second `%%`.
It embeds the compiled tables in the lexer class and keeps the Ruby actions
and methods from the rule file.

## 6. Run the generated lexer

```sh
ruby -Ilib -e 'require "json"; load ARGV.fetch(0); puts JSON.generate(CalculatorExample::Lexer.new("if ifx == = 12 + 3").tokens)' /tmp/calculator_lexer.rb
```

The output must match runtime mode. `rake modes:equivalence` checks this
relationship for every committed example.

## 7. Inspect the contract

```sh
flexr tokens examples/calculator/lexer.flexr
flexr stats examples/calculator/lexer.flexr
flexr explain examples/calculator/lexer.flexr --rule 1
```

See [rule files](../reference/cli.md#lex-style-rule-files) for syntax and the
[CLI reference](../reference/cli.md) for output and exit-status behavior.
