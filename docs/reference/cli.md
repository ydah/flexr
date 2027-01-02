# CLI reference

The executable is `flexr`, with usage:

```text
flexr [COMMAND] SPEC [options]
flexr diff LEFT.flexr RIGHT.flexr [options]
flexr diff --base REF SPEC.flexr [--format markdown]
flexr certify SPEC.flexr --artifact LEXER.rb [--baseline REF] [--native] [-o FILE] [-- GENERATE-OPTIONS]
flexr certify --verify FILE
flexr new NAME --parser lrama|racc
flexr export SPEC.flexr --to rouge|textmate|monarch [options]
flexr lsp (--spec SPEC.flexr | --generated LEXER.rb) --token-map PATH
```

Without a command, `flexr SPEC` generates Ruby. Pass a rule file ending in `.l`, `.lex`, or `.flexr`.
By default, `flexr scanner.l` writes `scanner.l.generated.rb`, and the JavaScript
target writes `scanner.l.mjs`. Choose a different path with `-o FILE`. To migrate
a flex scanner with C actions, use `flexr import scanner.l`. The importer
also accepts Rexical `.rex` files and `--from oedipus_lex` for Oedipus Lex.

### Lex-style rule files

In a rule file, put named patterns and exclusive state declarations
before the first `%%`, a pattern and a Ruby action for each rule, and the
lexer class and its helper methods after the second `%%`.
For example, save this as `labels.l` and run
`flexr generate labels.l -o labels.rb`.

```text
WORD   [a-zA-Z_][a-zA-Z0-9_]*
%%
[ \t\n]+       skip
{WORD}/":"     emit :LABEL
{WORD}         emit :NAME
":"            emit :COLON
%%
class LabelLexer < Flexr::Lexer
end
```

On `a: b`, the generated lexer emits `LABEL`, `COLON`, and `NAME`.
The slash tests the following pattern and leaves its input for the next
rule. Double quotes match literal text. Inside them, `\n`, `\r`, `\t`, `\f`,
`\v`, `\a`, `\b`, `\e`, `\0`, `\xHH`, `\uHHHH`, and `\u{...}` mean the same as
in a Ruby string, and a backslash before any other character is dropped. Use
`{NAME}` to refer to an earlier pattern. Declare an exclusive state with `%x NAME`, switch to it
in an action with `begin_state :NAME`, and prefix its rules with `<NAME>`.
Use `<NAME><<EOF>>` for its end-of-input action. Flexr applies its usual
longest-match policy and breaks ties by priority, then rule order.

A line that starts with `#` is a comment. To match that character at the start of
a pattern, write `\#` or `"#"`, as in `\#.*  skip`.

To write an action on several lines, end the rule line with `{`. The action
ends at a `}` on its own line with the same indentation as the rule. Braces
at any other indentation belong to the Ruby code. An action of `|` uses the
action of the next rule.

```text
%x comment
%%
"if"      |
"unless"  emit :CONDITION
[a-z]+    {
  name = text.upcase
  emit :NAME, name unless name.empty?
}
"/*"      { begin_state :comment }
<comment>{
  "*/"        begin_state :initial
  [^*]+|"*"   skip
}
<*>[ \n]+   skip
%%
class Conditions < Flexr::Lexer
end
```

List several states as `<initial,comment>`, or write `<*>` for the initial
state and every declared state. `<comment>{` applies its states to each rule
up to a line with `}`. A rule inside the block can add more states with its
own prefix. An inclusive state (`%s`) already uses the initial state's rules,
so listing both adds the rule once.

Declare settings above the first `%%`. Keep helpers in the Ruby class.
Use the [Ruby DSL](dsl.md) directly at runtime for dynamic rule declarations.
The generator accepts only rule files. For example, migrate a Ruby
`rule(/[a-z]+/, emit: :WORD)` declaration to `[a-z]+  emit :WORD` in
the rules section.

| Declaration | Meaning |
|---|---|
| `%backend direct` | Choose `table`, `direct`, `auto`, or `firstmatch`. |
| `%token_kind struct` | Produce structured tokens instead of arrays. |
| `%encoding BINARY` | Scan binary input. The default is UTF-8. |
| `%accel none` | Disable acceleration. |
| `%emits WORD IF` | Declare token types for grammar checks. |
| `%keywords WORD "if" "yes" => :TRUE` | Remap identifiers to keywords. An explicit type overrides the uppercased spelling. |
| `%x comment` or `%s nested` | Declare an exclusive or inclusive state. |
| `%shortest comment` | Select shortest matches in a declared state. |
| `%option unicode` | Enable a boolean runtime option. |
| `%option caseless` | Ignore case in every pattern, including quoted text, definitions, and trailing context. |
| `%option max_backreference_expansion: 32` | Limit backreference expansion. |
| `%indentation newline: :NL, indent: :IN, dedent: :OUT` | Emit layout tokens. |

`%option caseless` compiles each pattern as Ruby does with the `i` option, so
`"select"` also matches `SELECT`, and token text keeps its original spelling.
UTF-8 patterns use Unicode case folding: `k` also matches the Kelvin sign.
Write `(?-i:...)` around a part that must match exactly. `%keywords` compares
exact spellings, so generation rejects it together with `caseless`. Write rules
such as `"select"  emit :SELECT` instead.

Place rule options between the pattern and the action, as in
`"if"  [priority: 2] emit :IF`. Supported keys are `priority`, `channel`,
`emits`, `after_token` and `not_after_token`. Use literal values, including
lists such as `[after_token: [nil, :IDENT]]`. An action of the form
`emit :NAME` or `skip` can run directly in the scanner. Other Ruby actions
are copied into the generated class and run when the rule matches.

A line containing only `__END__` in the Ruby section also requires the
optional `syntrix` gem (0.1.1 or later) during generation. Flexr uses it to distinguish the
start of Ruby data from the same text inside a heredoc.

## Commands

