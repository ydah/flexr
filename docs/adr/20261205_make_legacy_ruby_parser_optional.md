# ADR: Require the parser gem only when generating for legacy Ruby

- Status: Superseded by `20261208_check_legacy_ruby_with_cruby_grammar.md`
- Decision date: 2026-12-05
- Related: [20260809 what pure ruby means](20260809_what_pure_ruby_means.md)

## Context

Ordinary generation on Ruby 3.4 and later uses Prism. Flexr::Source::LegacyRuby uses the parser gem to check whether the emitted source parses as Ruby 2.5 or 3.0. Installing parser for every consumer also installs ast.

## Decision

Require parser when the generator selects a legacy target. Report the missing dependency with its Gemfile entry before writing the output.

## Consequences

People who generate legacy artifacts must declare parser on the build host. Their standalone artifacts retain the embedded runtime.
