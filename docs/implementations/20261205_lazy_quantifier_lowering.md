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

### Case folding

The proof below assumes that `X`, each character of `P`, and each character of `T` match one input character in Ruby.
Under `/i`, Onigmo breaks this assumption in two ways, which Ruby 3.4.13 and Ruby 4.0.10 share:

- A literal, a bracketed class, or `\p{...}` that contains a character with a multi-character full fold also matches the folded text. `/x.*?ß/i` matches `xSS`, and `/x[ß]/i` matches `xss`. Negated classes, `.`, `\w`, and `[[:alpha:]]` do not.
- Adjacent literals in one string match a character whose full fold they spell. `/x.*?ss/i` stops after `ß` in `xßss`. Ruby keeps literals in separate strings when a class, a group, an escaped space under `/x`, or a case-sensitive literal separates them, so `/x.*?[s][s]/i` does not match `xß`.

`Unicode::CaseFold::FULL` holds the 104 status `F` entries of `CaseFolding.txt`. Unicode 15.0 and 17.0, used by those two Ruby versions, list the same entries, so the vendored 15.1.0 snapshot does too. A spec compares the table with the host Ruby's `String#downcase(:fold)`.
The parser marks nodes built while `/i` is active: literals, non-negated bracketed classes, and `\p{...}` escapes.
After the shape check, `Parser#reject_multi_character_folds` reports `FLEXR-E014` if a marked node in `P`, `X`, or `T` contains a key of `FULL`, or if two adjacent marked literals in `P` or `T` contain the first two characters of a value of `FULL`.
`Parser#adjacent_leaves` finds the adjacent pairs, including pairs across the branches of an alternation in `T`.
Without a case fold of either kind, each node matches one character in Ruby, and Flexr's one-to-one folding matches the same set, so the proof applies.
The check runs only for UTF-8 regexps. Ruby folds only ASCII letters in binary regexps.

The check treats any adjacent pair as one string and every bracketed class alike. It can therefore reject rules that Ruby matches one character at a time, such as `/x(?:s)(?:s).*?"/i` or `[\w]` under `option :unicode`.

The help replaces each offending node with a class of its one-character cases inside `(?-i:...)`. Ruby and Flexr give that class the same meaning.
If an offending node is in `P`, the rewrite would not have a literal prefix, so `Parser#case_sensitive_rewrite` builds `P' (?:(?!T') X')* T'` from the source text of the three parts.
That form ends at the first `T'` that starts after `P'` and stays within the token, because every string in `T'` has one length.
A nested lazy repeat, or a class with more than eight cases, gets help without a rewrite.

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

## Wider forms (2026-12-25)

`Parser` keeps each lazy repeat as an ordinary `Repeat` and remembers it in `@lazy_repeats`. Three steps remove repeats from that table. Whatever is left reports `FLEXR-E014`.

1. `AtomicGroups#greedy_repeats` builds the NFA of the whole regexp. At each boundary between repetitions it compares the characters that can start another repetition with those that can start the rest. If the two sets are disjoint, and the rest neither ends the pattern nor starts with a condition other than a line or source end, at most one choice can succeed. The order of attempts then does not matter, so `X*?` and `X*` match alike, also inside other repeats and with captures. For `$`, `\Z`, and `\z`, the next character is a line feed or nothing, so `X` must not start with a line feed. Repeats inside a lookahead need no proof unless a capture could show which match was taken. Under `/i`, the sets also hold the characters that Ruby's multi-character folds could read first. A regexp with atomic groups skips this step.
2. `P X*? (?=T)` becomes `P (?:(?!T)X)* (?=T)`. Step 1 of the proof gives the end of the token, and the token does not include `T`, so `T` can have any length.
3. `P X*? T` uses the lowering above.

