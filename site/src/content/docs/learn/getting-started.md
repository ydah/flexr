---
title: Getting started
description: Write a rule file, inspect how flexr matches input, and generate a Ruby lexer.
---

flexr turns text into tokens. This example reads `if total == 42` and returns a keyword, an identifier, an operator, and an integer.

[Read the getting-started guide in Japanese](../getting-started-ja/)

## Install

```sh
gem install flexr
```

## Write the rules

Save this file as `lexer.flexr`. The first `%%` starts the rules. The second starts the Ruby section where you define the lexer class.

```text
%emits INTEGER PLUS EQ ASSIGN IF IDENT
%%
[ \t\n]+          skip
[0-9]+            emit :INTEGER, text.to_i
"=="              emit :EQ
"="               emit :ASSIGN
"if"              emit :IF
[a-z_][a-z0-9_]*  emit :IDENT
"+"               emit :PLUS
%%
class Lexer < Flexr::Lexer
end
```

The default strategy takes the longest match. For `==`, the two-character rule wins over `=`. For `if`, the keyword and identifier rules both match two characters at equal priority. The keyword wins because it comes first.

## Inspect the matches

```sh
flexr check lexer.flexr
flexr trace lexer.flexr --input 'if total == 42'
```

## Generate and run the Ruby lexer

```sh
flexr generate lexer.flexr -o lexer.rb
ruby -r ./lexer.rb -e "p Lexer.new('if total == 42').tokens"
```

```text
[[:IF, "if"], [:IDENT, "total"], [:EQ, "=="], [:INTEGER, 42]]
```

The [runtime guide](/flexr/learn/runtime-mode/) and [generation guide](/flexr/learn/generation/) cover the deployment trade-off. The repository contains a complete [calculator tutorial](https://github.com/ydah/flexr/blob/main/docs/tutorial/build-a-calculator-lexer.md).
