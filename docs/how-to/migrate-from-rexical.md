# Migrate from Rexical

Import a Rexical specification with:

```sh
flexr import scanner.rex -o lexer.flexr.rb
```

Rexical uses first-match semantics while flexr uses longest-match semantics.
The importer reports that semantic boundary and searches for concrete
counterexamples when it finds overlapping rules. Treat every reported witness
as a migration review item.

After rewriting actions and reviewing overlaps:

```sh
flexr check lexer.flexr.rb --warn all
flexr lexer.flexr.rb -o lexer.rb
```

Do not enable `backend :firstmatch` merely to hide a migration difference. It
is experimental, requires `option :experimental`, and generation performs a
differential check against the table matcher.

## Lazy quantifiers in copied regexps

Rexical rules are Ruby regexps, and many stop at the first closing delimiter
with `*?` or `+?`. Flexr compiles these when a literal prefix comes first, the
repeated part is one character, and only terminators of one length follow.
Save this specification as `comments.flexr.rb`:

```ruby
require "flexr"

class Comments < Flexr::Lexer
  rule(/[ \t\n]+/, skip: true)
  rule(/[a-z]+/, emit: :WORD)
  rule(/<!--.*?-->/m, emit: :COMMENT)
end
```

```sh
flexr explain comments.flexr.rb --rule 2
```

```text
rule 2: [/<!--.*?-->/m]
  /<!--.*?-->/m lowered to `<!--` · ((`.`* · `-->`) ∩ upto(`-->`))
```

The lowered expression ends at the first `-->`, as Ruby does. `flexr check`
reports other lazy forms as `FLEXR-E014` with a rewrite. See
[Lazy quantifiers](../reference/regexp.md#lazy-quantifiers).
