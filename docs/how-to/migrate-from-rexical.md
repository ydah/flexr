# Migrate from Rexical

Import a Rexical specification with:

```sh
flexr import scanner.rex -o lexer.flexr
```

The importer translates these parts of the file:

| Rexical | flexr |
|---|---|
| `macro` | Expanded into each pattern as text, as Rexical does |
| `option ignorecase` | `%option caseless` |
| `:STR` and `:str` states | `%x STR` and `%s str` |
| `self.state = :STR` and `self.state = nil` | `begin_state :STR` and `begin_state :initial` |
| `[:word, text]` and `[:digit, text.to_i]` | `emit(:word, text)` and `emit(:digit, text.to_i)` |
| No action, or an action that returns `nil` | `skip` |

A rule such as `.*(?=$)` can match an empty string, and then Rexical repeats it at the same
position forever. The importer writes `.+(?=$)` for a rule that repeats one character and does not
change the state.

It reports an action with other Ruby code, a pattern that flexr does not
support, any other pattern that can match an empty string, and `inner` code. Such an import
exits with status 1 and writes no file. Add `--draft` to write the rules that it
could translate, with an action that raises in place of each one that it could
not. The header, `inner` code, and footer become comments.

Rexical uses first-match semantics while flexr uses longest-match semantics.
The importer reports that semantic boundary and searches for concrete
counterexamples when it finds overlapping rules. Treat every reported witness
as a migration review item.

After rewriting actions and reviewing overlaps:

```sh
flexr check lexer.flexr --warn all
flexr lexer.flexr -o lexer.rb
```

Do not enable `%backend firstmatch` merely to hide a migration difference.
Choose it when the lexer must keep Rexical's rule order. It selects the first
matching rule in declaration order and needs no `option`. `flexr check` uses
`FLEXR-W010` to report potential differences from longest match. See
[`firstmatch`](../explanation/backends.md#firstmatch).

## Backreferences in copied regexps

A string rule that must close with its opening quote uses a backreference.
Flexr expands a backreference when the referenced group can match only a few
strings, 16 by default. Save this specification as `quotes.flexr`:

```text
%%
[ \t\n]+  skip
(?<quote>["'])[^"'\n]*\k<quote>  emit :STRING
%%
class Quotes < Flexr::Lexer
end
```

```sh
flexr check quotes.flexr
flexr quotes.flexr -o quotes.rb
ruby -e 'require "./quotes"; p Quotes.new(%q{"it" '"'"'x'"'"'}).tokens'
```

```text
[[:STRING, "\"it\""], [:STRING, "'x'"]]
```

The check prints nothing. A string that opens with `"` and ends with `'` is
unmatched input. See [Backreferences](../reference/regexp.md#backreferences)
for the expansion limit and the forms that remain unsupported.

## Lazy quantifiers in copied regexps

Rexical rules are Ruby regexps, and many stop at the first closing delimiter
with `*?` or `+?`. Flexr compiles these when a literal prefix comes first, the
repeated part is one character, and only terminators of one length follow.
Save this specification as `comments.flexr`:

```text
%%
[ \t\n]+  skip
[a-z]+  emit :WORD
(?m:<!--.*?-->)  emit :COMMENT
%%
class Comments < Flexr::Lexer
end
```

```sh
flexr explain comments.flexr --rule 2
```

```text
rule 2: [/(?m:<!--.*?-->)/]
  /(?m:<!--.*?-->)/ lowered to `<!--` · ((`.`* · `-->`) ∩ upto(`-->`))
```

The lowered expression ends at the first `-->`, as Ruby does. `flexr check`
reports other lazy forms as `FLEXR-E014` with a rewrite. See
[Lazy quantifiers](../reference/regexp.md#lazy-quantifiers).