| Command | Purpose | Main output |
|---|---|---|
| `generate SPEC` | Compile a lexer specification | Generated Ruby file |
| `check SPEC` | Compile and render diagnostics | Human or JSON diagnostics |
| `diff LEFT RIGHT` | Compare the first rule selection in each lexical state | Shortest differences, or a proof status |
| `certify SPEC` | Create or verify a certificate for a generated lexer | JSON certificate or verification status |
| `stats SPEC` | Report DFA states, byte classes, table sizes, and lexer capabilities | JSON |
| `tokens SPEC` | Print names declared by `emits` | Space-separated names |
| `dot SPEC` | Render the DFA as Graphviz DOT | DOT on stdout |
| `trace SPEC` | Print DFA states, or trace input when supplied | Human or JSON input trace |
| `skeleton SPEC` | Build shortest inputs that cover DFA transitions | Human or JSON coverage report |
| `explain SPEC` | List parsed rules, patterns, and DFA backup bounds. Use `--capabilities` for lexer features. | Text on stdout |
| `bench SPEC` | Run the benchmark harness | Benchmark output |
| `import INPUT` | Translate flex, Rexical, or oedipus_lex input | Ruby on stdout or `--output` |
| `export SPEC` | Translate a Flexr specification to a Rouge lexer, TextMate grammar, or Monarch tokenizer | Ruby or JSON on stdout or `--output` |
| `lsp --spec SPEC --token-map PATH` | Serve semantic tokens and diagnostics for files written in the lexer language | LSP over standard input and output |
| `new NAME --parser PARSER` | Create a Racc or Lrama calculator project | New project directory |

