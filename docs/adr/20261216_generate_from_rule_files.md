# ADR: Generate scanners from rule files

- Status: Proposed
- Decision date: 2026-12-16
- Related: [Ruby DSL](20260809_spec_is_plain_ruby.md#decision), [Static analysis](20260809_static_analysis_by_default.md#decision), [Legacy targets](20261205_make_legacy_ruby_parser_optional.md#decision), [Syntrix PR #50](https://github.com/ydah/syntrix/pull/50)

## Context

Flexr already has a rule format with separate declarations, patterns and Ruby
actions. The generator converted those rules into Ruby calls and read them back
through Prism. Supporting Ruby files as a second input also required deciding
which Ruby expressions to evaluate and which to reject. The runtime DSL has
no such requirement because Ruby executes the class definition directly.

## Decision

Accept `.flexr`, `.l` and `.lex` files as generator inputs.
`Flexr::Source::RuleFile` records the rules and their source locations while
reading the file. The generator copies Ruby actions and helpers into the
scanner without executing the specification. Keep `Flexr::Lexer` and its
Ruby DSL available to applications that build lexers at runtime.

Use the public `Syntrix.parse` and `Syntrix.check` APIs from Syntrix 0.1.1
for transformations that need Ruby token locations or target syntax checks.
An isolated runtime needs the lexer class boundary. A line containing
`__END__` may be part of a heredoc. A legacy target needs syntax validation
against its own grammar. Generated scanners have no Syntrix dependency.

## Alternatives considered

Keeping a Ruby file reader would require a second implementation of the DSL
or execution of the user's source during generation. A general Ruby parser
would also add a dependency for callers who only supply rule files.

## Consequences

Users generating from `.flexr.rb` files must move their declarations and rules
into the [rule file format](../reference/cli.md#lex-style-rule-files).
The CLI drops `--eval` and `flexr fix`. Users who rely on dynamic Ruby
declarations can continue to use the runtime DSL.
