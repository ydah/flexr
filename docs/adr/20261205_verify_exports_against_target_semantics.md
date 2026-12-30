# ADR: Export only what the target engine's model can be shown to tokenize the same way

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20261124_compare_selected_lexer_rules.md / Decision](20261124_compare_selected_lexer_rules.md#decision), [20261122_stable_explicit_firstmatch.md / Decision](20261122_stable_explicit_firstmatch.md#decision), [20261122_pattern_algebra.md / Decision](20261122_pattern_algebra.md#decision), [Editor grammar export validation](../implementations/20261205_editor_grammar_export_validation.md)

## Context

`flexr export --to rouge` already projected the exported rules onto an ordered
`firstmatch` specification. It then compared that projection with the source
using `Source::SemanticDiff`, and stopped with a witness input on a difference.
TextMate and Monaco Monarch differ from Rouge in three ways that this
comparison does not cover:

- They match one line at a time. In vscode-textmate 9.3.2, `Grammar._tokenize`
  appends a line feed to every line, including the last one. In monaco-editor
  0.56.0, `MonarchTokenizer._myTokenize` appends one only when the line has an
  end of line and `includeLF` is set. It emits a token only when the token
  starts before that line feed. A pattern cannot see past the line feed.
- A multiline construct becomes a region: a TextMate `begin`/`end` rule or a
  pushed Monarch state. The region is entered when its opening pattern
  matches, before later patterns are tried.
- Monarch evaluates ECMAScript regexps (`new RegExp("^(?:" + source + ")", flags)`
  in `monarchCompile.js`). It also expands `@name` and `$Sn` inside regexp
  source.

Copying regexp source between engines also changes meaning. Examples are
`/i` folding, `.`, `\s`, and an empty iteration of a repetition. In random
regexps rendered from Flexr's parser, Onigmo and Node.js 26 disagreed on match
length in 48 of 600 cases. Every case had a repetition whose body can match
the empty string.

## Decision

Exporters share `Flexr::Export::Target`. A target reports every construct it
cannot represent (`blockers`) as `FLEXR-E036` at the source location. It names
its model (`semantics`) as an ordered list of checks, and writes its format
only after every check passes. The checks are:

1. `order`: the existing proof. Project the exported patterns, in the order
   the engine tries them, onto a `firstmatch` specification and compare it
   with the source.
2. `lines` (TextMate, Monarch): reject a rule that can match a line feed
   followed by more input, unless it is one of these forms.
   - A region whose language is prefix-free: `open + upto(close)`, the same
     form written with an absence group when `close` has no border, or a
     delimited string `D(?:E X|C)*D` with C excluding D and E. The longest
     match then equals the first closing delimiter, which is where the editor
     stops. Reject the export if a later rule can match where the opening
     literal starts.
   - A run `X+` where X contains a line feed. Reject the export if an earlier
     rule can match at the start of the continued run or if the run changes
     state.
   - TextMate also rejects a single-line pattern that can consume visible
     text followed by a synthetic LF at the end of the document.
3. `ecmascript` (Monarch): reject repetitions whose body can match the empty
   string. Then compare anchored match lengths in Node.js and Onigmo on inputs
   generated from the rules. A missing Node.js stops the export.

TextMate and Monarch patterns are written from Flexr's parsed regexp in a
shared Onigmo, Oniguruma, and ECMAScript `u`-mode subset. Character classes are
explicit code point sets. The `order` check proves the rendered Onigmo text,
not the original source.

## Out of scope

State stacks in TextMate grammars were out of scope at first. Since 2026-12-30,
the TextMate exporter owns a begin/end translation. A state becomes a region
when its rules return to the state that it was entered from. The `order` check still proves the rule selection in each state, and the exporter rejects
other state changes. Embedded languages, `@rematch`, and Monarch `cases` are out of
scope. The model compares visible characters after normalizing CRLF and bare
CR to LF. Raw line-ending byte offsets and recovery on invalid or incomplete
input are outside the contract.

## Alternatives considered

Copying regexp source with per-engine rewrites keeps the user's spelling. It
leaves flag, shorthand, and folding differences to be found by sampling.
Accepting every rule and splitting tokens at line feeds would export most
specifications. It would highlight differently when an earlier rule matches
at the start of the next line, which vscode-textmate and Monarch both
reproduce. Requiring an executable editor in every export would give stronger
evidence than sampling. Pinned vscode-textmate, vscode-oniguruma, and Monaco
versions run in CI. Only Monarch export's regexp check requires Node.js at
export time.

## Consequences

An export reports a counterexample or a construct, never a grammar that its
model shows to differ. The ECMAScript check samples inputs, so it can miss a
difference. The nullable-repetition rule covers the only class observed so far.
Specifications that use opaque actions, keyword tables, or rules that cross
lines in other shapes cannot be exported. On the repository examples,
TextMate and Monarch export the same three specifications as Rouge.