`trace` without input describes the automaton. To execute a specification and
inspect rule selection, pass `--input STRING` or `--input-file PATH`.
In shortest-match states, an input trace compares eligible body lengths.
With a live reader, it records the selected candidate without querying the
reader for additional candidates.
`dot` marks accepting states and accelerated regions for visual inspection.
`explain` prints the lowered expression under each rule regexp that ends with
a [lazy quantifier](regexp.md#lazy-quantifiers).

See the [language server reference](language-server.md) for `lsp` launch
options and token maps.

For longest-match backends, `explain`, structural `trace`, and `dot` show
the maximum DFA backup in bytes for each lexical state. This is the longest path through nonaccepting
states after an acceptance. A reachable nonaccepting cycle makes the bound
unbounded. This analysis describes the rule-body DFA. Runtime conditions
such as anchors, trailing context, and `expect:` can change which accepts
are usable. The bound also excludes bytes read before the first acceptance.

## Options

Write the value of a long option after a space or an equals sign: `--format json`
or `--format=json`.

| Option | Values / argument | Applies to |
|---|---|---|
| `-o, --output PATH` | File path | Generation, import, and export |
| `-b, --backend NAME` | `table`, `direct`, `firstmatch`, `auto` | Compilation |
| `--token-kind KIND` | `array`, `struct`, `yield` | Generated/runtime contract |
| `--accel MODE` | `auto`, `strscan`, `regexp`, `none` | Runtime optimization |
| `--profile GLOB` | Paths to representative input files. Repeat to include multiple globs. | Static DFA generation |
| `--standalone` | Flag | Generation |
| `--ruby-regexp` | Match Ruby regular expressions in source order with StringScanner | Standalone generation from a rule file |
| `--isolate-runtime` | Embed the runtime in the lexer’s namespace | Static standalone generation |
| `--recognizer` | Generate a standalone byte recognizer | Static generation |
| `--target-ruby VERSION` | `3.0` or `2.5` | Static standalone generation |
| `--lrama-grammar PATH` | Lrama grammar file | Generation and static check |
| `--racc-grammar PATH` | Racc grammar file. Use it instead of `--lrama-grammar`. | Static generation and static check |
| `--rbs PATH` | Output path for an RBS signature of the lexer class | Static generation |
| `--dts PATH` | Output path for [TypeScript declarations](../how-to/generate-a-javascript-lexer.md#use-the-module-in-typescript) | Static generation with `--target js` |
| `--check` | [Compare the output files instead of writing them](../how-to/generate-a-lexer.md#check-committed-files-in-ci) | Generation, and export with `--output` |
| `--table-compression VALUE` | `none`, `rows`, `full` | Generation |
| `--table-format VALUE` | `packed` (default), `literal` | Generation |
| `--max-dfa-states N` | Positive integer | Compilation and comparison search. |
| `-W, --warn LEVEL` | `all`, `default`, `none` | Check and generation |
| `--warn-as-error` | Flag | Check and generation |
| `--color WHEN` | `auto`, `always`, `never` | Human diagnostics |
| `--format FMT` | `human`, `json`, `github`, `lrama`, `markdown` | `github` is for check, `lrama` is for tokens, and `markdown` is for diff |
| `--grammar PATH` | Grammar path | Compare the token names of a Lrama, Bison, or Racc grammar with `emits` during check |
| `--target VERSION` | `3.0` | Check the [v3 migration requirements](../migration-v3.md) |
| `--target js` | ECMAScript module | Generation |
| `--targets ruby,js` | Verification targets | Skeleton verification |
| `--portable` | Flag | Static check of the [portable subset](#check-portability) |
| `--rule N` | Non-negative integer | Explain |
| `--input STRING` | Literal input, including an empty string | Trace |
| `--input-file PATH` | Input file | Trace and bench |
| `--generated` | Run the generated scanner | Input trace |
| `--residuals` | Show remaining DFA expressions | Explain and trace |
| `--verify` | Execute the generated cases in all three modes | Skeleton |
| `--from oedipus_lex` | Select the oedipus_lex `.rex` dialect | Import |
| `--draft` | Write an incomplete flex or Rexical import. Its untranslated actions raise, and the exit status stays 1 | Import |
| `--to TARGET` | `rouge` (default), `textmate`, `monarch` | Export |
| `--token-map PATH` | JSON mapping of token kinds and channels | Export |
| `--allow-unclosed` | Let an editor color an unclosed block or string to the end of the file | TextMate and Monarch export |
| `--parser PARSER` | `lrama` or `racc` | New project |

The complete help output is kept as a checked snapshot:

<!-- flexr-help:start -->
Usage: flexr [COMMAND] SPEC [options]
       flexr diff LEFT.flexr RIGHT.flexr [options]
       flexr diff --base REF SPEC.flexr [--format markdown]
       flexr certify SPEC.flexr --artifact LEXER.rb [--baseline REF] [--native] [-o FILE] [-- GENERATE-OPTIONS]
       flexr certify --verify FILE
       flexr new NAME --parser lrama|racc
       flexr export SPEC.flexr --to rouge|textmate|monarch [options]
       flexr lsp (--spec SPEC.flexr | --generated LEXER.rb) --token-map PATH

Commands: generate, check, diff, certify, stats, tokens, dot, explain, trace, skeleton, bench, import, new, lsp
Options:
  -o, --output PATH          generated output path
  -b, --backend NAME         table | direct | firstmatch | auto
      --token-kind KIND      array | struct | yield
      --accel MODE            auto | strscan | regexp | none
      --profile GLOB          Tune generated DFA scanning from corpus files (repeatable)
      --standalone
      --ruby-regexp           Generate a standalone first-match StringScanner lexer
      --isolate-runtime       Give a standalone lexer its own runtime namespace
      --recognizer            Generate a standalone byte recognizer
      --target-ruby VERSION   Generate standalone Ruby for 3.0 or 2.5
      --table-compression VALUE  none | rows | full
      --table-format VALUE       literal | packed
      --max-dfa-states N
  -W, --warn LEVEL           all | default | none
      --warn-as-error
      --color WHEN            auto | always | never
      --format FMT            human | json | github (check only) | lrama (tokens only) | markdown (diff only)
      --lrama-grammar PATH    Generate parser-state contexts or check their ambiguity
      --racc-grammar PATH     Same as --lrama-grammar for a Racc grammar
      --rbs PATH              write an RBS signature for the lexer (generate only)
      --dts PATH              write TypeScript declarations for a --target js lexer (generate only)
      --check                 fail if a generated file is missing or out of date; write nothing (generate and export)
      --grammar PATH          compare emits with the tokens of a yacc or Racc grammar (check only)
      --input STRING          trace input (executes SPEC actions)
      --input-file PATH       trace or benchmark input
      --generated             trace generated scanner
      --capabilities          show lexer capabilities and their source locations (explain only)
      --residuals             show remaining DFA expressions (explain or trace)
      --verify                verify skeleton across all modes (executes SPEC actions)
      --targets LIST          ruby,js: targets to verify with skeleton --verify (js requires Node.js)
      --target js             generate an ECMAScript module (generation only)
      --target 3.0            report migration requirements (static check only)
      --portable              list constructs that non-Ruby targets cannot reproduce (check only)
      --from oedipus_lex      read an oedipus_lex .rex file (import only)
      --draft                 write an incomplete result; its untranslated actions raise (import only)
      --to TARGET             rouge | textmate | monarch (export only)
      --token-map PATH       JSON mapping of token kinds and channels (export only)
      --allow-unclosed        let an editor color an unclosed block to the end of the file (export only)
<!-- flexr-help:end -->

## Generate with a profile

```sh
flexr generate lexer.flexr --profile 'corpus/**/*.json' -o lexer.rb
```

Quote each glob so Flexr expands it. The profile records DFA state visits,
self-loop runs, and lengths along the matched rule bodies. With `accel :auto`,
it uses those measurements to select fast paths for the generated scanner.
The same lexer can scan inputs outside the corpus.

Profiling requires a DFA backend and static compilation. It projects state changes that Flexr can
read from rule actions. When it encounters an opaque action, its measurements
assume the action leaves the scan position and lexer state unchanged. Use
training data that this projection can scan. The generated lexer executes its
actions normally.

The comments at the end of the generated Ruby code record a digest of the corpus bytes, aggregate counts,
and chosen strategies. Use the same specification, options, and corpus contents
to reproduce the profile.

## Check parser-state ambiguity

`flexr check lexer.flexr --lrama-grammar parser.y` checks lexical rule
selection for the terminal sets used by generated Lrama parser contexts.
It reads the specification statically and requires the Lrama 0.8 gem.
`--racc-grammar parser.y` runs the same check for a Racc grammar with the racc
gem. It skips Racc states that reduce without reading a token, because Racc
does not request a token in those states.

- `FLEXR-W024` reports two distinct eligible terminals tied at the winning
  match length for a parser state and a lexer state. The report gives a shortest
  example, the byte offset where matching starts, and a grammar-symbol path to
  the parser state. The path can contain nonterminals and describes a viable
  prefix reached by following selected shifts and goto transitions.
- `FLEXR-W025` reports an incomplete check, for example when an opaque action
  could produce a tied terminal, the search reaches its state limit, or the
  specification uses indentation handling or the `firstmatch` backend.

The check uses total length including trailing context in longest-match states
and body length in shortest-match states. Runtime priority and rule order
still decide which terminal wins a tie. The check considers each lexer state
with each parser terminal set, so a grammar path and a lexer witness may
describe separate parts of the input.

Use `--format json` for machine-readable diagnostics. With
`--warn-as-error`, either warning fails the check.

## Check portability

```sh
flexr check lexer.flexr --portable
```

`--portable` lists the parts of a specification that a non-Ruby target cannot
reproduce with the same token kinds, byte ranges, and values. Each finding
points to its source location and states the reason. The check reads the
specification statically and does not run its actions.

A portability error reports `FLEXR-E038` and exits with status 1. The check
accepts these constructs.

- The `table`, `direct`, or `auto` backend with UTF-8 input.
- Rules supported by compiled byte transition tables. This includes
  anchors and trailing context when their predicates
  are compiled into tables.
- Lexical states, shortest-match states, priorities, token channels, and
  declarative keyword remapping.
- Actions combining `emit`, `skip`, `push`, `pop`, and `begin_state`.
  Separate operations with semicolons or line breaks. EOF actions can emit a token or skip.
  The type can be a literal, `nil`, or the matched text, as in `emit text`. `echo` is `emit nil`.

Portable values include text, literal values, and these operations. Other value
expressions fail the check at the expression's location.

- `text.to_i`, also with the base `2`, `8`, `10`, or `16`, as in `text.to_i(16)`
- `text.hex`, `text.to_f`, `text.to_sym`, `text.upcase`, and `text.downcase`
- `text[...]` and `text.byteslice(...)` with literal indices or ranges, as in
  `text[1...-1]`
- `text.gsub`, `text.sub`, `text.delete`, `text.delete_prefix`, and
  `text.delete_suffix` with String literals, as in `text.gsub("_", "")`.
  Regular expressions, a backslash in the replacement, and ranges such as
  `text.delete("a-z")` are not portable.
- `text.strip`, `text.lstrip`, `text.rstrip`, `text.chomp`, `text.size`, and
  `text.length`

Another operation can follow each operation that gives text, except
`byteslice`, as in `text[2..].to_i(16)` or `text.delete("_").to_f`. `byteslice`
works only directly on `text`.

Patterns that require replay through Ruby's regexp engine, named captures,
`firstmatch`, empty matches, input stacks, delegation, dynamic delimiters,
indentation, previous-token filters, and candidate rejection are outside
this subset.

## Generate JavaScript

```sh
flexr generate examples/json/lexer.flexr --target js -o lexer.mjs
flexr skeleton examples/json/lexer.flexr --verify --targets ruby,js
```

Use the emitted module in Node.js or a browser. See
[Generate a JavaScript lexer](../how-to/generate-a-javascript-lexer.md)
for token values, error modes, and resource limits.

## Compare lexer specifications

```sh
flexr diff previous.flexr updated.flexr
flexr diff previous.flexr updated.flexr --format json
flexr diff --base origin/main path/to/lexer.flexr --format markdown
```

For each lexical state, `diff` compares one rule selection using each
specification's backend. Under `firstmatch`, changing `/a|ab/` to `/ab|a/`
produces the witness `ab`, with selected lengths of one and two bytes.
The command checks the selected rule body's byte length, token type after
keyword remapping, channel, and literal state operations. A skipped rule still
selects a body. An unmatched position is a separate outcome. The command
reads both specifications statically and can compare trailing context,
lookahead, and lookbehind.

With `--base`, Flexr reads the same path from the named Git commit and
compares it with the working file. Fetch the base commit before running the
command in a shallow checkout. The Markdown report includes the shortest
witness and the source line of each selected rule.
Use the [lexer comparison action](../../actions/lexer-diff/README.md) to add
the report to a pull request's job summary.

The shortest witness is measured in bytes. It includes any input prefix
needed for left context. The reported offset marks where matching starts in the
named state. UTF-8 witnesses contain complete Unicode scalars. Binary
witnesses may contain any byte. In JSON, each entry in `states` gives a
`status`. A witness adds `input`, `offset`, and the `left` and `right`
selections. An input that cannot be represented as UTF-8 is a byte array.
A selection includes the rule index, body byte length, and static effect.
Names that cannot be encoded as UTF-8 also use byte arrays.

If either specification uses `after_token:` or `not_after_token:`, the
command compares each state once for each previous token kind: the start of
input, each type that a filter on either side names, and any other type.
Text output names the kind in the heading, such as
`state initial after :NUMBER:`. In JSON, each entry adds `previous_token`
with `kind` set to `start`, `token`, or `other`; a `token` kind also gives
`token`. Specifications without these filters keep one entry per state.

The command compares declarations and accepts equal rules at different source
indices. Token values, arbitrary Ruby actions, EOF handlers, and later tokens
are outside the comparison. If the source of a state's `<<EOF>>` action
differs, the report adds a note that it was `added`, `removed`, or `changed`,
and JSON adds `eof_action` with that word. The note does not affect the status
of the state or the exit status. Declarations that change tokens after a rule
is selected, such as `%token_kind` and `%indentation`, are also outside the
comparison, and the report has no note for them.

A reachable opaque action may make a state inconclusive. A state where a rule can call `reject!` is inconclusive because
the action can select a lower-ranked rule. A `reject!` call outside rule
actions, or `option :reject`, makes every state inconclusive. A state can
also be inconclusive if the encodings differ, the
comparison reaches `--max-dfa-states`, or a `firstmatch` pattern needs a
matching operation the comparison does not model. Examples include Ruby's
native case folding, some bounded repetitions that can match empty text,
and lookahead with named captures.

Exit status 0 means all compared states are equal. Exit status 1 means at
least one state differs. Exit status 2 means the command encountered a
compilation error or could not establish equality.

## Verify a generated artifact

```sh
flexr generate lexer.flexr -o lexer.rb
flexr certify lexer.flexr --artifact lexer.rb --baseline origin/main -o lexer.cert.json
flexr certify --verify lexer.cert.json
```

Run both commands from the project root. The certificate records relative
paths, SHA-256 digests for the normalized source and artifact, its generated
payload digest, generator and Unicode versions, required capabilities,
transition coverage, and the runtime, generated, and standalone skeleton
comparison. The optional baseline is pinned to the resolved Git commit. A
change or inconclusive state is recorded with its comparison result.

Certification requires a reproducible static Ruby artifact. Without
generator options, it uses the specification's settings, or their standalone
equivalent when the artifact metadata says `standalone: true`.
Verification checks the recorded digests, regenerates the artifact, and
repeats the comparisons. Both commands execute the specification's Ruby
actions on skeleton inputs. Review input code and verify any external
signature before replaying a certificate. A certificate contains no timestamp
or signature, so a release job can sign its exact bytes with an external tool.
For example, sign with an existing RSA private key. The recipient verifies
the signature with the release public key obtained through a trusted channel,
then replays the recorded checks from the project root.

```sh
openssl dgst -sha256 -sign release-private.pem -out lexer.cert.sig lexer.cert.json
openssl dgst -sha256 -verify release-public.pem -signature lexer.cert.sig lexer.cert.json
flexr certify --verify lexer.cert.json
```

### Certify an artifact generated with options

Pass the `generate` options that produced the artifact after `--`:

```sh
flexr generate lexer.flexr --lrama-grammar parser.y --profile 'corpus/*.json' -o lexer.rb
flexr certify lexer.flexr --artifact lexer.rb -o lexer.cert.json -- --lrama-grammar parser.y --profile 'corpus/*.json'
flexr certify --verify lexer.cert.json
```

The `generate` option parser reads the arguments after `--`. Certify accepts
`--backend`, `--token-kind`, `--accel`, `--table-compression`,
`--table-format`, `--max-dfa-states`, `--warn`, `--standalone`,
`--target-ruby`, `--lrama-grammar`, and `--profile`. It rejects `--eval`,
`-o`, and the other options. Grammar and corpus files must be inside the
project, and the certificate output must not be one of them.

Every certificate uses schema 3. To replace a certificate from schema 1 or 2,
regenerate the lexer with the original inputs and options, then rerun the
original `flexr certify` command.

The certificate records the arguments used to reproduce it. Lists without
entries are empty arrays.

| Field | Content |
|---|---|
| `certify_arguments` | Verification selectors, such as `--native` |
| `generator_arguments` | The accepted options in a fixed order, with project-relative paths |
| `generator_inputs` | The path and SHA-256 digest of each grammar and profile corpus file |

A profile glob is recorded as one `--profile` argument for each matched file,
so a file added later is not part of verification. Certify rejects a corpus
file whose path contains glob characters (`*?[]{}\`).

Verification reads the recorded arguments with the same parser and accepts
them only in the fixed order. Before it regenerates the artifact, it reports
a missing input, an input whose digest differs, or a path outside the project.
Grammar and corpus files are read as data, and verification never evaluates
the specification.

The `parity` field shows the modes that were compared:

- With `--lrama-grammar`, each skeleton input runs once for each distinct set
  of terminals in the grammar. The generated and standalone lexers receive
  the first parser state with that set through `next_token(parser_state:)`.
  The runtime lexer receives the set through `next_token(expect:)`.
  `parity.parser_states` lists the parser states used, and `parity.compared`
  counts each input and state pair. This requires the lrama gem, as
  generation does.
- With `--profile`, the generated and standalone lexers use the recorded
  profile strategies. The comparison uses skeleton inputs, not the corpus.
- With `--target-ruby`, `parity.modes` is `runtime` and `standalone`. Both run
  on the Ruby that runs `flexr`, not on Ruby 2.5 or 3.0.

### Certify parity with flexr-native

`--native` adds the optional `flexr-native` scanner to the comparison. Install
the extension, or put its library and build directories on `RUBYLIB`, before
running either command:

```sh
flexr certify lexer.flexr --artifact lexer.rb --native -o lexer.cert.json
flexr certify --verify lexer.cert.json
```

Flexr does not depend on `flexr-native` and never looks for it unless
`--native` is given. Without the option, the certificate content stays the
same when the extension is installed.

The `native` mode loads the generated lexer in a separate Ruby process that
runs `require "flexr/native"`. It runs the skeleton inputs through
`next_token` and compares each result with the pure Ruby modes. A
`TracePoint` counts calls to the C methods `Flexr::Native::Table#scan` and
`#materialize`. When a specification loads the extension itself, the reference
processes disable native scanning for this comparison.

Certify fails in these cases and writes no certificate:

- `flexr/native` cannot be loaded.
- No skeleton input reaches the native scanner. The extension falls back to
  Ruby for multiple lexical states, parser contexts, and other cases described
  in its documentation.
- The artifact is standalone. A standalone artifact contains its own runtime,
  which the extension does not extend.

Certify regenerates the artifact without the optional native action encoder.
An artifact generated with `-rflexr/native/generator` does not match, and
certify reports a mismatch.

A certificate created with `--native` records `["--native"]` in
`certify_arguments` and includes native scanner counts in `parity`.

| Field | Content |
|---|---|
| `parity.native.scanned` | Compared inputs with at least one native scanner call |
| `parity.native.fallback` | Compared inputs that ran only through the Ruby scanner |
| `parity.native.calls` | Total native scanner calls |

Replay the certificate with `flexr certify SPEC --artifact ARTIFACT` followed
by `certify_arguments`, `--`, and `generator_arguments`. Verification accepts
only `--native` in `certify_arguments`. That option always loads
`flexr/native`, so certificate data cannot select a library or a command.

## Load a standalone lexer alongside Flexr

```sh
flexr generate words.flexr --standalone --isolate-runtime -o words.rb
```

Add `gem "syntrix", "~> 0.1.1"` to the generator project's Gemfile for this
option. Flexr uses token positions to change references to the embedded
runtime while preserving string literals and comments.

Use nested Ruby declarations for the lexer. For example, `module App` can
enclose `class Words < Flexr::Lexer`. The generated file defines
`App::Words` and its embedded runtime `App::WordsRuntime`. Reserve the
runtime name for the generated file. Applications can require Flexr and the
generated file in either order. Applications that only use the generated
lexer can run without the gem.

Each enclosing module or class must contain only the next declaration.
Use a separate declaration for each name in the path and reopen enclosing
classes without specifying a superclass. References to Flexr belong inside
the lexer class. The option supports
`--target-ruby` and requires static generation. `--rbs` generates
signatures for gem-backed superclasses and cannot be combined with this
option.

## Generate for Ruby 2.5 or 3.0

```sh
flexr generate lexer.flexr --standalone --target-ruby 2.5 -o lexer.rb
```

Add `gem "syntrix", "~> 0.1.1"` to the generator project's Gemfile and run
`bundle install` before using `--target-ruby`. Run the generator on Ruby
3.4 or later. It embeds the compatible runtime and
checks the artifact against the chosen Ruby grammar. The generated DFA lexer
can load without the Flexr gem on the target Ruby.

Write Ruby code in the specification that the target version accepts. The
generator reports unsupported syntax, Unicode property escapes, incremental
and parallel lexing, Ractor sharing, and `firstmatch` for these targets. Use
the ordinary standalone mode for those features.

## Generate a lexer that matches rules in source order

```sh
flexr generate words.l --standalone --ruby-regexp -o words.rb
```

This scanner tries the rules for the current state in file order. The first
matching rule wins, even when a later rule would consume more input. For
example, these rules recognize `if` as a keyword and `iffy` as a word:

```lex
%%
if(?![a-z])    emit(:IF, text)
[a-z]+         emit(:WORD, text)
%%
class Words < Flexr::Lexer
end
```

Patterns use Ruby StringScanner semantics. Anchors such as `\A` match the
current scan position, and lookbehind cannot see bytes from earlier tokens.
A trailing context such as
`[a-z]+/:` checks for a colon and leaves it for the next rule. The generated
lexer reads a String, returns array tokens, and uses Ruby's `strscan` library.
It supports lexer states, named captures in the consuming pattern and EOF
actions. Use the default generator for longest-match rules or streamed input.

## Generate a standalone recognizer

Use a recognizer when an existing lexer already creates tokens and tracks
source locations. For example, save these rules in `words.flexr`:

```text
%encoding BINARY
%%
"if"    emit :IF
[a-z]+  emit :WORD
%%
class Words < Flexr::Lexer
end
```

```sh
flexr generate --recognizer words.flexr -o words.rb
```

The generated Ruby file runs without Flexr. Pass a string and a byte offset
to `match`. It returns the kind and the exclusive end of the longest match,
or `nil` if no rule matches at that offset.

```ruby
require_relative "words"

Words.match("if iffy", 0) # => [:IF, 2]
Words.match("if iffy", 2) # => nil
Words.match("if iffy", 3) # => [:WORD, 7]
```

If you pass a block, `match` yields the kind and end offset and returns the
block's result. An unmatched offset returns `nil` without calling the block.

Write rules in the initial state with `%encoding BINARY` and a
static `emit :KIND` action. Rules that need Ruby actions, skips, anchors, or
trailing context require the full lexer. For a namespaced matcher, nest the
specification inside the enclosing `module` and `class` declarations so the
generated file can create them when loaded on its own.

## New parser project

`flexr new NAME --parser PARSER` creates a directory in the current directory.
The name must start with a letter or digit and may also contain hyphens and
underscores. Choose a name that is available. Follow the generated README or
the [calculator parser tutorial](../tutorial/build-a-calculator-parser.md)
to install dependencies, build the parser, and run the tests.

## Export a Rouge lexer

```sh
flexr export lexer.flexr --to rouge --token-map tokens.json -o lexer_rouge.rb
```

The exported class subclasses `Rouge::RegexLexer` and appends `RougeLexer`
to the Flexr class name. Load the file in an application with Rouge installed.
The exporter writes Ruby to standard output when you omit `-o`.

The optional JSON file maps Flexr token kinds and channels to Rouge token names.

```json
{
  "tokens": { "IDENTIFIER": "Name.Variable" },
  "channels": { "comment": "Comment.Single" }
}
```

A channel entry takes precedence over a token entry. Use names available in
the application's Rouge token registry. The exporter highlights matched source
text and keeps skipped text as `Text`. It verifies rule
selection and match lengths against the original specification. Flexr takes the
longest match, but Rouge takes the first rule that matches. The exporter writes
a longer rule first, as for `[0-9]+` before `[0-9]+\.[0-9]+`, and the longest
choice of a regexp first, as for `<|<=`. An earlier rule that wins ties, such as
`if` before a name rule, stays first and gets a negative lookahead of up to four
characters. When Rouge's
ordered rules would still choose a different match, the diagnostic includes a
witness input and the relevant rule location.

The words of `%keywords` become rules before the rule of their base token. A
type that only keywords have, such as `IF`, uses the default name for keywords,
which is `Keyword` in Rouge, unless the token map names it. The export stops if
the base rule begins with `^`, or with `%backend firstmatch`.

A regexp can begin with `^`, and it can end with context for the text after the
match: `$`, `\z`, `\b`, `\B`, or lookaheads such as `(?=\()` and `(?!=)`. Trailing
context, as in `[a-z]+/":"`, works too. The exporter writes each as a lookahead,
and `\b` as the set of all Unicode word characters, which makes the exported file
about 14 KB longer for each such rule. One regexp for all keywords, such as
`(if|else)\b`, needs the set only once. Lookaheads can also stand inside a regexp, as
in `([^"#\n]|#(?!\{))+` for the text of a string with interpolation, and `$` and `\z`
can stand in any place, as in `[0-9]+(?=[ ]*$)`. Other context in
other places, such as a leading `\b`, stops the export, and so does a `\b` after a
character that can be both a word character and another one.

The exporter accepts an absence group in a block such as
`\/\*(?~\*\/)\*\/`, where the text after the group is the text that the group
excludes. It also accepts a lazy quantifier,
as in `\/\*(.|\n)*?\*\/`, and the same rule written with a negative lookahead,
as in `\/\*((?!\*\/)(.|\n))*\*\/`.

Unicode properties and POSIX classes, such as `\p{L}` and `[[:space:]]`, are
written as sets of code points, because each engine has its own Unicode tables.
With several such rules, the check of rule selection can reach its search limit.
The error then says `search limit reached`. Raise the limit with
`--max-dfa-states 1000000`. The check takes more time and memory.

Highlighting does not use token values, so an action can emit any value, as in
`emit :STRING, @string`. An action can also run other Ruby code, such as
`@depth += 1; push :nested`. The exporter reads the code to find the token type
and the state change, so `emit`, `skip`, and state operations must be statements
of their own, with symbols for names. The other code can use variables, call
methods of other objects, and call methods in the class body that follow the same
rules. If the code can reach the lexer in another way, as in
`pop if @depth.zero?`, the export stops and shows that part. EOF actions do not
affect the export unless the file uses `push_input`.

The check covers the statically parsed rules and state actions. Constructs such
as pattern algebra, lookbehind, `after_token:` and `not_after_token:`,
actions that the exporter cannot follow, and lexer method overrides produce diagnostics at
their source locations.

## Lexer capabilities

```sh
flexr explain lexer.flexr --capabilities
flexr stats lexer.flexr
```

The capability list describes the compiled lexer, including its match
policy, regexp context, and enabled stream features. Explain shows source
lines for capabilities associated with a declaration or an action. For
example, `opaque_actions` identifies rule blocks whose effects static
analysis cannot determine. These actions need `pure_actions: true` for
incremental reuse and use serial scanning with `parallel_tokens`.

Stats lists the capability names in the JSON `capabilities` field. If a
lexical state is also named `capabilities`, the JSON `states` field holds
the per-state records. Use `--lrama-grammar PATH` with either command to
include parser-state contexts for that grammar.

## Export an editor grammar

```sh
flexr export lexer.flexr --to textmate --token-map scopes.json -o lexer.tmLanguage.json
flexr export lexer.flexr --to monarch --token-map tokens.json -o lexer.monarch.json
```

`--to textmate` writes a TextMate grammar as JSON. Its `scopeName` is
`source.` followed by the snake-cased class path, for example
`source.paint.lexer` for `Paint::Lexer`. `--to monarch` writes a Monarch
language definition as JSON with `unicode` and `includeLF` set. Pass the
object to `monaco.languages.setMonarchTokensProvider`. Both exporters accept
the same `tokens` and `channels` map as the Rouge exporter. TextMate values
are scope names, and Monarch values are token names. Skipped text has no
TextMate scope and the empty Monarch token `""`.

Both editors tokenize one line at a time, and they try a state's patterns in
order. The exporter writes each regexp from Flexr's parsed form instead
of copying its source. Character classes become explicit code point sets, so
`/i`, `.`, and `\s` keep Flexr's meaning without engine flags. The exporter
proves rule selection and match lengths in the same way as the Rouge
exporter. Previous-token filters and candidate rejection stop the export
with a diagnostic. The exporters also check matches around line feeds.

- A rule that stays within one line is exported as one pattern. TextMate
  adds a line feed to every line, including the last. It rejects a rule that
  could match visible text followed by that synthetic line feed. Match the
  visible text and the line feed separately.
- A block such as `\/\*(?~\*\/)\*\/`, or a delimited string such as
  `\"(?:\\.|[^"\\])*\"` or `'(?:''|[^'])*'` becomes a region. TextMate uses `begin` and `end`. Monarch pushes a
  `flexr_multiline_N` state that pops at the closing delimiter. The spelling
  does not matter: `\/\*([^*]|\*+[^*\/])*\*+\/` becomes the same region, because
  the exporter compares the text that the rule matches with a region from the
  opening text to the first closing text, with or without backslash escapes. An editor
  enters the region when the opening literal matches, so the export stops if a
  later rule could also match at that position, as `/` does before `/*`. Flexr
  takes the later rule only where the block is not closed, or has an escape
  that its rule does not accept. With
  `--allow-unclosed`, the export continues, and an editor colors an unclosed
  block to the end of the file. The choices for closed blocks are still checked.
- In a block whose closing text can overlap itself, such as
  `\"\"\"(?~\"\"\")\"\"\"`, the region ends at the last closing text that
  overlaps the first one, as in Flexr.
- A character run such as `\s+` resumes on the next line. The export stops
  if an earlier rule could match at the start of the continued run or if the
  run changes the lexer state.
- Context after a match must be on the same line. `[a-z]+(?=[ ]*\()` works, but
  `[a-z]+(?=\s*\()` stops the export, because `\s` matches a line feed. So does
  `\z` for TextMate, which adds a line feed to the last line.
- A rule with several choices, such as `'[^']*'|\"[^"]*\"`, is written as one
  pattern for each choice, so that each can be a region or a run.
- Any other rule that can match past a line feed stops the export with the
  shortest such input.

In TextMate, a lexer state becomes a region. It begins with the rule that enters
the state and ends with the rules that leave it, and the patterns inside come
from the state. Rules can enter a state with `push` and leave it with `pop`, at
any depth. `begin_state` works as in flex files, from `:initial` to a state and
back. Other changes, such as `begin_state` between two named states, stop the
export, because a region always returns to the state before it. An action can
have one state operation. An engine tries all rules that leave a state before
or after its other rules, so the export stops if one rule must come between
them.

Monarch maps `push` to `next`, `begin_state` to `switchTo`, and
`pop` to `@pop`. It rejects an action with two state operations. Monarch would
throw for a `pop` on an empty state stack, where Flexr returns to the initial
state. If a rule can do so, the exporter writes a second copy of each state for
an empty stack, such as `empty_quoted` beside `flexr_quoted`, in which `pop`
goes to `root`.

Monarch runs ECMAScript regexps. The exporter rejects a repetition whose body
can match the empty string, because ECMAScript and Onigmo end such loops at
different lengths. It then runs every exported regexp in Node.js and in Onigmo
on inputs generated from the rules, and reports the first input where match
lengths differ. This check needs Node.js on `PATH`, or set `FLEXR_NODE` to
its executable. The sample check finds differences. It does not prove that
none exist.

Compare highlighting with Flexr on UTF-8 text after normalizing CRLF and
bare CR to LF, and preserve whether the last line ends with a separator.
The editors tokenize line content, so the export covers visible characters
and does not preserve original line-ending bytes. A rule that needs a raw CR
can behave differently on the original byte stream. An unterminated block
can stay highlighted through EOF while Flexr reports a lexical error.
Editor limits for long lines and deep state stacks apply independently of
Flexr's runtime limits.

## DFA residuals

```sh
flexr explain lexer.flexr --rule 0 --residuals
flexr trace lexer.flexr --residuals
flexr trace lexer.flexr --input 'abbc' --residuals --format json
```

A residual describes the bytes a rule can still match after the DFA has read
a prefix. After a rule like `/ab*c/` reads `a`, its residual is `b*c`.
Entries identify the rule and pattern by their zero-based indices.
`ε` means the empty string. For a reused DFA fragment, `DFA[fragment][state]`
identifies the remainder within that fragment. Anchor and trailing-context
checks still apply when the lexer selects a rule.

With `--residuals`, explain lists residuals by lexical state and minimized
DFA state. Use `--rule` to limit the listing to one rule. Trace without input
adds residuals to the state transition table. With input, it adds a path from
the start of each matched step through its matched bytes. The JSON
`dfa_path` field includes each entry's `byte_offset`, `state`, and
`residuals`. Each residual has a `rule`, `pattern`, and `expression`.
These views require a longest-match backend.

## Input trace

```sh
flexr trace lexer.flexr --input 'if == total'
flexr trace lexer.flexr --input-file input.txt --generated --format json
```

Input tracing executes the specification's Ruby code and actions. Use trusted
specifications, as with running a lexer normally. Actions run once, including
actions that skip input or change state. `--generated` runs the compiled scanner.
Both modes load Ruby from a temporary file and remove it after loading.
`__FILE__` refers to that temporary file. When the code mentions
`require_relative`, `__dir__`, or `__FILE__`, Flexr creates the file beside
the specification to preserve relative paths. That directory must be writable.

Each step reports byte offsets, matched text, the lexical state before and
after the action, candidate rule numbers and lengths, the selected rule, and
the action result (`emit` or `skip`). Human candidate lengths use
`body/total`, with trailing context included only in the total. `rule_order`
means several candidates tied at the winning total length; `longest` means a
longer candidate won. `first_match` reports the firstmatch backend's rule
priority and preserves its regexp alternation behavior. `only_match` means
there was one candidate. EOF actions appear with reason `eof`; recovered
unmatched bytes appear with reason `unmatched` and no selected rule.

If the lexer or an action raises an error, the command prints the steps before
it to standard output, the error to standard error, and exits with status 1.

`--format json` returns an object with a `steps` array. Each candidate contains
`rule`, `patterns`, `length`, `trailing_length`, and `total_length`; lengths are
bytes. Steps include `byte_begin`, `byte_end`, `next_byte`, `state`,
`next_state`, `text`, `bytes`, `candidates`, `rule`, `patterns`, `reason`,
`action`, and `token`. `byte_end` is the scanner's matched end, while
`next_byte` reflects action changes such as `less`. `token` is the emitted
token's Ruby inspection string, or null when none was emitted. Invalid UTF-8
bytes are replaced in display text; `bytes` preserves the exact matched bytes.

Tracing adds candidate analysis and retains steps in memory; it is a debugging
tool, not a benchmark. Firstmatch candidate analysis reads the remaining
buffered input to inspect rules beyond the selected first match. It obeys the
lexer's buffer limit. Normal lexers do not load or run tracing code.

## DFA coverage with skeleton

```sh
flexr skeleton examples/calculator/lexer.flexr
flexr skeleton examples/calculator/lexer.flexr --format json --verify
```

The command reads the specification statically. For each lexical state,
it finds a shortest input that reaches each DFA transition. A transition is
identified by its source state, byte class, and destination. Several
transitions can share one input. Each case starts at byte zero in the named
lexical state, at the beginning of a line. The empty input exercises EOF.
UTF-8 witnesses finish their last character, and transitions with no valid
witness are listed as uncovered. Use `--format json` to preserve binary inputs
as byte arrays when they cannot be represented as UTF-8 text.

The JSON report contains `coverage` totals and a `cases` array. Each case
lists its lexical `state`, `input`, ordered `transitions`, and
`rule_bodies`. A rule body records its rule index and byte length from the
beginning of the input, including bodies accepted before the final transition.
The beginning- and end-of-line conditions are checked at those positions.
Rule selection, trailing context, and actions can change what a lexer emits.

`--verify` runs the specification and its actions in separate Ruby processes
for runtime, generated, and standalone modes. Use this option on trusted
specifications. The comparison includes tokens emitted before any error,
the last byte position and lexical state, and any reported errors. Token
values use the [snapshot representation](testing.md). Differing outcomes
are listed under `verification.mismatches`, and the command exits with
status 1. Matching errors are a valid parity result. Uncovered edges appear
in the report and leave the exit status unchanged.

## Exit statuses

Compare a lexer with the declarations of a Lrama, Bison, or Racc grammar:

```sh
flexr check lexer.flexr --grammar parse.y --warn-as-error
flexr tokens lexer.flexr --format lrama
```

The check compares named `%token` declarations before the grammar's first `%%`
with `emits`. It handles multiline declarations, numeric token IDs, type tags,
aliases, and comments. A token can also have only a precedence, such as `%left PLUS`. In a Racc grammar it reads the `token` section, or the names in
the rules if there is no such section. Literal character tokens are excluded. This checks token
names, not grammar validity or whether every action actually emits its declared
token. Exported names must be identifiers; numeric IDs and aliases remain the
grammar author's responsibility.

| Status | Meaning |
|---:|---|
| `0` | Command completed; warnings do not fail by default |
| `1` | Specification, input, import, generation, or project creation failure |
| `2` | Invalid command-line usage |

`check --format json` writes one JSON array to stdout. Human diagnostics go to
stdout for `check` and errors go to stderr for command failures. Use
`--warn-as-error` when a warning should fail CI.

`check --format github` writes one
[GitHub Actions workflow command](https://docs.github.com/en/actions/reference/workflow-commands-for-github-actions)
per diagnostic. In a workflow, GitHub shows each one on its line in the pull
request. Run the check from the repository root so that the paths match:

```yaml
- run: bundle exec flexr check lib/lexer.flexr --format github
```

`--warn all` also includes informational equal-length rule overlaps
(`FLEXR-I001`). These reports include an input example and do not fail
`--warn-as-error`. See [Diagnostics](diagnostics.md#informational-diagnostics)
for the supported backends and states.
