# Regexp compatibility

flexr accepts the regular-expression subset that can be represented by its
byte-oriented automaton. All matches start at the current lexer position.

| Ruby construct | Status | Notes and alternative |
|---|---|---|
| Literals, concatenation, alternation | Supported | |
| Unnamed groups and `(?:...)` | Supported | Captures are treated as non-capturing and warn |
| Character classes and ranges | Supported | Includes trailing `-`, POSIX classes, and `&&` intersection |
| Unicode `\p{...}` / `\P{...}` | Supported | Uses the vendored UCD snapshot |
| `*`, `+`, `?` | Supported | Greedy forms only |
| `{n}`, `{n,m}`, `{n,}` | Supported | Explicit bounds may not exceed 1000 |
| `^`, `\A` | Supported | See [start anchors](#start-anchors) |
| `$`, `\z`, `\Z` | Supported | See [end anchors](#end-anchors) |
| `/i`, `/m`, `/x`, `/n` | Supported | Inline forms are supported where Ruby permits them |
| `\d`, `\w`, `\s` | Supported | Unicode-aware with `option :unicode` in UTF-8 |
| `\h`, `\H` | Supported | Hexadecimal digits and their complement |
| Octal escapes such as `\011` | Supported | Match bytes in binary mode and complete encoded characters in UTF-8 |
| `\R` | Supported | Recognizes CRLF as one atomic line break |
| Positive `(?=...)` and negative `(?!...)` lookahead | Supported | See [lookahead](#lookahead) |
| Positive `(?<=...)` and negative `(?<!...)` lookbehind | Supported | See [lookbehind](#lookbehind) |
| Backreferences | Unsupported | Enumerate finite repeated strings, or use states and action checks |
| `\b`, `\B` | Supported | See [word boundaries](#word-boundaries) |
| `\G` | Unsupported | At the start of a rule, omit it: rules already match at the current lexer position |
| `\K` | Unsupported | Use the prefix/suffix state example in `FLEXR-E014` where applicable to preserve token text and location |
| Subexpression calls `\g<...>` | Unsupported | Inline non-recursive expressions; recursive calls need a parser or state stack |
| `\X` | Supported | See [grapheme clusters](#grapheme-clusters) |
| Lazy `*?` and `+?` before a final terminator | Supported | Rule patterns require a longest-match backend. See [lazy quantifiers](#lazy-quantifiers) |
| Other lazy forms and possessive quantifiers | Unsupported | For unescaped single-line quoted text, use `/"[^"\n]*"/`; other patterns need a separate rewrite |
| Atomic groups | Unsupported | Use the delimited-text example in `FLEXR-E014` where applicable; removing atomic groups can change matches |
| Named groups `(?<name>...)` and `(?'name'...)` | Supported | Read values from `captures` in rule actions |
| Conditional groups | Unsupported | Use the finite alternatives shown by `FLEXR-E014` where applicable, or separate rules and state checks |
| Absence groups `(?~X)` | Supported | Rule patterns require a longest-match backend. See [absence groups](#absence-groups) |

Malformed syntax produces `FLEXR-E001`. Unsupported constructs produce
`FLEXR-E014`; the diagnostic help normally names the supported replacement.
Several `FLEXR-E014` diagnostics include concrete
[rule rewrite examples](diagnostics.md#regexp-rewrite-help).
Unknown alphabetic escapes are rejected rather than silently treated as
literals; escaped regexp punctuation remains supported.
Empty matches are rejected with `FLEXR-E005` unless `option :allow_empty_match`
is explicitly enabled, in which case flexr advances to guarantee progress.

## Lazy quantifiers

A rule regexp can end with `P X*? T` or `P X+? T`.

- `P` is literal text and can be empty. Escaped characters count as literal text.
- `X` matches one character. It can be a literal, a character class, or `.`.
- `T` is the rest of the regexp. Every string it matches has the same number
  of characters, such as `*/`, `["']`, or `(?:ab|ba)`.

The token ends after the first `T` that starts after `P`, at the same
position as Ruby. `+?` consumes one `X` before it looks for `T`. For example,
`%r{/\*.*?\*/}m` stops at the first `*/`, and `/'.+?'/` matches all of `'''`.
A terminator that overlaps itself also stops at its first start:
`/""".*?"""/m` consumes the first seven characters of `"""a""""`.
`X` and `T` keep their usual meaning, so `/".*?"/` does not match across
a line feed without `/m`.

`flexr check --warn all` reports `FLEXR-I007` for each lowered regexp, and
`flexr explain` prints the lowered expression.

### Case-insensitive lazy rules

Under `/i`, Ruby can match one character as several characters, and several
characters as one. `/x.*?ß/i` matches all of `xSS`, and `/x.*?ss/i` stops
after `ß` in `xßss`. Flexr folds case one character at a time, so it would
not match `xSS`, and it would end `xßss` after the final `ss`. To keep Ruby's
end, Flexr reports `FLEXR-E014` for a lazy rule under `/i`, including an
inline `(?i)`, in either of these cases:

- A literal character, a bracketed class, or a `\p{...}` property in `P`,
  `X`, or `T` can match a character whose full case fold has several
  characters, such as `ß`, `ẞ`, `İ`, `ŉ`, `ﬁ`, `ﬆ`, or `ᾀ`.
- Two adjacent case-insensitive literal characters in `P` or `T` can match
  the first two characters of such a fold, such as `ss`, `st`, `ff`, `fi`,
  `fl`, or `i` followed by U+0307. For example, `<\/style>` contains `st`,
  which Ruby also matches as `ﬅ` or `ﬆ`.

Other `/i` lazy rules compile, including `/x.*?"/i`, `%r{/\*.*?\*/}mi`,
`/x.*?s/i`, and `/x.*?[s][s]/i`. Ruby does not join `[s][s]` into one
string, so it does not match `ß` there. Regexps with `/n` in a binary lexer
fold only ASCII letters and compile. A `/n` regexp without non-ASCII bytes
in a UTF-8 lexer follows the UTF-8 rules, because Ruby applies the same
folds to UTF-8 input.

The help lists the one-character cases of each character in a
case-sensitive group, which Ruby and Flexr match the same way. The rewrite
no longer matches the multi-character form:

```ruby
rule(/x.*?(?-i:[Ssſ][Ssſ])/i)                 # instead of /x.*?ss/i
rule(/x.*?(?-i:[ßẞ])/i)                       # instead of /x.*?ß/i
```

A class is not literal text, so a changed prefix uses a repeat with a
negative lookahead instead of `*?`. This form also stops at the first
terminator:

```ruby
# instead of %r{<style>.*?</style>}mi
rule(%r{<(?-i:[Ssſ][Tt])yle>(?:(?!</(?-i:[Ssſ][Tt])yle>).)*</(?-i:[Ssſ][Tt])yle>}mi)
```

The check can reject a rule that Ruby matches with one-to-one folds. For
example, Ruby does not apply multi-character folds to `\w` or `[[:alpha:]]`,
but under `option :unicode` a bracketed `[\w]` contains `ß` and is
rejected. A class with more than eight cases, such as `\p{L}`, gets help
without a rewrite. Regexps without lazy quantifiers keep one-to-one case
folding and do not report this error.

Other placements report `FLEXR-E014`. This includes a repeat that is not
last, terminators of different lengths, anchors after `T`, and named
captures. For `/x.*?(?:end|n)/` on `xend`, Ruby stops at `end`, which starts
first, while the first terminator to end is `n`. Lazy quantifiers in pattern
values, `followed_by:`, and `firstmatch` rules also report `FLEXR-E014`. See
the [lowering record](../implementations/20261205_lazy_quantifier_lowering.md)
for the proof and verification.

## Bounded repetition

Repetition remains a symbolic AST node until NFA construction, avoiding large
intermediate trees. In `{n,m}`, `m` must be at least `n`; explicit bounds may
not exceed 1000. `{n,}` uses an unbounded loop after the required copies.

## Octal byte escapes

`\011` and `\x09` both match a tab. An octal escape consumes up to three
octal digits. Begin with `\0` for an unambiguous escape outside a character
class when the value fits in that form. Ruby interprets decimal forms such as
`\1` and `\10` as backreferences when they refer to captures, and flexr
reports `FLEXR-E014` for those references.

In UTF-8, consecutive escaped bytes can form a multibyte character. For
example, `\303\251` and `\303\xA9` both match `é`. In binary mode, `\377`
matches the byte `0xff`.
[Ruby's regexp escape syntax](https://docs.ruby-lang.org/ja/4.0/doc/spec=2fregexp.html)

## Line breaks

`\R` matches CRLF, CR, LF, vertical tab, or form feed. In UTF-8 it also
matches U+0085, U+2028, and U+2029. CRLF is atomic. For example, `/\R\n/`
accepts CRLF followed by an additional LF. A CR followed by LF belongs to
the pair even when the LF falls beyond the end of a candidate token.
See [Ruby's line break syntax](https://docs.ruby-lang.org/en/4.0/Regexp.html#class-Regexp-label-Shorthand+Character+Classes).

## Grapheme clusters

`\X` matches one extended grapheme cluster starting at its current position.
The boundary rules use the vendored Unicode 15.1 data across all backends.
For example, `/\X/` consumes a base letter and its combining accents together,
and `/.\X/` can consume the base letter first and match the remaining accent
as a cluster starting at the next position. A later part of the pattern
cannot take characters back from the cluster.

In binary input, `\X` consumes CRLF together and every other byte individually.
[Unicode Standard Annex #29, revision 43](https://www.unicode.org/reports/tr29/tr29-43.html#Grapheme_Cluster_Boundary_Rules)

## Start anchors

`\A` matches the beginning of the active input source. `^` also matches
immediately after a line feed when another byte follows. Both are zero-width
and can appear in alternatives, groups, and lookahead. An included source
starts at its own byte offset zero. Resuming the parent source restores its
original position and line context.

`pattern(/^a/)` reports `FLEXR-E009`. Use `/^a/` directly in a rule
or use `\A` in a pattern value to assert the start of the source.

## End anchors

| Anchor | Positions where it matches |
|---|---|
| `$` | Before any LF or at the end of the active input source |
| `\z` | At the end of the active input source |
| `\Z` | Immediately before a final LF or at the end of the active input source |

End anchors consume zero bytes. For example, `/a$\nb/` consumes `a\nb`
when the line ends after `a`. On `a\nb`, `/a\Z/` fails because the
LF is followed by `b`. On `a\r\n`, `/a\r\Z/` matches through the CR.

A streamed lexer checks the following bytes before deciding whether it has
reached a line or source end. An included input has its own source end.
The end of a loaded chunk or a candidate token has no effect on the
assertion. Malformed UTF-8 still occupies bytes in the active source.
See [Ruby regexp anchors](https://docs.ruby-lang.org/en/4.0/Regexp.html#class-Regexp-label-Anchors).

## Lookahead

A positive lookahead succeeds when its expression matches a prefix of the
remaining input. A negative lookahead succeeds when no such prefix matches.
Both assertions leave the lexer position unchanged. They can appear inside a
pattern or at its end, and they can inspect bytes beyond the token in the
active input source.

```ruby
rule(/-(?!\d)/, emit: :MINUS)
rule(/-\d+/, emit: :SIGNED_NUMBER)
rule(/a(?=bc)b/, emit: :PREFIX)
```

On `abc`, the last rule consumes `ab` and leaves `c` for the next token.
Longest-match ranking counts the bytes matched by the regexp body.
In longest-match states, `followed_by:` adds its length to the ranking. In a
shortest-match state, the trailer determines eligibility and the body
determines rank. The `firstmatch` backend preserves Ruby's choice of
alternatives. Flexr's vendored case folding applies to these expressions.
For example, Ruby 4.0.9 can match `SS` with `/(?i:ß)(?=a)/u` on `SSa`.
Flexr's case folding for this expression matches the single-character
forms `ß` and `ẞ`. A named group in a successful positive assertion can capture
text beyond the token. A lookahead can read across chunks up to the
`max_lookahead_size` limit.

## Lookbehind

Positive lookbehind succeeds when its expression can match a suffix of
the active source ending at the assertion. Negative lookbehind succeeds
when no such suffix matches. The assertion consumes zero bytes. It may
inspect bytes from earlier tokens, including skipped tokens, in the same
source. An included source starts with its own history.

Use a Ruby regexp for a fixed-width lookbehind that Ruby accepts. Use the
`regexp:` form of `pattern` for lookbehind expressions with variable length.

```ruby
rule(/(?<=:)name/, emit: :LABEL)
rule(pattern(regexp: %q{(?<=[=(,]\s*)/(?:[^/\x5c\x0a]|\x5c.)+/}), emit: :REGEXP)
```

In the second rule, punctuation and any following whitespace can be
separate tokens or skipped input. The regexp token starts at the first
slash. A variable-width lookbehind uses Flexr's regular-language
semantics because Ruby 4.0.9 rejects variable-width lookbehind in this
form. Pattern values can be used with `table`, `direct`, and `auto`.

A fixed-width Ruby regexp can expose named captures from inside a
successful positive lookbehind. A streamed lexer keeps the DFA history
after discarding input and retains the bounded text needed to replay
fixed-width captures when the rule uses them. Looking behind in a live
mutable string can reread its retained prefix after an edit.

## Word boundaries

`\b` matches a position with a word character on exactly one side.
`\B` matches when both sides have the same word status. The
assertions consume no input and can inspect characters outside the token.
The start and end of each input source count as non-word sides.

In a UTF-8 lexer, word characters for these assertions come from the
vendored Unicode 15.1 snapshot. They include alphabetic characters, marks,
decimal digits, connector punctuation, the two join controls, and Latin-1
numbers. Ruby versions with newer Unicode data can classify newly assigned
scalars differently. In a binary lexer, word characters are ASCII letters,
digits, and underscore. Neither assertion changes the character class
used by `\w`. Inside a character class, `[\b]` matches backspace.

```ruby
rule(/\bend\b/, emit: :END)
```

On `end!`, this rule emits `end`. An adjacent word character prevents
the rule from matching `weekend` or `end` followed by a combining mark.

## Absence groups

`(?~X)` matches text containing no substring matched by `X`. The group
can consume line feeds. In UTF-8 it consumes complete Unicode scalars, and
in binary mode it consumes bytes. For example, this rule skips C-style
comments through the first closing delimiter.

```ruby
rule(%r{/\*(?~\*/)\*/}, skip: true)
```

Each occurrence of the forbidden expression must fit within the group's
own span. The normal longest-match rule still applies to the surrounding
pattern, including delimiters that can overlap themselves.

If `X` matches the empty string at every position, the group has an empty
language because every string contains the empty string. When `X` has a
zero-width assertion, its result depends on the input at the position.
A rule consisting of `(?~X)` alone reports `FLEXR-E005` if the group can
match without consuming input and empty matches are disabled.

The compiled automaton uses this language definition in runtime, generated,
and standalone modes. Ruby 4.0.9's regexp matcher, for example, accepts
empty input for `\A(?~a?)\z`; flexr's `(?~a?)` has an empty language.
Likewise, flexr parses `X` as an ordinary alternation in `(?~a|b)`.

Use `table`, `direct`, or `auto` for rule patterns that use absence.
All backends support non-nullable absence expressions in `followed_by:`
because trailing context is evaluated by a DFA. Extended `(?~|...)`
forms report `FLEXR-E014`. Anchors in `X` can constrain either input boundary.

See the [absence implementation record](../implementations/20261122_dfa_absence_groups.md) for the compilation strategy.

## Captures

A rule action can read named groups from the winning regexp.

```ruby
rule(/(?<integer>[0-9]+)\.(?<fraction>[0-9]+)/) do
  emit :DECIMAL, [captures[:integer], captures[:fraction]]
end
```

`captures` returns a frozen hash with symbol keys and frozen string values.
An optional group that did not participate has the value `nil`.
Actions for other patterns and EOF receive an empty hash.

Longest-match backends select the rule and its body and use Ruby's rules
to resolve ambiguous groups within that body. For supported patterns,
they record group positions during the scan. A pattern that exceeds a
tagged automaton limit or needs unsupported context uses regexp replay.
`firstmatch` uses the captures from its selected native match. If two
patterns of the same rule accept the winning body, the first eligible
pattern supplies the captures.

The body excludes `followed_by:` and any prefix accumulated by `more`.
Calling `less` changes the token text and position while captures still
describe the original body. Groups in pattern algebra and trailing context
affect matching and produce no entries in `captures`.

Unnamed groups are treated as grouping syntax and produce `FLEXR-W013`.
Backreferences and calls to capture groups still report `FLEXR-E014`.
See [tagged DFA programs](../implementations/20261124_tagged_capture_programs.md)
for the extraction strategy.
