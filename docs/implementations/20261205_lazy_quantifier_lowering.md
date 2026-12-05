# Lowering for lazy quantifiers before terminators of one length

The accepted shape and its contract are in [20261205_lower_lazy_quantifiers_before_fixed_length_terminators.md / Decision](../adr/20261205_lower_lazy_quantifiers_before_fixed_length_terminators.md#decision).

## Construction

`Regexp::Parser#parse_quantified` reads `*?` and `+?` only when the `?` follows the quantifier directly.
Under `/x`, Ruby reads `a* ?` as a nested greedy repeat, so the parser keeps rejecting it.
After `Parser#parse` reads the whole regexp, `Parser#lower_lazy_repeat` flattens the top-level sequence and checks the shape.
The parser marks nodes that come from literal characters, so a class such as `[ab]` cannot form part of `P`.
`Parser#fixed_width` returns the number of characters in each string of `T`, or `nil` when the strings differ in length.

The parser returns `Seq(P, FirstEnding(Seq(Star(X), T)))`, with an extra `X` before `FirstEnding` for `+?`.
`AST::FirstEnding#lazy_lowering` holds the text that `FLEXR-I007` and `flexr explain` print.
`Regexp::AST.lazy_lowering` reads it, and the compiler, the oedipus_lex importer, and `flexr explain` use it to recognize a lowered regexp.
`Regexp::Normalizer` keeps `FirstEnding` around its normalized child.
Derivative construction reuses the existing `first_ending` term from pattern algebra.
Subset construction compiles the child DFA in `Automaton::Compiler#compile_operation`, removes the transitions out of accepting states with `DFAOperations.first_ending`, and minimizes the result before it inserts the DFA into the enclosing NFA.

## Proof sketch

Positions count characters. `X` matches one character, so `X*` is closed under prefixes.
Every string in `T` has length `L ≥ 1`.

1. Ruby. After `P`, `X*?` tries `k = 0, 1, ...` and stops at the first `k` such that the next `k` characters match `X` and some `t` in `T` matches at offset `k`. Because `X*` is prefix closed, no `t` in `T` matches at an offset `j < k`. The match is `w = P u t` with `|u| = k`.
2. `w` without `P` is in `FirstEnding(X* T)`. A proper prefix `v` of `u t` in `X* T` ends with some `t'` that starts at `|v| - L < k`. Its preceding text is a prefix of `u` and is therefore in `X*`, which contradicts step 1.
3. A string `u t` in `FirstEnding(X* T)` that the input begins with is the match from step 1. If an earlier offset `j < k` started a `t'`, then `u[0, j] t'` would be a proper prefix in `X* T`.
4. `FirstEnding(X* T)` equals `(X* T) ∩ upto(T)`. The second language excludes every proper prefix that ends with some `t'` in `T`, not only those in `X* T`. Such a prefix ends with a `t'` that starts before offset `k`, so the text before `t'` is a prefix of `u`, lies in `X*`, and puts the prefix in `X* T` as well.
5. `FirstEnding` produces a prefix-free language, so at most one string can match at a position. Longest match therefore returns Ruby's end, and rule ranking compares that length with other rules.
6. For `+?`, Ruby consumes one `X` before the first test, so the same argument applies after `P X`.

The DFA reads bytes. Every string in `X* T` consists of whole characters, so a byte prefix of an accepted string that is also in `X* T` ends on a character boundary.
The equal-length argument applies to character counts, so `(?:»|")` has terminators of one length although `»` takes two bytes.

The proof fails for `/x.*?(?:end|n)/`. On `xend`, Ruby stops at `end`, which starts at offset 0. `n` ends first, at offset 2.

## Verification

`spec/lazy_quantifier_spec.rb` runs these checks in about 3 seconds on arm64 macOS with Ruby 3.4.13.

- For 15 shapes and one binary shape, it compares the end of `\A(?:regexp)` in Ruby with `Lexer.recognizer` on every string up to length 8. The alphabet holds the characters of `P`, `X`, and `T`, a line feed where `X` is `.`, and one character outside them. A six-character alphabet stops at length 7. The run covers 1,814,918 inputs. The shapes include self-overlapping `"""`, `**`, `ab|ba`, `+?`, a negated class, escaped terminators, `/i`, `/m`, `/x`, a multibyte terminator, a character class terminator, and a literal continuation after the first quote.
- It tokenizes 60 seeded random strings per shape with a fallback `/./m` rule, both from a String and streamed one byte at a time. Each token must end where a Ruby `\G` scan ends.
- It proves language equality with `include_language` in both directions between each regexp and the pattern-algebra form `pattern(P) + (pattern(X* T) & upto(T))` from the design.
- It compares subset and derivative construction on every input up to length 5.
- It compares runtime, generated, and standalone lexers on 33 inputs, each read from a String and streamed one byte at a time.
- It checks rejection with `FLEXR-E014`, the rewrite in the help text against Ruby on every input up to length 7, the restrictions on `firstmatch`, `followed_by:`, and pattern values, `FLEXR-I007`, and `flexr explain`.

`rake test:differential` includes seven lazy patterns. For these patterns it compares match ends instead of full-string acceptance, and it draws half of their inputs from their own characters. A failure record stores `oracle: "match_end"` so `verification:replay` uses the same comparison.

Three deliberate faults in the lowering each failed the spec and the differential task within 200,000 cases. The faults were a greedy tail, `upto(T)` without the `X*` restriction, and a tail of `T` alone without `X*`.
