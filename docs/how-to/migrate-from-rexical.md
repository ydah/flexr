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

Do not enable `backend :firstmatch` merely to hide a migration difference.
Choose it when the lexer must keep Rexical's rule order. It selects the first
matching rule in declaration order and needs no `option`. `flexr check` uses
`FLEXR-W010` to report potential differences from longest match. See
[`firstmatch`](../explanation/backends.md#firstmatch).
