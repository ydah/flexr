---
title: Ruby で最初のレキサを書く
description: 字句規則を書き、仕様を直接実行した結果と、生成したレキサの結果を比べます。
---

レキサは入力文字列を読み、キーワードや識別子といった種類を付けて返します。
ここでは `if iffy` を読み、最初の単語をキーワード、次の単語を識別子として返すレキサを作ります。

## 規則を書く

Ruby 3.4 以降で `gem install flexr` を実行し、次の内容を `words.flexr.rb` に保存します。

```ruby
require "flexr"

class Words < Flexr::Lexer
  rule(/[ \t\n]+/, skip: true)
  rule("if", emit: :IF)
  rule(/[a-z]+/, emit: :IDENT)
end
```

`skip: true` を指定した規則は空白を読み飛ばします。
`emit: :IDENT` は、一致した文字列を値に持つ `:IDENT` トークンを返します。

## 仕様を実行する

```sh
ruby -r ./words.flexr.rb -e 'p Words.new("if iffy").tokens'
```

```text
[[:IF, "if"], [:IDENT, "iffy"]]
```

先頭の `if` には、キーワードの規則と識別子の規則がどちらも2文字一致します。
優先度と一致長が同じなので、先に書いたキーワードの規則が選ばれます。
二つ目の単語 `iffy` では、識別子の規則が4文字に一致します。
こちらは一致長が勝るため、`if` と `fy` に分かれません。

## レキサを生成する

```sh
flexr check words.flexr.rb
flexr generate words.flexr.rb -o words.rb
ruby -r ./words.rb -e 'p Words.new("if iffy").tokens'
```

生成した `words.rb` でも、同じ二つのトークンが得られます。
規則を変えるときは `words.flexr.rb` を編集し、もう一度 `generate` を実行します。
