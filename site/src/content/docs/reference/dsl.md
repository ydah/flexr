---
title: Rule files and the Ruby DSL
description: The stable lexer specification methods and their role.
---

For `flexr generate`, save rules in a `.flexr`, `.l`, or `.lex` file. Two lines containing `%%` separate declarations, rules, and the Ruby class. Each rule has a pattern followed by whitespace and a Ruby action. See [Getting started](/flexr/learn/getting-started/) for a complete file.

Use `%emits` for token kinds, `%token_kind` for the token representation, and `%backend` for the matching strategy. A declaration such as `DIGIT [0-9]` defines a pattern you can reuse as `{DIGIT}`.

## Ruby runtime

Ruby applications can declare rules directly on a subclass of `Flexr::Lexer`.

| API | Purpose |
| --- | --- |
| `rule(pattern, skip: false, emit: nil, followed_by: nil)` | Register a matching rule and action |
| `use(rule_set)` | Insert rules from a module extended with `Flexr::Rules` |
| `on_eof` | Define end-of-input behavior |
| `emits(*kinds)` | Declare token kinds for diagnostics and parser integration |
| `state(name)` | Define a named start condition |
| `all_states` | Apply a rule to every state |
| `backend(name)` | Choose longest-match `table`, `direct`, or `auto`, or rule-order `firstmatch` |
| `token_kind(name)` | Choose the token return shape |
| `encoding(name)` | Select the input encoding contract |
| `option(name)` | Enable an explicit compiler option |
| `accel(name)` | Configure acceleration where compatible |

The default backends use [longest-match semantics](/flexr/concepts/matching-semantics/). `firstmatch` selects the first matching rule. The repository's [DSL reference](https://github.com/ydah/flexr/blob/main/docs/reference/dsl.md) includes option defaults and examples.
