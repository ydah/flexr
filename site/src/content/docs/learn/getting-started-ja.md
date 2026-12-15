---
title: Ruby で最初のレキサを書く
description: 規則ファイルから Ruby のレキサを生成し、キーワードと識別子を区別します。
---

**レキサ**は入力文字列を読み、単語や記号に種類を付けて返します。
ここでは `if iffy` を読み、最初の単語をキーワード、次の単語を識別子として返すレキサを作ります。

## キーワードと識別子の規則

Ruby 3.4 以降で `gem install flexr` を実行し、次の内容を `words.flexr` に保存します。

```text
%%
[ \t\n]+  skip
"if"      emit :IF
[a-z]+    emit :IDENT
%%
class Words < Flexr::Lexer
end
```

2 つの `%%` の間に、入力のパターンと、一致したときに実行する Ruby のコードを書きます。
`skip` は空白を読み飛ばします。
`emit :IDENT` は、一致した文字列を値に持つ `:IDENT` トークンを返します。
2 つ目の `%%` の後には、生成するレキサのクラスを定義します。

## 規則の確認とレキサの生成

```sh
flexr check words.flexr
flexr generate words.flexr -o words.rb
ruby -r ./words.rb -e 'p Words.new("if iffy").tokens'
```

```text
[[:IF, "if"], [:IDENT, "iffy"]]
```

先頭の `if` には、キーワードの規則と識別子の規則がどちらも 2 文字一致します。
優先度と一致長が同じなので、先に書いたキーワードの規則が選ばれます。
次の単語 `iffy` には、識別子の規則が 4 文字一致します。
こちらは一致長が勝るため、`if` と `fy` に分かれません。

規則を変えるときは `words.flexr` を編集し、もう一度 `generate` を実行します。
