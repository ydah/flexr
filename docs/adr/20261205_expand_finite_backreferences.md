# ADR: Expand backreferences to bounded captures into alternatives

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20260809_leftmost_longest.md / Decision](20260809_leftmost_longest.md#decision), [20261122_named_captures_of_selected_rule.md / Decision](20261122_named_captures_of_selected_rule.md#decision)

## Context

A lexer DFA cannot remember arbitrary captured text, so `Flexr::Regexp::Parser` reported every backreference as `FLEXR-E014`. Common lexer rules repeat a capture from a small set. For example, `/(?<q>["'])(?:\\.|(?!\k<q>).)*\k<q>/` pairs the closing quote with the opening quote. When the capture matches one string from a finite set, the backreference describes a regular language: one copy of the rule for each string.

Expansion multiplies the pattern. Each capture string produces one copy of everything from the first referenced capture to the last reference, and several captures multiply their counts. Without a bound, a capture such as `([a-z]{3})` or a repetition of a large class would build very large alternations and spend memory before the DFA state limit applies. The bound has to be the same everywhere flexr parses a rule regexp. Otherwise a lexer that compiles at runtime could fail in generated code, in standalone code, in a firstmatch replay regexp, or in `flexr check`.

Ruby applies case-insensitive matching separately at the capture and at the reference. With Ruby 3.4.13, `/(?i:(a))\1/` matches `AA` and not `Aa`, while `/(a)(?i:\1)/` matches `aA`.

## Decision

`Flexr::Regexp::Parser` expands a backreference (`\N`, `\k<N>`, `\k<-N>`, `\k<name>`, `\k'name'`) when each referenced capture matches exactly once before its references. The capture must not be inside a repetition, an alternative, or a lookaround. Its contents can use only literals, character classes without properties or negation, alternatives, and bounded repetition. For each combination of capture strings, the parser fixes each capture to its string, replaces each reference with that string, and joins the copies as an alternation. Alternation keeps the longest-match meaning that flexr already uses.

Bounds:

- Each referenced capture can match at most 16 distinct strings by default. Strings that differ only in case count separately, so `(?i:(abcd))` has 16 strings. `option max_backreference_expansion: n` sets this count to an Integer from 1 to 256 (`Regexp::Parser::MAX_REFERENCE_EXPANSION`). `DSL::BackreferenceExpansion.validate!` rejects other values with `ArgumentError`, both in the DSL and in `Source::PrismReader`.
- Each capture string is at most 64 bytes in the regexp encoding (`Regexp::Parser::MAX_REFERENCE_BYTES`). The option does not change this limit.
- The product of the string counts of all referenced captures is at most 256 (`Regexp::Parser::MAX_REFERENCE_EXPANSION`), regardless of the option.
- Enumeration has a budget of 16,384 candidate strings per pattern (`Regexp::Parser::MAX_REFERENCE_WORK`). The parser charges each concatenation and character class against the budget before it builds the strings. It checks the byte bound from the longest prefix and suffix before it concatenates them.

The parser can enforce these bounds early without wrongly rejecting a capture. Each intermediate set is either a subset of the final set or maps into it one-to-one when a fixed suffix is appended. If an intermediate set exceeds the count or byte limit, the final set does too. A rejection reports `FLEXR-E014` with a note that names the limit that was reached.

The capture copy matches its string exactly. Each reference copy applies the case flag in effect at that reference, so mixed flags such as `(?i:(a))(?-i:\1)` behave as in Ruby. In UTF-8, a case-insensitive reference requires an ASCII capture.

Named groups stay in each copy. The tagged capture program or the Ruby replay regexp therefore reports the group's name, matched text, and byte range for the selected rule body.

The option travels with the specification options. Every place that parses a rule regexp receives it: `Automaton::Compiler`, `Automaton::TaggedCompiler`, `Unicode::ReferenceRegexp`, `Regexp::Matcher`, `Automaton::Analysis`, firstmatch scanning, `Trace`, trailing-context compilation, `Flexr.parse_pattern`, the Rouge exporter, and `flexr fix`. `Unicode::ReferenceRegexp` and `Automaton::DfaCache` include the option in their cache keys. Generated and standalone lexers keep it in their options payload, and `flexr check`, `explain`, and `trace` copy it into the lexer they compile. `Generated.install!` writes the value into the configuration directly, so standalone output does not embed the DSL module `DSL::BackreferenceExpansion`, and the standalone runtime core stays within its size budget.

## Out of scope

- Subexpression calls such as `\g<1>`. They still report `FLEXR-E014`. The owner is undecided.
- References to captures inside a repetition, an optional branch, or a lookaround, which can match zero or several times. The owner is undecided.
- Case-insensitive references to non-ASCII captures in UTF-8. With Ruby 3.4.13, `/(é)(?i:\1)/` matches `éÉ`, but flexr has not checked Onigmo's comparison for every case-folding form, so it rejects these references. The owner is undecided.
- Sharing the part of a pattern that lies between a capture and its references instead of copying it into each alternative. The owner is undecided.

## Alternatives considered

- One limit of 256 for each capture and for the product. This accepts 256-way expansions without a request, and a single large class such as `\w` multiplies everything between the capture and the reference. A small default with an explicit option keeps large expansions visible in the specification.
- An option per rule or per regexp. The DSL has no per-rule regexp options, and the option must reach paths that see only the lexer configuration, such as firstmatch replay and trailing-context compilation. A lexer-level option uses the existing options payload.
- Limiting only the total size of the expanded AST. A size limit reached after expansion has already spent the memory. A per-capture count, a per-string byte limit, and a work budget charged before each product keep memory bounded before expansion.
- Comparing captured text in actions or with a runtime check. Then the DFA would not reflect the language that selects the rule, and longest-match selection would differ from the rule's meaning.

## Consequences

Lexers can pair delimiters drawn from a small set without hand-written alternations, and diagnostics name the limit that a rejected rule exceeded. A specification that needs more strings raises the count explicitly. The hard limits of 64 bytes and 256 alternatives still apply.

Copies multiply whatever sits between the first referenced capture and the last reference. A large class in that span, such as `\p{Alpha}`, gets one copy per alternative. Compile time grows accordingly, at the same rate as the equivalent hand-written alternation. On one development machine, a 16-way firstmatch rule with `\p{Alpha}` inside the span took about 10 seconds either way. Moving such parts outside the span avoids the cost.

Generated artifacts gain one optional integer in their options hash. Existing artifacts load unchanged, and lexers without backreferences compile as before.
