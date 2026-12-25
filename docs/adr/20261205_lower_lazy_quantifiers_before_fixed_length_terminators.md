# ADR: Lower a final lazy repeat before terminators of one length to the first terminator

- Status: Proposed
- Decision date: 2026-12-05
- Related: `20260809_leftmost_longest.md`, `20261122_pattern_algebra.md`, `20261122_stable_explicit_firstmatch.md`

## Context

Hand-written Ruby lexers often delimit comments and strings with a lazy repeat, such as `%r{/\*.*?\*/}m`, `/".*?"/`, and `/<!--.*?-->/m`.
`Flexr::Regexp::Parser` rejected every lazy quantifier with `FLEXR-E014`.
A lazy repeat selects its match by backtracking order, while Flexr ranks rules by the length of a DFA match ([leftmost longest](20260809_leftmost_longest.md)).
Removing the `?` makes the repeat greedy, so `/".*?"/` would run to the last quote on the line.
Authors had to rewrite these rules as negated classes or absence groups, and `flexr fix` carried a special case that rewrote only `/".*?"/` and `/'.*?'/`.

For a regexp that ends with `P X*? T`, Ruby 3.4.13 returns the match in which `T` starts after the fewest repetitions of `X`.
That match can also be described as a regular language when every string in `T` has the same number of characters.
In that case the occurrence of `T` that starts first also ends first.
The text Ruby matches is then the unique string in `X* T` with no proper prefix in `X* T`.
The [pattern algebra](20261122_pattern_algebra.md) already defines `upto(T)` as text through the first completed `T`, so this language is `(X* T) ∩ upto(T)`.
Because no string in this language is a proper prefix of another, longest match at a position selects the same text as Ruby.

Terminators of different lengths break this argument.
On `xend`, Ruby matches `/x.*?(?:end|n)/` through `end`, which starts first.
The first terminator to end is `n`, so the language above would stop after `xen`.

## Decision

Flexr compiles a rule regexp whose whole body is `P X*? T` or `P X+? T`.

- `P` is a sequence of literal characters. Escapes and `/i` case folding count as literal characters. `P` can be empty.
- `X` is one character: a literal, a character class, or `.`.
- `T` is everything after the repeat. It is a concatenation or alternation of single characters in which every string has the same, nonzero number of characters.
- Groups without a quantifier do not change the shape, so `/"(.*?)"/` and `/".*?"x/` are accepted. In the second, `T` is `"x`.

The parser lowers `P X*? T` to `P · FirstEnding(X* · T)` and `P X+? T` to `P · X · FirstEnding(X* · T)`.
`FirstEnding(L)` keeps the strings in `L` that have no proper prefix in `L`. It is equal to `(X* · T) ∩ upto(T)` for this shape.
The lowered rule takes part in rule ranking like any other regexp, in runtime, generated, and standalone lexers.

Under `/i` in a UTF-8 regexp, Ruby matches `ß` as `ss` and `ss` within one literal string as `ß`, using the full case folds of `CaseFolding.txt`.
Flexr folds one character to one character, so such a fold can change where the token ends or whether it matches.
The parser reports `FLEXR-E014` for a lowered rule in which a case-insensitive literal, bracketed class, or `\p{...}` property can match a character with a multi-character full fold, or in which two adjacent case-insensitive literals in `P` or `T` can match the first two characters of such a fold.
The help lists the one-character cases of those characters in `(?-i:...)`. When the prefix changes, it uses the negative-lookahead form below, because a class is not literal text.

Every other `*?` and `+?` reports `FLEXR-E014`. The help shows a negative-lookahead rewrite for terminators of different lengths.
`??`, `{n,m}?`, and possessive quantifiers keep their existing negated-class help.
Lazy quantifiers in pattern values, `followed_by:`, `firstmatch` rules, and regexps with named captures also report `FLEXR-E014`.

`flexr check --warn all` reports `FLEXR-I007` with the lowered expression, and `flexr explain` prints it under the rule.
`flexr fix` no longer rewrites `/".*?"/` to an absence group, because that rule now compiles.

### Amendment (2026-12-25)

`P` and `X` can be any pattern in which no match is the start of another one. A lazy repeat that the next character ends compiles as a greedy one in every pattern and backend. `P X*? (?=T)` compiles to the negative-lookahead form below, which is exact there because the token does not include `T`. The [implementation record](../implementations/20261205_lazy_quantifier_lowering.md#wider-forms-2026-12-25) has the proofs.

## Out of scope

- Lazy quantifiers with the `firstmatch` backend. That backend runs Ruby regexps and keeps alternative order across chunk boundaries, which needs a separate check. The owner is undecided.
- Terminators of different lengths, a variable-length continuation after `T`, and lazy repeats inside other repeats or alternatives.
- Lowering Ruby's multi-character case folds. Lazy rules where they can apply report `FLEXR-E014`. Other regexp constructs keep Flexr's one-to-one folding.
- Pattern values and trailing context. In pattern algebra, `pattern(/".*?"/) + "x"` would mean a different language from Ruby's `/".*?"x/`, so authors write `upto` directly.

## Alternatives considered

A negative lookahead, `P (?:(?!T) X)* T`, also handles terminators of different lengths.
It turns the rule into a context-dependent pattern: the assertion inspects bytes that can lie beyond the token.
When one terminator is a prefix of another, as in `(?:a|ab)`, longest match selects `ab` where Ruby selects `a`.
The `FLEXR-E014` help still suggests this rewrite for terminators of different lengths, where it agrees with Ruby when no terminator is a prefix of another.

The compiler could build the product `(X* · T) ∩ upto(T)` as written. `FirstEnding(X* · T)` has the same language and avoids constructing `Σ* · T` and the product.
The [implementation record](../implementations/20261205_lazy_quantifier_lowering.md) gives the proof.

Treating `T` as only the first atom after the repeat would reject `/".*?"x/`.
Ruby continues past a `"` that is not followed by `x`, which is the first occurrence of the literal `"x`, so the whole remainder is the terminator.

The parser could expand multi-character folds into alternatives, such as `(?:ß|ẞ|ss)` for `ß`.
The terminator would then have strings of different lengths, so the proof above no longer applies.
Ruby also applies these folds only inside one literal string and to some classes, and on Ruby 3.4.13 and 4.0.10 `/ss/i` matches `Sẞ`, so the expansion would have to copy Onigmo's rules.
Rejecting these rules keeps the end exact.

Matching lazy rules with Ruby at scan time would let a native regexp choose the token. That conflicts with [keeping DFA rule selection authoritative](20260809_accel_not_scanner.md).

## Consequences

Common comment and string rules compile without rewriting and end at the same position as Ruby.
Specifications that failed with `FLEXR-E014` for these rules now compile. No accepted specification changes its tokens.
The parser accepts a narrow shape, so some lazy rules still need a manual rewrite or `upto`.
Case-insensitive rules such as `%r{<style>.*?</style>}mi` report `FLEXR-E014` because `st` also matches `ﬆ`, and the rewrite in the help drops that match.
`flexr fix` and the Ruby LSP add-on lose a quick fix that no longer applies.