The proof needs one position after `P` and after each `X`. One-character strings are enough for that but not required. If no match of `X` is a proper prefix of another one, the input has at most one split into matches of `X`, and `k` repetitions end at one position `p(k)`. Since `p` increases and every `T` has length `L`, the first `T` to start is still the first to end. `AtomicGroups#prefix_free?` checks `P` without its zero-width parts, and `X`. A text such as `\"` inside a string cannot end the token, because `\` alone is not a match of `X`.

Under `/i`, `P` and `X` keep the narrow shape, because the check for multi-character folds reads single characters.

A random comparison accepted 10,216 of about 65,000 generated patterns and compared each with Ruby on up to 800 inputs. The only differences came from alternations, where Flexr takes the longest match.

## Verification

`spec/lazy_quantifier_spec.rb` runs these checks in about 3 seconds on arm64 macOS with Ruby 3.4.13.

- For 15 shapes and one binary shape, it compares the end of `\A(?:regexp)` in Ruby with `Lexer.recognizer` on every string up to length 8. The alphabet holds the characters of `P`, `X`, and `T`, a line feed where `X` is `.`, and one character outside them. A six-character alphabet stops at length 7. The run covers 1,814,918 inputs. The shapes include self-overlapping `"""`, `**`, `ab|ba`, `+?`, a negated class, escaped terminators, `/i`, `/m`, `/x`, a multibyte terminator, a character class terminator, and a literal continuation after the first quote.
- It tokenizes 60 seeded random strings per shape with a fallback `/./m` rule, both from a String and streamed one byte at a time. Each token must end where a Ruby `\G` scan ends.
- It proves language equality with `include_language` in both directions between each regexp and the pattern-algebra form `pattern(P) + (pattern(X* T) & upto(T))` from the design.
- It compares subset and derivative construction on every input up to length 5.
- It compares runtime, generated, and standalone lexers on 33 inputs, each read from a String and streamed one byte at a time.
- It checks rejection with `FLEXR-E014`, the rewrite in the help text against Ruby on every input up to length 7, the restrictions on `firstmatch`, `followed_by:`, and pattern values, `FLEXR-I007`, and `flexr explain`.

`spec/lazy_quantifier_case_fold_spec.rb` runs these checks in about 6 seconds on the same machine.

- For 10 accepted `/i`, inline `(?i:...)`, and case-sensitive shapes, and for `/x.*?ss/in` in a binary lexer, it compares Ruby's end with `Lexer.recognizer` on every string up to length 8, 7, or 6 for alphabets of up to 5, 6, or more characters. The alphabets include `ß`, `ẞ`, `ſ`, `ﬆ`, `ﬅ`, `ﬁ`, and the Kelvin sign. The run covers 3,913,551 inputs.
- For 16 rejected shapes, it checks `FLEXR-E014` and a witness input on which Ruby's end differs from the end of the rewrite in the help. The rewrite matches each character one to one. It then compares the rewrite's end in Ruby and Flexr on every string up to length 6 over the witness characters and `z`. The shapes cover `ß`, `ẞ`, `ss`, `st`, `ffi`, `i` with U+0307, a Greek pair, an alternation, `/x`, inline `(?i:...)` and `(?i)`, a repeated class, a negated repeat before `ﬁ`, and changed prefixes for `*?` and `+?`.
- It checks that a `/n` regexp without non-ASCII bytes is rejected in a UTF-8 lexer, that large classes and nested repeats get help without a rewrite, and that regexps without lazy quantifiers still compile with one-to-one folding.
- It compares `Unicode::CaseFold::FULL` with the host Ruby's `String#downcase(:fold)` on every codepoint.
- It compares runtime, generated, and standalone lexers with a Ruby `\G` scan on 32 inputs, each read from a String and streamed one byte at a time, and checks that generation fails with `FLEXR-E014` for `/x.*?ss/i`.

`rake test:differential` includes ten lazy patterns, four of them case-insensitive. For these patterns it compares match ends instead of full-string acceptance, and it draws half of their inputs from their own characters. Inputs for case-insensitive patterns also draw `ß`, `ẞ`, `ſ`, `ﬆ`, and `ﬅ`. A failure record stores `oracle: "match_end"` so `verification:replay` uses the same comparison. The task also stops if any of six fold-sensitive lazy patterns compiles, and it prints how many it rejected. Match-end comparisons have no skip path.

Three deliberate faults in the lowering each failed the spec and the differential task within 200,000 cases. The faults were a greedy tail, `upto(T)` without the `X*` restriction, and a tail of `T` alone without `X*`.
