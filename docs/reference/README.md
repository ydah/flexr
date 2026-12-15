# Reference

For generation, start with [rule files](cli.md#lex-style-rule-files).
Use the [Ruby DSL](dsl.md) to declare a lexer at runtime and the
[runtime reference](runtime.md) to consume tokens from either kind of lexer.

## Reference pages

- [Ruby DSL](dsl.md) — runtime class methods and defaults.
- [Runtime](runtime.md) — initialization, token iteration, input sources, and
  limits.
- [Actions](actions.md) — methods available inside rule and EOF actions.
- [Tokens and locations](tokens-and-locations.md) — exact return shapes and
  offsets.
- [Testing](testing.md) — RSpec and Minitest assertions and token snapshots.
- [Errors](errors.md) — exception and input-recovery behavior.
- [Regexp compatibility](regexp.md) — supported syntax and alternatives.
- [CLI](cli.md) — commands, options, output, and exit statuses.
- [Diagnostics](diagnostics.md) — diagnostic code catalog.
- [Ruby LSP](ruby-lsp.md) — hover, navigation, and completion for runtime lexer classes.
- [Language server](language-server.md) — semantic highlighting and lexical
  diagnostics for files written in a lexer's language.
- [Generated artifacts](generated-artifacts.md) — rule compilation, output
  headers, dependencies, and standalone files.
- [Public API](public-api.md) — stable, experimental, and internal boundaries.
- [Compatibility](compatibility.md) — Ruby, Unicode, backend, and artifact
  compatibility commitments.
