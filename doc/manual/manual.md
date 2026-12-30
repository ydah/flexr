# Flexr Reference Manual

## Foreword

Flexr is a lexer generator for Ruby. A lexer reads characters and returns tokens. For example, a calculator can turn the five characters in `12+34` into two integers and a plus sign. The parser decides what addition means.

This manual follows the `main` branch. It starts with a complete lexer, then describes how Flexr selects rules, runs actions and reports errors. The [generated lexer](#the-generated-lexer) and the [runtime API](#runtime-mode) expose the same token interface.

Use [the stable guides](https://ydah.github.io/flexr/stable/learn/getting-started/) if your installed release accepts a different specification format.

## Installation

### From RubyGems

Install the released gem with the Ruby interpreter that will run the generator.

```shell
gem install flexr
flexr --version
```

For a Bundler project, add `gem "flexr"` to the Gemfile, run `bundle install` and prefix commands with `bundle exec`.

### From a source checkout

```shell
git clone https://github.com/ydah/flexr.git
cd flexr
bundle install
bundle exec ruby exe/flexr --version
```

In the examples below, substitute `bundle exec ruby exe/flexr` for `flexr` when working from a checkout. Use `bundle exec ruby` to run the result.

### Supported Ruby versions

The generator and runtime require Ruby 3.4 or later. To distribute a scanner to an older Ruby interpreter, see [Standalone output](#standalone-output). Build the scanner with a supported interpreter even when the target is older.

### Branches and releases

The documentation index and this manual describe the development branch. A release tag such as `v4.13.0` identifies the source for that gem. Check `flexr --version` when reproducing a generated file. The public [Playground](https://ydah.github.io/flexr/playground/) uses the published release.

## Getting started

Save this file as `calc.flexr`. It accepts decimal integers, addition and whitespace. The first line lists the tokens a parser can receive.

```text
%emits INTEGER PLUS
%%
[ \t\r\n]+  skip
[0-9]+      emit :INTEGER, text.to_i
"+"         emit :PLUS
%%
class CalculatorLexer < Flexr::Lexer
end
```

Check the file and generate the scanner.

```shell
flexr check calc.flexr
flexr generate calc.flexr -o calc.rb
```

Save the following Ruby program next to `calc.rb` and run it with `ruby run.rb`.

```ruby
require_relative "calc"

lexer = CalculatorLexer.new("12 + 3")
p lexer.tokens
```

The result is an array of token pairs.

```text
[[:INTEGER, 12], [:PLUS, "+"], [:INTEGER, 3]]
```

The integer action converts the matched string to a number. The plus action uses the original text as its value. The whitespace action consumes both spaces without returning tokens. To see those matches, run `flexr trace calc.flexr --input '12 + 3'`.

## Usage

### Synopsis

```text
flexr [generate] SPEC [options]
flexr check SPEC [options]
flexr trace SPEC [--input STRING | --input-file PATH]
flexr diff LEFT RIGHT [options]
flexr new NAME --parser lrama|racc
```

The generator reads `.flexr`, `.l` and `.lex` files. The default command is `generate`. Pass `--help` for the complete command line.

### Options

| Option | Effect |
| --- | --- |
| `-o PATH` | Write the result to the selected path. |
| `-b NAME` | Select `table`, `direct`, `auto` or `firstmatch`. |
| `--token-kind KIND` | Choose `array`, `struct` or `yield`. |
| `--standalone` | Include the runtime in the generated file. |
| `--target js` | Produce a JavaScript module for portable rules. |
| `--rbs PATH` | Write signatures for the generated Ruby class. |
| `--warn all` | Include informational overlap reports. |
| `--warn-as-error` | Make warnings fail a check. |
| `--format json` | Request structured output on commands that support it. |

Use the [CLI reference](https://ydah.github.io/flexr/docs/reference/cli/) for compression, acceleration, grammar and export options.

### Output files

Without `-o`, `flexr calc.flexr` writes `calc.flexr.generated.rb`. JavaScript generation writes `calc.flexr.mjs`. Keep the rule file under version control. Regenerate the output after editing a rule, a helper or a build option.

### Exit status and errors

A successful generation or check exits with 0. A compilation failure exits with 1. Invalid command usage exits with 2. A warning alone normally leaves the exit status unchanged. The [comparison command](#comparing-lexers) has its own interpretation of these values.

## Lexical conventions

Write specifications in UTF-8. Put each `%%` separator on a line of its own. Blank lines and lines beginning with `#` after indentation are ignored in the declarations and rules. A definition can continue onto the next line with a trailing backslash.

Separate a pattern from its action with spaces or tabs. Write a space inside a character class as `[ ]` or use a quoted string. Double quotes give literal meaning to punctuation, so `"+"` matches a plus sign. An unquoted `+` repeats the preceding atom. Double quotes also accept Ruby string escapes such as `\n`, `\e`, `\x00`, and `\u3042`.

Patterns match at the current position. Write `[a-z]+` directly. A slash outside a quoted string or character class introduces [trailing context](#trailing-context). Use `"/"` for a literal slash. See [regexp compatibility](https://ydah.github.io/flexr/reference/regexp/) for supported Ruby constructs.

## Rule files

### File layout

A rule file has three sections in a fixed order.

```text
declarations
%%
rules
%%
Ruby class and helpers
```

The declarations section may be empty. Both separators are required. The final section supplies a class derived from `Flexr::Lexer`. Put helper methods there and keep the rule lines short.

### Declarations

Declarations apply to the whole lexer. A name followed by a pattern defines a reusable expression. Names for these definitions begin with an uppercase letter.

| Declaration | Meaning |
| --- | --- |
| `%emits ID NUMBER` | Declare token names for grammar checks. |
| `%backend direct` | Select a scanner backend. |
| `%token_kind struct` | Include locations with each token. |
| `%encoding BINARY` | Read bytes instead of UTF-8 characters. |
| `%x comment` | Declare an exclusive state. |
| `%s nested` | Declare an inclusive state. |
| `%shortest comment` | Use shortest match in the named state. |
| `%keywords ID "if"` | Convert an ID with the spelling `if` to `IF`. |
| `%accel none` | Disable scan acceleration. |
| `%option unicode` | Enable Unicode pattern handling. |

### Rules

A rule gives a pattern, optional attributes and a Ruby action. Use a state prefix to restrict when the rule applies. `<A,B>` lists states, `<*>` selects every state and `<A>{` applies a prefix to the rules up to the closing `}`.

```text
"if"        [priority: 2] emit :IF
[a-z]+      emit :ID
[0-9]+      emit :NUMBER, text.to_i
"//"[^\n]*  [channel: :comment] emit :COMMENT
```

A channel lets tools retain comments without exposing them to a parser that reads the default channel. Request `tokens(channels: :all)` to include them.

### Actions

An action runs once for the selected match. To use several lines, end the rule line with `{` and close the action with a `}` at the rule's indentation. An action of `|` uses the next rule's action. `text` contains the matched bytes. `emit :ID` returns the type with its original text, `emit :NUMBER, text.to_i` supplies a different value and `skip` consumes the match silently.

Use `more` to include a match in the next token. `less(n)` returns the suffix after the first `n` bytes for scanning again. Check that the next scan can make progress. See [action context](https://ydah.github.io/flexr/reference/action-context/) for the full interface.

### Ruby section

Call a helper when the conversion needs several lines. This lexer accepts underscores between groups of digits.

```text
%%
[0-9]+(?:_[0-9]+)*  emit :NUMBER, decimal
%%
class DecimalLexer < Flexr::Lexer
  def decimal
    text.delete("_").to_i
  end
end
```

Ordinary generation reads the rule file without running its Ruby actions. Loading the resulting class runs its Ruby section. Only run code you trust. A line containing just `__END__` in this section requires the optional `syntrix` gem during generation.

## Reusing patterns and rules

### Named patterns

A reference such as `{WORD}` inserts an earlier definition as a group. Here the first rule recognizes an identifier immediately followed by a colon.

```text
%accel none
LETTER  [A-Za-z_]
WORD    {LETTER}[A-Za-z0-9_]*
%%
{WORD}/":"  emit :LABEL
{WORD}      emit :ID
":"         emit :COLON
[ \t]+      skip
%%
class LabelLexer < Flexr::Lexer
end
```

Scanning `a: b` gives `LABEL`, `COLON` and `ID` in that order.

### Trailing context

In `A/B` the scanner must match both parts. The action sees only `A` and the next scan starts at `B`. The length of `B` contributes to longest-match selection. That is why the label rule above wins over the plain identifier.

### Lexical states

An exclusive state activates only its own rules. An inclusive state also inherits unqualified initial rules. `push` saves the old state, `pop` restores it and `begin_state` changes state without saving the previous one.

```text
%x comment
%%
"/*"                 push :comment; skip
<comment>"*/"        pop; skip
<comment>[^*]+       skip
<comment>"*"         skip
<comment><<EOF>>     error! "unterminated comment"
[a-z]+               emit :WORD
[ \t\r\n]+           skip
%%
class CommentLexer < Flexr::Lexer
end
```

In `one/*two*/three` only `one` and `three` become tokens. An end-of-input rule can report a missing closing delimiter.

### Runtime mode

Applications can define rules directly in Ruby. Use this form when a class builds its rules from application data.

```ruby
require "flexr"

class WordLexer < Flexr::Lexer
  rule(/[a-z]+/, emit: :WORD)
  rule(/\s+/, skip: true)
end

p WordLexer.new("a b").tokens
```

Run this class as Ruby. The command-line generator accepts the [rule file format](#rule-files).

## Overlapping rules

### Longest match and priority

At each position the default scanner considers the eligible rules in the current state. The longest match wins. A higher numeric priority breaks a length tie. Equal lengths and priorities leave the first declared rule in front.

```text
"if"        emit :IF
[a-z]+      emit :ID
"="         emit :ASSIGN
"=="        emit :EQ
```

On `if`, the first two rules tie and the result is `IF`. On `iffy`, the second rule wins by length. The last rule wins on `==` even though the assignment rule appears earlier.

### Eligibility

The parser can restrict the next choice with `lexer.next_token(expect: [:ID])`. A rule can also constrain its own use. For example, `"/"  [after_token: [:ID, :NUMBER]] emit :DIV` recognizes division after an identifier or number.

Filters inspect the last token on the default channel. Whitespace and hidden comments do not change it. A `nil` entry in the filter list represents the start of input. Use either `after_token` or `not_after_token` on a given rule.

### Investigating overlaps

Run `flexr check lexer.flexr --warn all` to look for ties and rules that can never win. Try the reported example with `trace --input`. If the spelling identifies a reserved word, a keyword table may express the decision more clearly than a pair of overlapping rules.

### Other selection policies

The `firstmatch` backend tries rules in source order. In the previous example it would split `iffy` into `IF` and `ID`. A shortest-match state instead stops at the shortest eligible body length.

An action can call `reject!` to try another candidate at the same position. Avoid external side effects before rejecting. The lexer cannot undo writes to files or changes to application objects.

## Debugging the lexer

### Reports

```shell
flexr stats calc.flexr
flexr explain calc.flexr
flexr explain calc.flexr --rule 1
```

`stats` reports the size of the deterministic finite automaton (DFA). `explain` shows the patterns and their lowered forms. Rule numbers start at zero, so rule 1 in the calculator matches integers. A backup bound describes how far the machine may read beyond its last accepting state.

### Traces

```shell
flexr trace calc.flexr
flexr trace calc.flexr --input '12 + 3' --format json
flexr trace calc.flexr --input '12 + 3' --generated
```

With no input, `trace` describes the machine. With input, it executes the lexer, including skipped rules and Ruby actions. Compare the selected rule, byte range and lexical state at the first unexpected token.

Input tracing and `lsp --spec` load trusted Ruby from a temporary file. The value of `__FILE__` reflects this file. Code that refers to `__dir__`, `__FILE__` or `require_relative` requires a writable specification directory so relative imports resolve beside the source.

### Warnings

```shell
flexr check calc.flexr --warn all --format json
flexr check calc.flexr --warn-as-error
```

Use diagnostic codes to identify a problem across releases. The [diagnostic catalog](https://ydah.github.io/flexr/reference/diagnostics/) describes common errors. Informational overlap reports do not fail a check with `--warn-as-error`.

### Profiling

Collect inputs that resemble production traffic. With a corpus of arithmetic expressions, try the following build.

```shell
flexr generate calc.flexr --profile 'corpus/*.txt' -o profiled.rb
```

Check the resulting token stream against an ordinary build. Measure with the API the application uses. A parser that reads one token per call may see different costs from a tool that collects all tokens. See [Profiling](https://ydah.github.io/flexr/development/profiling_md.html).

## Comparing lexers

### Inputs

`flexr diff` compares a single rule selection in each lexical state. It reads two specifications, or the committed and working copies of one specification.

```shell
flexr diff old.flexr new.flexr
flexr diff --base HEAD calc.flexr --format markdown
```

### Diff options

Use `--format json` for automation or `--format markdown` for a review. With `--base`, the named commit must be available in the local repository. The `--max-dfa-states` option bounds the search.

### Matching states

The comparison considers the selected body length and effects such as a token type, channel or literal state change. If rules use previous-token filters, the command considers the relevant previous token types separately. Actions that depend on arbitrary Ruby code can make the result inconclusive.

### Output

Suppose an edit changes the token for `"+"` from `PLUS` to `ADD`. The shortest differing input is `+` at byte zero. The report describes each selection, so a reviewer can distinguish a renamed token from a change in match length. The comparison does not establish equivalence of arbitrary Ruby actions.

### Exit status

| Status | Interpretation |
| --- | --- |
| 0 | Every compared state has the same selection. |
| 1 | At least one state differs. |
| 2 | The comparison failed or could not establish equality. |

## Automaton diagrams

Use `dot` to inspect transitions and accepting states. The second command requires Graphviz.

```shell
flexr dot calc.flexr > calc.dot
dot -Tsvg calc.dot -o calc.svg
```

An accepting state shows the index of its rule and, in parentheses, the condition for the match, such as `(line start)` for `^` or `(next = EOF or LF)` for `$`.

Follow the digit transition to find the loop that accepts a multi-digit integer. The next non-digit ends the number and remains available to the next rule. For a large lexer, start with `explain` and a trace of one input before inspecting the graph.

## The generated lexer

### Interface

Load `calc.rb` once and construct an instance for each input. A string and a readable IO both work. `next_token` advances the scanner and returns `nil` at end of input. `each_token` iterates over the remaining tokens. `tokens` collects them in an array.

```ruby
require_relative "calc"

lexer = CalculatorLexer.new("12 + 3")
p lexer.next_token  # [:INTEGER, 12]
p lexer.tokens      # [[:PLUS, "+"], [:INTEGER, 3]]
p lexer.next_token  # nil
```

### Token values

The default `array` token is a pair of type and value. With `%token_kind yield`, `each_token` supplies the type and value as separate block arguments. Use `%token_kind struct` to access `type`, `value` and `location` by name. A token with a `nil` value still counts as a token.

### Locations

Byte ranges start at zero and exclude the end offset. Lines and columns start at one. UTF-8 columns count characters and binary columns count bytes. The end position is immediately after the token.

```shell
flexr calc.flexr --token-kind struct -o located.rb
```

```ruby
require_relative "located"

token = CalculatorLexer.new("12 + 3", filename: "sum.txt").next_token
p [token.type, token.value]                         # [:INTEGER, 12]
p [token.location.byte_begin, token.location.byte_end] # [0, 2]
```

### Standalone output

An ordinary generated lexer uses the Flexr runtime. A standalone file includes the runtime it needs.

```shell
flexr generate calc.flexr --standalone -o portable.rb
ruby --disable-gems -r ./portable.rb -e 'p CalculatorLexer.new("42").tokens'
```

For a Ruby 2.5 or 3.0 deployment, add `gem "syntrix", "~> 0.1.1"` to the build environment and pass `--target-ruby 2.5` or `--target-ruby 3.0` with `--standalone`. The generator checks the target syntax. Write compatible actions and avoid features such as Ractors and Unicode property escapes on these targets.

Use `--isolate-runtime` to embed the runtime under the lexer's namespace when another Flexr runtime is already present. This transformation also uses Syntrix. Ordinary generation and the resulting scanners require no Syntrix installation.

### Other targets

JavaScript output supports a portable subset of actions. The calculator uses Ruby's `text.to_i`, so `flexr check calc.flexr --portable` reports `FLEXR-E038`. Save this variant as `portable.flexr` to keep the digits as text and convert them in the consumer.

```text
%%
[ \t\r\n]+  skip
[0-9]+      emit :INTEGER
"+"         emit :PLUS
%%
class PortableLexer < Flexr::Lexer
end
```

```shell
flexr check portable.flexr --portable
flexr generate portable.flexr --target js -o calc.mjs
```

```javascript
import { createLexer } from "./calc.mjs";

const tokens = createLexer("12 + 3").tokens();
console.log(tokens.map(token => token.value)); // ["12", "+", "3"]
```

For syntax highlighting, `flexr export` can produce Rouge, TextMate or Monarch definitions. Each format has its own limits.

### Input and checkpoints

A pull lexer reads a string or an IO. If input arrives in chunks from an event loop, use `CalculatorLexer.push`, pass each chunk to `feed`, then call `finish` to deliver the final tokens. Concatenate the arrays returned by these calls. A chunk boundary can occur in the middle of a token.

A checkpoint records a point to which the scanner can return. Save it with `lexer.checkpoint` and resume with `lexer.restore(checkpoint)`. Application state changed by an action is outside the checkpoint. See [runtime reference](https://ydah.github.io/flexr/reference/runtime/).

### Skeletons

```shell
flexr skeleton calc.flexr --format json
flexr skeleton calc.flexr --verify
```

The first command finds short inputs that exercise DFA transitions. The second runs trusted actions in runtime, generated and standalone modes and compares outcomes. Matching errors count as agreement. Inspect uncovered transitions separately.

## Error handling

### Input errors

An unmatched character normally raises `Flexr::LexError`. Use `error_mode: :token` to receive a token for the unmatched input or `error_mode: :panic` to skip it and continue.

```ruby
require_relative "calc"

lexer = CalculatorLexer.new("1?2", error_mode: :token)
p lexer.tokens
# [[:INTEGER, 1], [:error, "?"], [:INTEGER, 2]]
```

### Recovery and limits

Assign a callback to `lexer.on_error` to choose `:skip`, `:token`, `:halt` or `:raise` for each error. An action can call `error!` to report a domain-specific failure such as an unterminated string.

For an input stream, choose a maximum token size appropriate for the language. `max_token_size` limits the bytes in one token. A limit violation is a runtime error and can occur before the action runs.

## Building with Flexr

### Build steps

Generate the lexer before loading the parser. Track the specification, the generator version and any grammar or profile files as build inputs. A simple Rake task can rebuild the calculator when its specification changes.

```ruby
file "calc.rb" => "calc.flexr" do
  sh "bundle", "exec", "flexr", "generate", "calc.flexr", "-o", "calc.rb"
end
```

### Racc and Lrama

```shell
flexr new racc_calc --parser racc
flexr new lrama_calc --parser lrama
```

Racc expects a token pair and a special end marker. `lexer.racc_next_token` returns `[false, "$end"]` at EOF. A parser can delegate its `next_token` method to that adapter.

[Lrama](https://ruby.github.io/lrama/manual.html) generates a C parser. Its `yylex` adapter must map Flexr token names to terminal numbers and pass semantic values to the parser. The generated calculator project demonstrates this boundary.

```shell
flexr tokens calc.flexr --format lrama
flexr check calc.flexr --grammar parser.y
```

Keep `%emits` in sync with the grammar's `%token` declarations. This check compares names. Test action values with the parser as well.

### Context-dependent lexing

Generate with `--lrama-grammar parser.y` or `--racc-grammar parser.y` to use the terminals allowed by parser states. The lexer and parser must come from the same grammar revision. Pass the current state with `lexer.next_token(parser_state: state_id)`.

When the parser already computes its expected terminal set, pass `expect:` directly. This can resolve ambiguous spellings without creating another lexical state.

## Comparison with flex

Both tools separate definitions, rules and user code with `%%`, and both support start conditions and trailing context. Flexr actions run in Ruby. A C action that updates `yylval` needs a Ruby action that emits the corresponding value.

```shell
flexr import scanner.l -o imported.flexr
flexr check imported.flexr --warn all
```

Review the warnings and compare the token streams on representative input. For a Rexical file, run `flexr import scanner.rex`. Select `--from oedipus_lex` for the Oedipus dialect. Pay particular attention to scanners that rely on first-match order.

## Questions and answers

**Can I pass a Ruby lexer class to the generator?**

Use the class directly with the runtime API. For generation, move its declarations and rules to a rule file. A runtime declaration such as `rule(/[a-z]+/, emit: :WORD)` becomes `[a-z]+  emit :WORD` between the two separators.

**Why does a keyword match the beginning of a longer word?**

Check the backend. A `firstmatch` lexer can choose an earlier keyword rule before trying a longer identifier. Use longest match, add an appropriate boundary or remap identifiers with a keyword table.

**Why is the second call to tokens empty?**

The first call consumed the input. Create a new instance for another pass or restore a checkpoint saved before the first read.

**Can a generated scanner run without installing Flexr?**

Yes. Generate with `--standalone` and package any libraries your own actions require. Run the resulting file on the target interpreter before distributing it.

## License

Flexr is available under the [MIT License](https://github.com/ydah/flexr/blob/main/LICENSE.txt).
