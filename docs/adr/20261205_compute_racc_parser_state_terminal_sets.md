# ADR: Read Racc parser states with the Ruby parse loop

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20261124_compile_parser_state_terminal_sets.md](20261124_compile_parser_state_terminal_sets.md)

## Context

Lexers generated with `--lrama-grammar` accept `next_token(parser_state:)`.
Racc parsers could not use this because nothing computed their state
terminal sets, and the parser did not expose its current state to the lexer.

Racc 1.8 has two parse loops. The C loop in `racc/cparse` keeps the LR state
stack in C. It shows the stack only through debug callbacks, and those
callbacks run only when the parser was generated with `-g` and `@yydebug` is
true. The Ruby loop, `Racc::Parser#_racc_do_parse_rb`, keeps the stack in
`@racc_state` and calls `next_token` only for a state that reads a lookahead.

## Decision

Compute the terminal sets at generation time with `Racc::GrammarFileParser`
and `Racc::States`, the classes the `racc` command uses. A terminal belongs to
a state unless the compressed action table resolves it to the error action.
Default reductions therefore admit terminals without explicit actions, and
`nonassoc` errors stay excluded. This rule matches the Lrama decision.
Character literal terminals such as `'+'` map to `:"+"`. A grammar fails
generation if a `convert` block maps a terminal to anything except its own
Symbol or String.

Add `Flexr::RaccIntegration`. A parser that includes it parses with the Ruby
loop, reads `@racc_state.last` through `racc_parser_state`, and requests
tokens with `next_token_from(lexer)`. That method passes the state to the
lexer and returns character literal kinds as the Strings Racc expects. The
file loads nothing else, so standalone lexers can use it.

## Alternatives considered

Running the C loop with debug callbacks would read the state, but requires a
debug parser and turns on debug output paths. Deriving a fixed `expect:` set
from the grammar would work with the C loop, but it cannot change with the
parser state. That would lose the purpose of the masks.

## Consequences

Parsers that include the integration run the Ruby loop, which is slower than
the C loop. Generate the lexer and parser from the same grammar with the same
Racc version, because state numbers form the contract between them. Racc is
a generation-time dependency for this option. The generated lexer and the
integration do not load the grammar compiler. `yyparse` is outside this
decision and keeps the parser's default loop.
