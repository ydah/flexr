# flexr documentation

Start with the [documentation index](../doc/Index.md) or open the
[Flexr Reference Manual](../doc/manual/manual.md) for the complete workflow on one page.

The documentation is organized by reader intent. The executable specifications
under `examples/` are the source of truth for commands and token output; prose
pages explain how to use those specifications.

## Choose a path

| You want to... | Read |
|---|---|
| Build your first lexer | [Build a calculator lexer](tutorial/build-a-calculator-lexer.md) |
| Generate a working parser project | [Build a calculator parser](tutorial/build-a-calculator-parser.md) |
| Run a specification | [Run at runtime](how-to/run-a-lexer-at-runtime.md) |
| Generate Ruby | [Generate a lexer](how-to/generate-a-lexer.md) |
| Ship one file | [Deploy a standalone lexer](how-to/deploy-a-standalone-lexer.md) |
| Run the lexer in JavaScript | [Generate a JavaScript lexer](how-to/generate-a-javascript-lexer.md) |
| Add states or trailing context | [States](how-to/use-states.md), [trailing context](how-to/use-trailing-context.md) |
| Integrate a parser | [Racc](how-to/integrate-with-racc.md), [Lrama](how-to/integrate-with-lrama.md) |
| Migrate an existing lexer | [flex](how-to/migrate-from-flex.md), [Rexical](how-to/migrate-from-rexical.md), [oedipus_lex](how-to/migrate-from-oedipus-lex.md) |
| Report lexer changes in pull requests | [Lexer comparison action](../actions/lexer-diff/README.md) |
| Upgrade flexr | [to 2.0](migration-v2.md), [to 3.0](migration-v3.md), [to 4.0](migration-v4.md) |
| Look up exact behavior | [Reference](reference/README.md) |
| Understand design trade-offs | [Explanation](explanation/) |

## Tutorial

- [Build a calculator lexer](tutorial/build-a-calculator-lexer.md)
- [Build a calculator parser](tutorial/build-a-calculator-parser.md)

## How-to

- [Try the Playground demos](how-to/try-playground-demos.md)
- [Run a lexer at runtime](how-to/run-a-lexer-at-runtime.md)
- [Generate a lexer](how-to/generate-a-lexer.md)
- [Deploy a standalone lexer](how-to/deploy-a-standalone-lexer.md)
- [Certify a generated lexer](how-to/certify-a-generated-lexer.md)
- [Generate a JavaScript lexer](how-to/generate-a-javascript-lexer.md)
- [Use states](how-to/use-states.md)
- [Use trailing context](how-to/use-trailing-context.md)
- [Choose rules by the previous token](how-to/choose-rules-by-previous-token.md)
- [Reject a match from an action](how-to/reject-a-match.md)
- [Handle errors](how-to/handle-errors.md)
- [Track token locations](how-to/track-token-locations.md)
- [Highlight a language with the language server](how-to/highlight-with-the-language-server.md)
- [Export editor grammars](how-to/export-editor-grammars.md)
- [Integrate with Racc](how-to/integrate-with-racc.md)
- [Integrate with Lrama](how-to/integrate-with-lrama.md)
- [Review lexer changes](how-to/review-lexer-changes.md)
- [Migrate from flex](how-to/migrate-from-flex.md)
- [Migrate from Rexical](how-to/migrate-from-rexical.md)
- [Migrate from oedipus_lex](how-to/migrate-from-oedipus-lex.md)
- [Tune performance](how-to/tune-performance.md)

## Reference

- [DSL](reference/dsl.md)
- [Runtime](reference/runtime.md)
- [Actions](reference/actions.md)
- [Tokens and locations](reference/tokens-and-locations.md)
- [Errors](reference/errors.md)
- [Regexp compatibility](reference/regexp.md)
- [CLI](reference/cli.md)
- [Diagnostics](reference/diagnostics.md)
- [Language server](reference/language-server.md)
- [Generated artifacts](reference/generated-artifacts.md)
- [Public API](reference/public-api.md)
- [Compatibility](reference/compatibility.md)

## Explanation

- [Matching semantics](explanation/matching-semantics.md)
- [Runtime versus generated](explanation/runtime-vs-generated.md)
- [Backends](explanation/backends.md)
- [Unicode and encoding](explanation/unicode-and-encoding.md)
- [Security model](explanation/security-model.md)

The [performance log](perf-log.md), [architecture decisions](adr/README.md),
[implementation records](implementations/README.md),
[internals notes](internals/README.md), and [release procedure](RELEASING.md)
are maintainer-facing documents.
