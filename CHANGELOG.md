# Changelog

Notable changes to flexr, newest first. Release dates use Japan Standard Time
(UTC+09:00).

## Unreleased

### Export rules that depend on the text after a match

- `flexr export` accepts `$`, `\z`, `\b`, `\B`, and lookaheads at the end of a regexp, as in `(if|else)\b` or `[a-z]+(?=\()`, and trailing context, as in `[a-z]+/":"`. Before, all of them stopped the export. For TextMate and Monarch, that text must be on the same line.
- Lookaheads can also stand inside a regexp, as in `([^"#\n]|#(?!\{))+` for the text of a string with interpolation, or `(?!end)[a-z]+`. `$` and `\z` can stand in any place, as in `[0-9]+(?=[ ]*$)`.

### Emit the matched text as the token type outside Ruby

- The JavaScript target accepts `emit text`, `emit "+"`, and `echo`. In TypeScript, a lexer with `emit text` has the token type `string`.
- `flexr export` accepts `emit text`, `emit "+"`, and `emit nil`. A token map can name a type such as `"+"`. Tokens of `emit text` and `emit nil` become plain text. Before, each of these actions stopped the export.

### Find rules that are comments

- `flexr check` reports `FLEXR-W033` for a line such as `#.*  skip`. It is a comment in a rule file, so comments of the language were not skipped. Write `\#.*  skip`.

### Performance

- `flexr export` proves large lexers much faster. With `%option caseless` and 200 keywords it takes 1.3 seconds instead of 58, and with 200 `%s` states 2 seconds instead of minutes.
- `flexr export` accepts Unicode names such as `[\p{L}_][\p{L}\p{N}_]*` next to keywords. Before, it stopped at the search limit with a single keyword.

### Fixes

- `flexr check --grammar` reads the `token` section of a Racc grammar. Before, it reported every token as not declared. Without that section, it compares the names in the rules. In other grammars, it accepts tokens that only `%left`, `%right`, `%nonassoc`, or `%precedence` declares.
- Each `LexError` has a diagnostic with its position. Before, it was `nil` for `error!`, a wrong indentation, and `firstmatch` scans, so the documented way to show the line of an error raised `NoMethodError`.
- A `Pathname` as the input raises `ArgumentError`. Before, the lexer read the start of the file again and again and did not stop.
- When `flexr export` reaches the search limit, the error says so and names `--max-dfa-states`. Before, it could show an input that was not the problem.
- `FLEXR-W028` also finds undefined states after `then`, `else`, `?`, and similar words. For an unknown state, the help names the most similar one, or `initial` for `INITIAL`.
- The help for an unknown definition names the most similar one. An error about a missing `%%` line or a missing class says what to write.
- When no rule accepts a keyword, the error says that an action with a value, such as `emit :NAME, text`, does not count.
- When a rule can match an empty string, the error says how to change the state before a character.

## [4.15.0](https://github.com/ydah/flexr/compare/v4.14.0...v4.15.0) - 2027-01-01

### Export block comments and triple-quoted strings

- `flexr export --to rouge` accepts blocks such as `\/\*(?~\*\/)\*\/`. Before, every rule with an absence group `(?~...)` stopped the export.
- TextMate and Monarch accept a block whose closing text can overlap itself, such as `\"\"\"(?~\"\"\")\"\"\"`.
- `flexr export --allow-unclosed` exports a language with both `/* */` comments and a `/` operator to TextMate and Monarch. An editor then colors an unclosed comment to the end of the file, where Flexr reads the operator. Without the option, such a language stops the export as before.
- TextMate and Monarch accept blocks and strings in any spelling that ends at the first closing text, such as `\/\*([^*]|\*+[^*\/])*\*+\/` for a comment, or a triple-quoted string with escapes. Before, only `\/\*(?~\*\/)\*\/` and `\"(?:\\.|[^"\\])*\"` could cross a line feed.
- Rules with a lazy quantifier, such as `\/\*(.|\n)*?\*\/`, and the same rules written as `\/\*((?!\*\/)(.|\n))*\*\/`, can be exported to all three targets.
- Integers with separators, such as `[0-9]+(_[0-9]+)*`, work before a number rule with a fraction and an exponent.

### Export lexer states to TextMate

- `flexr export --to textmate` accepts `push`, `pop`, and `begin_state`. A state becomes a `begin`/`end` region, also for states inside each other, as in `"a#{b}"`. Before, any state operation stopped the export. A change that does not return to the state before it still does.
- A block whose closing text has a backslash before a digit, such as `\1`, ends where Flexr ends it. The TextMate engine took the text for a back-reference.

### Export a pop in the initial state to Monarch

- `flexr export --to monarch` accepts a `pop` that can run while the state stack is empty, such as a `}` rule that ends an interpolation. Monarch then returns to its root state, as Flexr does. Before, such a rule stopped the export.

### Export lexers with Ruby code in actions

- `flexr export` accepts actions that run other Ruby code, such as `@depth += 1; push :nested` or `emit :STRING, unescape(@string)`, and an `initialize` method that sets variables. The exporter reads the code, and stops if it can change the lexer in a way that the export cannot show, as in `pop if @depth.zero?`. The error names that part. Before, all such actions stopped the export.
- An `<<EOF>>` rule no longer stops the export.

### Check a committed editor grammar in CI

- `flexr export SPEC.flexr --to textmate -o PATH --check` exits with status 1 if the file at `PATH` is missing or out of date, and writes nothing, as `flexr generate --check` does.

### Find the name of a declaration

- The error for an unknown directive, such as `%state` or `%backen`, lists the supported ones. For `%state a b`, the error was `expected one value for %state`, which did not tell the problem.

### Find a variable that breaks the lexer

- `flexr check` reports `FLEXR-W032` if an action or a method assigns an instance variable that the runtime uses, such as `@buffer`, `@line`, or `@state`. Before, `@buffer = +""` in an action passed the check, and the lexer then stopped with an unrelated error.

### Performance

- `flexr export` takes about 15% to 25% less time for a lexer with 500 keywords.

## [4.14.0](https://github.com/ydah/flexr/compare/v4.13.0...v4.14.0) - 2026-12-31

### Export keywords to editors

- `flexr export` accepts a rule file with `%keywords`, for Rouge, TextMate, and Monarch. The words are highlighted as keywords unless the token map gives their type another name. Before, a keyword table stopped the export.

### Export a number rule after an integer rule

- `flexr export` accepts rules that need up to four characters to tell which one matches, such as `[0-9]+` before `[0-9]+(\.[0-9]+)?`, or a name such as `if-x` after the word `if`. Before, only one character was used, and these rules stopped the export.
- Each choice of a rule can have its own lookahead, so an integer rule such as `0|[1-9][0-9]*` works too.
- For TextMate and Monarch, a rule can join several texts that cross line feeds, as in `'[^']*'|\"[^"]*\"`. Before, each text had to be a rule of its own.
- When the export stops because two rules cannot be put in order, the error shows an input for these rules. Before, it could show other rules, which were not the problem.

### Review changes of end-of-input actions

- `flexr diff` adds a note when the `<<EOF>>` action of a state was added, removed, or changed, and JSON output has it as `eof_action`. Before, such a change gave only `no change`. The comparison still covers rules only, so the exit status is the same as before.

### Trace the input before an error

- `flexr trace` with an input prints the steps before a lexical error, or before an error in an action, and then the error. Before, it printed only the error.

### Find the values of an option

- The error for an unsupported value, such as `%backend fast`, `option :trace`, or `--color blue`, lists the supported values.

### Performance

- `flexr export` is faster for a lexer with many keywords before a name rule. With 76 keywords, the export takes 0.4 seconds. Before, 76 literal rules took about 10 seconds.

### Fixes

- An `ArgumentError` in an action, such as one from `Integer(text)`, no longer makes `flexr trace` print its usage and exit with status 2. The command prints the error and exits with status 1, as for other errors.
- `%keywords` or `keywords` without `emits` no longer gives the warning `FLEXR-W014` for every other token.

## [4.13.0](https://github.com/ydah/flexr/compare/v4.12.0...v4.13.0) - 2026-12-30

### Read the conditions of accepting states in diagrams

- `flexr dot` shows when a state accepts only at the start of a line, as `(line start)`, and only before certain input, as `(next = EOF or LF)` for `$`. Before, these states looked like states that always accept.

### Find the cause of a state error

- The error for `<INITIAL>`, the name in flex, now has a help line that names the state `initial`.
- When only one of two lexers has the compared state, the failure message of `tokenize_like` names the lexer without it. Before, the message said "on the left" or "on the right".

### Find a wrong option value

- When `--max-dfa-states` or `--rule` gets a value that is not an integer, the error names the option. Before, it said `invalid value for Integer()`.

### Performance

- Generated `firstmatch` lexers with rules such as `/first/i` or `/distinct/i` scan a String about 6 times as fast, with and without YJIT. Before, one rule with letters that Ruby can match as a ligature, such as `st` as `ﬆ`, kept the whole lexer from its tables. Input that contains such a character, `ß` included, still scans as before. Generate a lexer again to get the change.
- A `firstmatch` lexer that is defined in Ruby scans a String in linear time with rules such as `/\p{L}+/` or `/[[:alpha:]]+/`. Before, each token read the rest of the input. An input of 70 KB scans about 40 times as fast. Generated lexers already used tables for these rules.
- A lexer that reads a stream in parts and continues after errors with `on_error` no longer searches for the completion of each error in advance. The search now runs when the handler reads `continuation` or `diagnostic`, as for a String. With a rule such as `/\p{L}+/`, an error took about 230 ms and now takes less than 0.1 ms if the handler reads neither.

### Fixes

- `on_eof` in `all_states` or in a `state` block with several names applies to every state of the block, as `rule` does. Before, only the last state got the action, and the others ended without it. In nested `state` blocks, the action now applies to the outer states too.
- A `firstmatch` rule with a class such as `[[:alpha:]]` matches in `BINARY` input. Before, it matched nothing if a byte above `0x7F` came later in the input.
- `captures` works in a `firstmatch` rule such as `/(?<suffix>st)/i` when the rule matches a ligature such as `ﬆ`. Before, it raised `NoMethodError`.
- A `firstmatch` rule no longer matches part of a character. With `error_mode: :token`, a character that no rule matches gives one error token for each byte. Before, a rule such as `/[^é]/` matched the second byte of `é` in a String, as an invalid piece of text.

## [4.12.0](https://github.com/ydah/flexr/compare/v4.11.0...v4.12.0) - 2026-12-29

### Use case-insensitive rules on streams

These changes are for `firstmatch` lexers that read an IO with `retain_input: false`. Generate a lexer again to get them.

- A case-insensitive rule gives the same tokens for a stream as for a String. Before, `/[0-9]+(?:e[0-9]+)?/i` split `1e5` into three tokens if a chunk of the input ended inside it.
- A rule such as `/select/i` stops reading as soon as it cannot match. Before, a word such as `say` made the lexer read the whole stream, so a terminal or a socket got no token until it closed.
- A character that Ruby matches as several under `/i` no longer hides a rule. Before, `/ßa*c/i` did not match `ssaac`, and `/ffa*c/i` did not match `ﬀaac`.
- `flexr diff` compares `firstmatch` lexers with rules such as `/select/i`.

### Write comments in actions

- The JavaScript target and exports accept an action with comments. Before, one comment stopped them.
- Warnings about an action, such as `FLEXR-W030` for `return`, no longer read its comments and strings when flexr knows the effect of every statement.

### Performance

- Generated `firstmatch` lexers use tables for case-insensitive rules too. A small SQL lexer with 12 keywords runs about 6 times as fast, or 8 times with YJIT. Rules in which Ruby matches two letters as one character, such as the `st` of `/first/i`, still try one rule after another.
- Case-insensitive rules with a Unicode property, such as `/\p{L}+/i`, compile faster.

### Fixes

- An emitted value that contains the name of a runtime method, as in `emit :KEYWORD, "delegate"`, no longer stops the JavaScript target and exports or adds unused code to standalone lexers.
- `flexr import` ends with an error that names `--draft` when it cannot translate the whole file, such as a Rexical file with `inner` code. Before, it printed only warnings and wrote nothing.
- `flexr certify` reports a wrong option like the other commands. Before, the error showed the name of a Ruby class.

## [4.11.0](https://github.com/ydah/flexr/compare/v4.10.0...v4.11.0) - 2026-12-29

### Find mistakes in rule files

- `flexr check` and `flexr generate` warn with `FLEXR-W031` about an action that is only a Symbol, such as `[a-z]+ :ID`. The action needs `emit`; without it the lexer skips the text. With `--warn-as-error`, the command now fails for such an action.
- Errors for the syntax of other lexer generators say what to write instead: `%{ ... %}`, a pattern between slashes such as `/[a-z]+/`, a `//` comment, a definition name in lowercase, and a missing second `%%` line.
- A rule file that is not valid UTF-8 reports the place of the first wrong byte. Before, flexr printed the usage of the command.
- `flexr check` says which pattern to write when a rule calls `upto(...)`, which works only in the Ruby DSL. Before, it reported only a Ruby syntax error.

### Get help with command options

- Long options accept their value after an equals sign, as in `--format=json`.
- An unknown option names the closest one, such as `--format` for `--formt`.
- `-o` with a directory reports the path. Before, the error showed the name of a temporary file.

### Generate JavaScript from more rule files

- Actions for `--target js` can use `text.gsub`, `text.sub`, `text.delete`, `text.delete_prefix`, and `text.delete_suffix` with String literals, `text.strip`, `text.lstrip`, `text.rstrip`, `text.chomp`, and `text.size`. They can also be combined, as in `text.delete("_").to_f`. Before, `flexr generate --target js` and `flexr check --portable` rejected them. See the [portable subset](https://github.com/ydah/flexr/blob/v4.11.0/docs/reference/cli.md#check-portability).

### Performance

- `tokens` collects `%token_kind struct` tokens of lexers with `channel:` rules in one fast loop. Before, each token of another channel left the loop. A lexer that keeps its whitespace in a channel runs about 1.8 times as fast, or 1.3 times with YJIT. Generate a lexer again to get the change.

### Fixes

- A lexer generated with `--lrama-grammar` accepts every token before a default reduction. Lrama marks errors in its table with a number, and a default reduction with the same number made its parser state reject every token.
- `--lrama-grammar` reads the character literals that Lrama 0.8.1 added, such as `'\''`, `'\a'`, `'\101'`, and `'\x41'`. Before, it took each of them for a backslash.
- `flexr export` names a lookbehind with variable length when it rejects one. For a rule that continues on the next line, it suggests a block that a rule file accepts, such as `\/\*(?~\*\/)\*\/`. Before, both errors suggested `pattern("open") + upto("close")`, which is an error in a rule file.
- A single-file lexer runs without the gem when the Ruby section of its rule file starts with `require "flexr"`. `--standalone` and `--ruby-regexp` now leave the line out.
- flexr reads a rule file that starts with a byte order mark, which some editors on Windows write.
- `flexr import` reads a flex state block whose brace is on the line after the state and has a comment after it, such as `<STATE>`, then `{ /* note */`. Before, it imported the brace as a rule.

## [4.10.0](https://github.com/ydah/flexr/compare/v4.9.0...v4.10.0) - 2026-12-28

### Find the actions that slow the language server

- `flexr lsp --spec` names the lines of the actions for which it scans the whole document after each edit. Before, the message did not say which actions these were.

### Performance

- Generated lexers collect `tokens` in one fast loop when an action emits a slice without an end, such as `text[1..]`, or `text.size`, `text.reverse`, `text.gsub("_", "")`, `Integer(text)`, `Float(text)`, or a number such as `1e3` or `0xff`. Before, one such rule slowed the whole lexer. A small lexer with `text[1..]` runs about 3 times as fast. Generate the lexer again to get the change.
- `flexr lsp --spec` reuses tokens after an edit with these actions. Before, it scanned the document again. Inserting one character into a 100 KB document takes 2 ms instead of 110 ms with YJIT.

### Fixes

- `flexr lsp` applies edits correctly after an action raises, as `Integer(text)` does for `09`. Before, the server kept the text from before that edit, so the highlighting of the document stayed wrong. A document that raised when it was opened had no highlighting until the editor opened it again.
- Rules for the words `delegate`, `push_input`, and `scan_until` no longer count as calls of these methods. Before, a rule such as `"delegate"  emit :DELEGATE` stopped `--target js` with FLEXR-E038 and added unused code to standalone lexers.

## [4.9.0](https://github.com/ydah/flexr/compare/v4.8.0...v4.9.0) - 2026-12-28

### Use a generated JavaScript lexer in TypeScript

- `flexr generate --target js --dts lexer.d.mts` writes TypeScript declarations for the module. A check of `token.type` narrows `token.value`, and the compiler reports unknown token types, states, and channels. See [Use the module in TypeScript](https://github.com/ydah/flexr/blob/v4.9.0/docs/how-to/generate-a-javascript-lexer.md#use-the-module-in-typescript).

### Generate JavaScript from more rule files

- Actions for `--target js` can use `text.to_i`, `text.to_i(16)` with the base 2, 8, 10, or 16, `text.hex`, `text.to_sym`, `text.downcase`, and slices such as `text[1...-1]`. They can also be combined, as in `text[2..].to_i(16)` and `text.upcase.to_sym`. Before, `flexr generate --target js` and `flexr check --portable` rejected them. The values equal those in Ruby, and an integer outside JavaScript's safe integer range is a `BigInt`. See the [portable subset](https://github.com/ydah/flexr/blob/v4.9.0/docs/reference/cli.md#check-portability).

### Clearer errors

- `lineColumn(byteOffset)` on a generated JavaScript lexer gives the line and column of a token or an error, as in `lexer.lineColumn(error.byteOffset)`.
- Syntax errors in a rule file (`FLEXR-E010`) give the file name and the line once, below the message. Before, the message repeated them. The exception that the Ruby API raises still starts with both.

### Performance

- Generated JavaScript lexers scan faster. In Node.js, the JSON, TOML, GraphQL, and SQL examples run 3 to 5 times as fast. Generate the module again to get the change.

### Fixes

- Columns are correct after an unmatched character outside ASCII with `error_mode: :token` or `:panic`. Before, each byte of the character counted as one column, so a token after `€` was two columns too far to the right.

## [4.8.0](https://github.com/ydah/flexr/compare/v4.7.0...v4.8.0) - 2026-12-28

### Find mistakes in the Ruby code of a rule file

- `flexr check` reports Ruby syntax errors in actions and in the Ruby section, with the line in the rule file (`FLEXR-E039`). It compiles the code without running it. Before, only loading the generated lexer showed them.
- `flexr check` warns about settings and rules in the class body of a rule file, such as `token_kind :struct`, and names the declaration to write instead (`FLEXR-W029`). Before, `flexr check` and `flexr generate` accepted them, and the generated lexer failed to load.
- `flexr check` and `flexr generate` warn about `return` in an action, as in a flex rule such as `{ return :ID }`, which raises a `LocalJumpError` when it runs (`FLEXR-W030`). Write `emit :ID` instead.
- `flexr check --warn all` names the declared states that nothing in the file enters (`FLEXR-I009`), such as a comment state without a rule that pushes it.

### Clearer errors

- `flexr` names an unknown command and suggests a similar one. Before, it treated the misspelled command as a rule file and reported the next argument as unexpected.
- Errors about a missing file or output directory give its path without the names of Ruby functions and temporary files.
- A lexical error at a character that no token can start with names the character and the lexer state. Before, its help suggested completing a matched prefix, although nothing had matched.
- `LexError` names the character when the unmatched byte starts one outside ASCII, as in `unexpected byte "\xC3" of "é" (U+00E9)`. Before, the message was `unexpected byte "\xC3"`. Generated JavaScript lexers use the same message.
- Errors and warnings underline the right place in a line with East Asian characters or emoji. A terminal shows these two columns wide, but each counted as one.
- `flexr bench` names the input file and the line of a lexical error.

### Performance

- Struct tokens in lexers with `channel:` rules create fewer objects. With YJIT, a lexer that keeps whitespace and comments as trivia takes about 60% of the time, also with `tokens(channels: :all)`.
- `flexr lsp` answers edits faster in a large document that contains lexical errors. With YJIT, inserting one character in a document of about 180 KB with one error took 56 to 106 ms and takes 1 to 2 ms.
- `flexr lsp --spec` reuses tokens after an edit when the actions only emit, skip, or change the state, such as `emit :NUMBER, text.to_i` and `push :string`. Before, one such action made it scan the whole document again unless you passed `--pure-actions`. With YJIT, an edit of a 180 KB document took 51 ms and takes 1 ms; opening the document takes 0.4 s instead of 0.1 s.

### Fixes

- `flexr lsp` no longer exits when a document contains a character outside ASCII that no rule matches, such as `é` or an emoji. It reports the whole character once.
- `flexr lsp` keeps running when an action in the lexer raises an exception. The request that ran the action fails.
- `Marshal.load` restores struct tokens that have a channel or leading trivia. Before, it raised a `FrozenError`.
- A UTF-8 lexer reads the converted text of a `File` or pipe that Ruby converts to UTF-8, such as `File.open(path, "r:Shift_JIS:UTF-8")`. Before, it read the bytes in the file and raised a `LexError`. See [input in other encodings](https://github.com/ydah/flexr/blob/v4.8.0/docs/reference/runtime.md#input-in-other-encodings).
- Tokens have valid UTF-8 text when the input is UTF-8 text in a String marked as US-ASCII, which `File.read` returns under `LANG=C`. Before, their text was an invalid US-ASCII String, so `text == "é"` was false and `text.length` counted bytes.
- `Lexer.incremental` reads a US-ASCII String as UTF-8, so an edit can insert other characters. Before, the input and tokens after such an edit were invalid US-ASCII Strings, for example with a file that Ruby read under `LANG=C`.
- `flexr` generates the same file in every locale when a rule contains a character outside ASCII. Before, `LANG=C` wrote such characters as escapes, so `flexr --check` reported a current file as out of date.
- `flexr trace --input-file` gives actions UTF-8 text, as a lexer gets from `File.read`. Before, `text.length` counted bytes and the trace showed characters outside ASCII as escaped bytes.

## [4.7.0](https://github.com/ydah/flexr/compare/v4.6.0...v4.7.0) - 2026-12-27

### Find characters that a state cannot read

- `flexr check --warn all` names the characters that start no rule in a state (`FLEXR-I008`), such as `\` in a string state without a rule for escapes. See [informational diagnostics](https://github.com/ydah/flexr/blob/v4.7.0/docs/reference/diagnostics.md#informational-diagnostics).

### Performance

- `tokens` in lexers written as Ruby classes uses the fast loop with `backend :firstmatch` and for rules with `followed_by:` too. With YJIT, these take about 65% and 50% of the time.
- `tokens` in lexers written as Ruby classes uses the fast loop with `keywords` too. With YJIT, an input with many words takes about a third of the time.
- `tokens` in lexers written as Ruby classes uses the fast loop in lexers with `match: :shortest` states too, also inside those states. With YJIT, a template takes about a tenth to a third of the time.

### Fixes

- Lexers written as Ruby classes with a `followed_by:` rule scan inputs with many unfinished literals in linear time. Before, each unfinished literal read the rest of the input again.

## [4.6.0](https://github.com/ydah/flexr/compare/v4.5.0...v4.6.0) - 2026-12-27

### Upgrade from 4.5

- Lexers that 4.5 generated keep working. Run `flexr generate` again to get the faster scanning.
- A standalone lexer grows by 5 to 13 KB.

### Performance

The numbers compare `tokens` with 4.5.0, with YJIT.

- Standalone lexers use the same fast loops as other generated lexers. `tokens` takes about a quarter of the time for simple rules, a sixth for rules with `\b`, a quarter for `%backend firstmatch` rules with `^` or `$`, and 45% for `reject!` lexers; `next_token` takes about 60% for simple rules. Struct tokens gain less, because most of their time goes into building the tokens.
- `tokens` in generated lexers no longer slows down where rules change the state. A lexer that reads strings and comments in their own states takes about 40% of the time, and with struct tokens about 70%. This covers actions with one `push`, `pop`, or `begin_state` that emit the text or skip it, such as `pop; emit :STRING_END`.
- Generated lexers with `error_mode: :token`, `error_mode: :panic`, or `on_error` scan as fast as with `:raise`. Before, they left the fast loop for the whole input, even without errors. The JSON example takes about 12% of the time, and a lexer for a C-like language about 17%.
- Generated lexers read strings, comments, and other literals that may have no closing delimiter in the fast loop. A lexer for a C-like language takes about half the time, and the SQL example about 40%. Inputs with many unfinished literals still scan in linear time.
- `tokens` in generated lexers also stays in the fast loop for actions that emit a value read from the text, such as `emit :KEYWORD, text.to_sym`, `emit :STRING, text[1...-1]`, or `emit :NAME, "#{text}!"`. The Ruby subset example takes about a quarter of the time.
- Generated lexers with `after_token:` or `not_after_token:` scan faster. Simple rules take about 40% of the time. A `/` that can only be a division no longer reads ahead as a regexp literal, so a lexer for code with many divisions takes about 15% of the time, and `next_token` about 40%.
- `parallel_tokens` in standalone lexers uses these loops too. With struct tokens it was slower than `tokens`; now it is as fast or faster.
- `%backend auto` no longer always selects `direct` for standalone lexers. It compares the tables as it does for other lexers. To keep `direct`, name it with `%backend direct`.
- `tokens` in lexers written as Ruby classes returns to the fast loop after a rule with a block. Before, the first such rule ended it for the rest of the input. A lexer for a C-like language takes about 60% of the time. If strings are read in a state of their own, `tokens` takes about 60% of the time when one word in ten is a string. Inputs where most tokens come from blocks take the same time as before.
- `tokens` in lexers written as Ruby classes also uses the fast loop for rules with `^`, `$`, `\b`, lookahead, lookbehind, `after_token:`, or `not_after_token:`. Lexers with one such rule take between an eighth and a quarter of the time.

### Fixes

- `tokens` no longer raises an `IndexError` in lexers with `encoding BINARY` and struct tokens when a token starts inside a multibyte character of a UTF-8 String. Run `flexr generate` again to fix generated lexers.

## [4.5.0](https://github.com/ydah/flexr/compare/v4.4.4...v4.5.0) - 2026-12-27

### Upgrade from 4.4

- Lexers that 4.4 generated keep working. Run `flexr generate` again to get the faster scanning, after you check the two changes below.
- In a rule file, `\f`, `\v`, `\a`, `\b`, `\e`, `\0`, `\x`, and `\u` inside double quotes now mean what they mean in a Ruby string. Before, Flexr dropped the backslash, so `"\f"` matched the letter `f`. If a rule relies on that, remove the backslash before you run `flexr generate`. For a literal backslash, write `\\`.
- A lexer with `encoding BINARY` no longer compiles if a rule contains a character that UTF-8 encodes as several bytes, such as `"é"`. Write its bytes instead: `"\xC3\xA9"` in a rule file, or `/\xC3\xA9/n` in Ruby. If you used `"é"` to match the single byte `E9`, write `"\xE9"` or `/\xE9/n`.

### Escapes in quoted literals

- Rule files accept `\xHH`, `\uHHHH`, `\u{...}`, `\0`, and the control escapes above in double quotes, so `"\e["` matches a terminal escape sequence and `"\x00"` a NUL byte. This applies to patterns, definitions, `%keywords`, and rule options. An incomplete `\x` or `\u`, or bytes that are not valid UTF-8 in a UTF-8 lexer, report `FLEXR-E010`.

### Characters in binary lexers

- Every backend reports a rule with such a character as `FLEXR-E018` when it compiles the lexer. Before, the `table` and `direct` backends never matched the UTF-8 character, and `firstmatch` raised `Encoding::CompatibilityError` while scanning it.

### Performance

- Lexers with `reject!` scan the rules that only emit or skip about as fast as other lexers. A generated lexer that reaches a `reject!` rule every 100 tokens scans about 5 times as fast with YJIT. Run `flexr generate` again to get this. Standalone lexers and lexers defined in Ruby gain less.
- Rules with `\b`, `\B`, or lookbehind find their context from the previous byte when that byte decides it, instead of reading the last token again. In a generated lexer with `\b`, `next_token` and streams take about half the time with YJIT, and `tokens` about two thirds. Run `flexr generate` again to get all of this.

## [4.4.4](https://github.com/ydah/flexr/compare/v4.4.3...v4.4.4) - 2026-12-27

### Upgrade from 4.4.3

- Run `flexr generate` again for generated `%backend firstmatch` lexers to get the faster tables. Lexers that 4.4.3 generated keep working. Other lexers need no change.

### Performance

- Generated `%backend firstmatch` lexers scan up to 6 times as fast with YJIT, about as fast as `table` lexers; standalone ones about 1.8 times. `flexr generate` now writes tables that keep the rule order. Lexers whose rules start with `^` or end with `$` scan about 4 times as fast, except standalone ones. The tables need rules without trailing context, `\b`, lookarounds, or `after_token:`, and must be of moderate size. Other lexers keep trying the rules in order.
- `%backend firstmatch` rules with named captures or trailing context scan about twice as fast with YJIT on strings, and on streams that load at once. Flexr now reads the captures only when an action calls `captures`; actions that do gain about 10%.

## [4.4.3](https://github.com/ydah/flexr/compare/v4.4.2...v4.4.3) - 2026-12-27

### Upgrade from 4.4.2

- Run `flexr generate` again for generated `%backend firstmatch` lexers that use `\b` or lookbehind, to make the files smaller. Standalone lexers contain their own runtime, so they also need it for the faster scanning. Other lexers need no change.

### Performance

- `%backend firstmatch` lexers scan strings, and streams that load at once, about 2.5 times as fast with YJIT. Rules that start with `^` or end with `$` are included. In ASCII input, so are rules with `\b`, lookarounds, or anchors inside a pattern: two `\b...\b` rules scan about 12 times as fast. Rules with named captures or trailing context keep the slower path.
- Generated `%backend firstmatch` lexers with `\b` or lookbehind are much smaller. One `/\bif\b/` rule took 72 MB and now takes 0.7 MB, and more such rules add little. These lexers also load faster, 0.03 seconds instead of 1.4, and ten keyword rules generate in 1 second instead of 52.

## [4.4.2](https://github.com/ydah/flexr/compare/v4.4.1...v4.4.2) - 2026-12-27

### Upgrade from 4.4.1

- Run `flexr generate` again for your generated lexers. Lexers that 4.4.1 generated keep working, but only new output gets all of the faster scanning below. Standalone lexers contain their own runtime, so they also need it for the fixes. So do `%backend firstmatch` lexers with trailing context.

### Performance

- Generated lexers with `match: :shortest` states no longer take a slow path, unless a rule has trailing context. With YJIT, `next_token` is about 3.3 times as fast.
- Comments and other tokens on a channel no longer slow down `tokens` when it returns array tokens. With YJIT, a lexer with a comment channel is about 4.7 times as fast when generated and 4.4 times without generating. `next_token` gains about 1.2 times.
- Generated lexers with `%indentation`, `after_token:`, `not_after_token:`, or `reject!` use the faster `next_token` loop. With YJIT, `%indentation` and the previous-token rules are about 1.4 times as fast, and `reject!` 1.2 times.
- Lexers with `\b` or lookbehind that run without generating take 10 to 18% less time per token, with YJIT.
- Rules with `\b` inside a lookahead, such as `/a(?=b\b)/`, compile faster with `backend :firstmatch`: 0.5 seconds instead of 3.

### Fixes

- `%backend firstmatch` rules with trailing context try the other ends of their body, as Ruby does. `b+/b` did not match `bbb` at all, because its body took every `b`; now it matches `bb`. Rules such as `[a-z]+/:` are not affected.
- `FLEXR-W001` no longer calls a `%backend firstmatch` rule unreachable if an earlier rule wins only with its trailing context.
- After `reject!`, a token has the channel of the rule that produced it. If the rejected rule had another channel, tokens were missing from `tokens`, or tokens of a channel such as comments appeared in it. `after_token:` rules could also see the wrong previous token.
- After `reject!`, a rule whose token has `%keywords` returns the keyword type also without generating the lexer. It returned the base type.
- Rule files accept an empty list, such as `brackets: []` in `%indentation`.

## [4.4.1](https://github.com/ydah/flexr/compare/v4.4.0...v4.4.1) - 2026-12-26

### Upgrade from 4.4

- Run `flexr generate` again for your generated lexers. Lexers that 4.4.0 generated keep working, but only new output gets all of the faster scanning below.

### Importing and exporting

- `flexr import` writes flex groups as `(?:...)`, so `flexr check` no longer warns about captures in imported lexers.

### Performance

- `%backend firstmatch` lexers try only the rules that can start with the next character, so scanning no longer slows down with each rule. Ten keywords scan about 3.5 times as fast with YJIT, and forty keywords about 10 times. Input strings in US-ASCII also use the fast path.
- Lexers with named captures scan about 2.7 times as fast when generated and 4.4 times without generating, with YJIT. They no longer record groups while scanning: `captures` reads them from the matched text when an action calls it.
- Lexers that use named captures together with `^`, `$`, `\b`, lookarounds, or trailing context no longer take a slow path. With YJIT they scan 8 to 24 times as fast when generated and 3 to 6 times without generating.
- One rule with `<<EOF>>`, `more`, `less`, `scan_until`, `push_input`, or `delegate`, or one `%keywords` table, no longer slows down a whole generated lexer. With YJIT, `tokens` is 5 to 8 times as fast and `next_token` 2 to 3 times. Of 25 lexers of open source projects that we import from flex, 18 used such a rule. Lexers with channels gain about 1.5 times.
- Lexers with `\b` compile faster, which matters most for lexers that compile at startup. Twenty keywords such as `/\bif\b/` take 0.25 seconds instead of 1.7, and 0.5 seconds instead of 10 with `%backend firstmatch`.
- `%backend firstmatch` lexers compile faster when several rules use the same Unicode class. Twenty keywords such as `/if(?!\p{L})/` take 0.5 seconds instead of 6.7.
- `flexr export` is faster for lexers with many rules. A lexer for Soufflé Datalog takes 19 seconds to check instead of 274, one for Kconfig files takes 7 instead of 52, and smaller ones take about half the time or less. `flexr diff` also gains when a side uses `%backend firstmatch`.

### Fixes

- `captures` no longer adds the bytes after a repeated group to its value. `/(?<y>b)+cc?/` gave `"bc"` for `bbbcc`, and now gives `"b"` as Ruby does.
- `%backend firstmatch` rules no longer raise `NoMethodError` when their only lookbehind is in a branch that can never match, such as `(?<!a)[&&b]|c`.
- `FLEXR-W001` no longer calls a rule unreachable because an earlier one matches the same text only at a line start or line end, such as `^#.*` before `#.*`, or `;$` before `;`. Its advice to remove the rule was wrong.
- `FLEXR-W001` reports a rule for several states, such as `<A,B>x` or `<*>.`, once, and only if no state can reach it. It repeated the warning for each state where an earlier rule wins, and `--warn-as-error` failed.

## [4.4.0](https://github.com/ydah/flexr/compare/v4.3.0...v4.4.0) - 2026-12-26

### Importing and exporting

- `flexr export` writes a longer rule first when a shorter one comes before it, such as `[0-9]+` before `[0-9]+\.[0-9]+` or `[=<>]` before `==`. It also writes the longest choice of a regexp first, as in `<=|<` for `<|<=`. It stopped with an error before.
- `flexr export` accepts regexps that begin with `^`, such as `^#.*`.
- `flexr export` accepts Unicode properties and POSIX classes, such as `\p{L}` and `[[:space:]]`. It writes them as sets of code points, so every engine matches the same characters.
- `flexr export --to textmate` and `--to monarch` accept multiline strings that double the delimiter, such as `'It''s'` in SQL.
- `flexr import` translates the token calls of Bison C++ parsers, such as `return yy::parser::make_ID(yytext, loc);`.
- `flexr import` writes a repeated definition such as `{WS}*` as one repetition, so Ruby prints no warning when the lexer loads.
- `flexr import` accepts flex options and table sizes that only tune the generated C, such as `reentrant`, `bison-bridge`, and `%p 5000`.

### Performance

- Generated `table` lexers whose tables have more than 16,384 slots scan three to five times faster with `tokens`, and `next_token` takes about two thirds of the time. A lexer reaches that size with about 100 keywords or with `\p{L}`.
- Code generation is faster for large rule files. A Verilog lexer with 898 rules and 26 states takes 14 seconds instead of 78, and two other lexers with more than 200 rules take about a third of the time.
- `flexr export` is faster for lexers with many rules. A Thrift lexer with 52 rules takes 2 seconds to check instead of 16.

### Fixes

- `flexr import` reads flex blocks such as `<STATE>{ ... } /* <STATE> */`, whose end has a comment. The rules after such a block had the wrong states before.
- `flexr import` keeps `<INITIAL>` rules out of `%s` states, and applies `<<EOF>>` without a state to every state that has no action of its own.
- `flexr import` reads `%{ ... %}` on one line, comments that continue an action on the next line, `%state` and `%xstate`, and class names such as `[:Alpha:]`.
- `<initial,NAME><<EOF>>` in a rule file keeps the action for `NAME` when `NAME` is a `%s` state.

## [4.3.0](https://github.com/ydah/flexr/compare/v4.2.2...v4.3.0) - 2026-12-26

### Importing and exporting

- `flexr import --from oedipus_lex` translates rule states, state transitions, lookahead, and `$`.
- `flexr export` handles lexers with keywords and names. It adds a negative lookahead to a rule that a longer match can continue, such as `if` in `iffy`, and proves that the result selects the same tokens.
- `flexr export` accepts actions that emit a literal or a plain conversion, such as `emit :NUMBER, text.to_i`. With `--to rouge`, longest-match lexers can use `/i`.

### Performance

- `parallel_tokens` uses workers for generated lexers whose actions emit a plain conversion, such as `emit :NUMBER, text.to_i`. With four workers and YJIT, it takes about half the time of a serial scan for array tokens and a third for struct tokens.

### Fixes

- Rexical and oedipus_lex imports keep a literal name in braces, such as `/{{NAME}}/`. The imported rule file did not compile before.

## [4.2.2](https://github.com/ydah/flexr/compare/v4.2.1...v4.2.2) - 2026-12-25

### Performance

- `parallel_tokens` is faster than a serial scan again for generated lexers. With four workers and YJIT, the TOML example takes about 10 ms for 1.3 MB, down from 48 ms. A serial scan takes 19 ms. Lexers from 4.0.0 and later benefit without regeneration. Lexers whose serial scan is faster than workers now use it.
- On Windows with CRuby 4.1 or later, `parallel_tokens` uses Ractors again while the program has another live thread. CRuby 4.1 fixes the hang that 4.2.1 works around.

## [4.2.1](https://github.com/ydah/flexr/compare/v4.2.0...v4.2.1) - 2026-12-25

### Fixes

- `parallel_tokens` no longer hangs on Windows while the program has another live thread. It uses a serial scan there, because CRuby can wait forever for a Ractor.

## [4.2.0](https://github.com/ydah/flexr/compare/v4.1.0...v4.2.0) - 2026-12-25

### Patterns

- More lazy quantifiers compile: `/#.*?$/`, `/"(?:\\.|[^\\\n])*?"/`, `/.+?(?=<\/)/m`, `/".*?"|'.*?'/`, and other rules in which Flexr can prove where the repeat ends. A lazy quantifier that the next character ends also works in `firstmatch` rules, pattern values, and `followed_by:`.
- Patterns can contain comments such as `(?#name)`, and `\x` accepts one hexadecimal digit.

### Importing flex and Rexical files

- `flexr import` accepts flex patterns that can match an empty string, such as `[^*\n]*`, and keeps the meaning of `(?x:...)`, `(?#...)`, repeated quantifiers, and `{-}` without case. It was compared with flex 2.6.4 on random rules and input.
- `flexr import` translates calls of functions that the flex scanner defines, such as `count(); return(check_type());`. It adds a method to write for each function, instead of a `FLEXR-TODO` for each rule. It also translates `REJECT;`, `break;`, and `continue;`, and reads a state block whose `{` is on the line after `<STATE>`.
- `flexr import` accepts Rexical rules such as `.*(?=$)`, which repeat one character and can match an empty string.

### Performance

- Generated lexers with trailing context, such as `[a-z]+/[ ;]`, run `tokens` more than 10 times as fast. They now match the context in the fast loop. Regenerate your lexers to get this.
- Runtime lexers with such trailing context run about 3 to 5 times as fast.

### Fixes

- A lazy quantifier before a literal `{`, as in `/.*?{/`, no longer reports a repeated quantifier.
- A repeated group with a lookahead of any length, as in `/(?:a*(?=[^b]+c)a)*/`, compiles. The compiler did not finish or reported too many DFA states.
- A pattern with text such as `#{name}` or `#$x` no longer runs as Ruby code when a generated lexer loads. It now matches the text, as it did in runtime lexers.
- A quantifier after another one, as in `x{2}{3}` or `x+*`, repeats the repetition as in Ruby. Flexr read the second one as plain text without an error.
- With the `x` flag, `\ ` matches a space. Flexr skipped the space, so it read `/a\ b/x` as `/a\b/`. It rejected `\#`.
- An inline option such as `(?i)` applies up to the end of its group, as in Ruby. It stayed on after the group in `(a(?i)b)c`, and `a(?i)b|c` now means `a(?i:b|c)`.
- A class with a negated property, such as `/[\P{Ll}]/i`, matches the same characters as Ruby.

## [4.1.0](https://github.com/ydah/flexr/compare/v4.0.0...v4.1.0) - 2026-12-25

### Performance

- Generated lexers with `\b`, lookaround, `^`, or `$` run `tokens` about 4 to 7 times as fast with YJIT. They now check these conditions in the fast loop, and lexers with `\b` or lookbehind collect tokens in batches. A word such as `foobar` no longer slows down because a rule `foo\b` starts the same way. Regenerate your lexers to get this.
- `%backend auto` selects `direct` for standalone lexers, so their `tokens` takes about a quarter less time.

## [4.0.0](https://github.com/ydah/flexr/compare/v3.2.0...v4.0.0) - 2026-12-24

### Upgrade from 3.x

- **Breaking** — `flexr generate`, `flexr check`, and the other commands accept only [rule files](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/cli.md#lex-style-rule-files) ending in `.flexr`, `.l`, or `.lex`. Rewrite each `.flexr.rb` specification as a rule file. See the [migration guide](https://github.com/ydah/flexr/blob/v4.0.0/docs/migration-v4.md). Ruby classes that use the DSL at runtime continue to work.
- **Breaking** — `--eval` and `flexr fix` are removed.
- For `--target-ruby`, `--isolate-runtime`, or Ruby sections with an `__END__` marker, add `gem "syntrix", ">= 0.1.1"` to the generator's Gemfile. It replaces the parser gem, Prism, and Ripper.
- Lexers generated by 3.x load in 4.0 without regeneration. Regenerate them to get the faster loops below.

### Rule files and patterns

- Rule files accept [actions on several lines](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/cli.md#lex-style-rule-files), `|` to share the next rule's action, state lists such as `<string,comment>` and `<*>`, and `<comment>{` blocks.
- Rule files accept `%option caseless` to ignore case in every pattern. `flexr import` translates it and no longer rejects flex files over `noyywrap` and other options that need no translation.
- Patterns accept [atomic groups and possessive quantifiers](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/regexp.md#atomic-groups) that match like plain ones, such as `/"(?:[^"\\]++|\\.)*+"/`. With them, `flexr import` can translate the CSS tokenizer of Nokogiri. Others still report `FLEXR-E014`.
- Nested character classes such as `[a-z[0-9]]`, a leading `]` as in `[]a]`, and `[^...]` with `&&` now match what Ruby matches. Flexr accepted them and matched other text. A class with the `i` flag no longer matches `k` and `s` because of `\W`.
- An invalid value in a rule-file declaration, such as `%backend fast`, now reports its line and exits with status 1. The CLI printed its usage text and exited with status 2.

### Importing flex and rexical files

- `flexr import` reads the `.rex` format of the [rexical gem](https://github.com/ydah/flexr/blob/v4.0.0/docs/how-to/migrate-from-rexical.md): sections, macros, states, options, and actions such as `{ self.state = :STR; [:open, text] }`. It could not import any of the samples that rexical ships. It also reports more rules that longest match would change.
- `flexr import` keeps the meaning of more flex patterns. It read trailing context such as `ab/cd` as a literal slash, applied the `*` in `"ab"*` to `b` alone, and read `"\n"` as two characters. It also rejected `\"` and `[[]`.
- `flexr import` translates `yylval` assignments such as `yylval.n = atoi(yytext); return INT;`, `yy_push_state`, `yy_pop_state`, and escaped characters such as `return '\n';`. It now reports C variable assignments and calls that it wrote as Ruby before.
- `flexr import` now gives a flex rule whose action is `|` the action of the next rule. It used the previous rule's action. It also translates `BEGIN(INITIAL)`, `BEGIN NAME`, and `<STATE>{` blocks.
- `flexr import --draft` writes an incomplete import, in which each untranslated action raises an error that quotes the C code.

### Checks

- `flexr generate --check` [fails when a committed output file is missing or out of date](https://github.com/ydah/flexr/blob/v4.0.0/docs/how-to/generate-a-lexer.md#check-committed-files-in-ci) and writes nothing.
- `flexr check --format github` [shows each diagnostic on its line in a pull request](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/cli.md#exit-statuses) when it runs in GitHub Actions.
- `flexr check` and `flexr generate` warn with [`FLEXR-W028`](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/diagnostics.md#warnings) when a rule-file action enters a state that is not declared.
- `flexr check` and `flexr generate` report `firstmatch` rules that an earlier rule always hides, such as `==` after `=`. [`FLEXR-W010`](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/diagnostics.md) now names only the pairs whose order can change a token. It named every pair of rules.
- [`FLEXR-W001`](https://github.com/ydah/flexr/blob/v4.0.0/docs/reference/diagnostics.md) no longer calls a rule unreachable when it wins only where an earlier rule fails its line end or trailing context. It also reports rules that can never satisfy their own.

### Speed

- A `File` or `StringIO` input scans about as fast as a String. The JSON example runs about 4 times as fast with YJIT and 2.5 to 3 times as fast without it. The lexer now reads such an input to its end on the first `next_token`, up to `max_buffer_size`, unless you pass `retain_input: false`. After it has read a whole IO, `input` returns a frozen String, as it does for String input.
- A `backend :firstmatch` lexer scans at the same speed for any input length. It read the rest of the input again for every rule it tried, so a 5 KB String took about 2.7 ms per token. It now takes about 14 µs. With `max_token_size`, a rule that does not match no longer raises `TokenTooLargeError`.
- `tokens` in a generated lexer returns to its batch after a token that needs `next_token`, such as one with an opaque action or a `$` condition. It used `next_token` for all tokens after the first one. A lexer with one such token in seven runs about 1.3 to 1.5 times as fast with YJIT.
- Generated lexers run `emit(:NAME, text)` as directly as `emit :NAME, text`. Where it was the only action that stopped the batch, `tokens` runs about 3.5 times as fast with YJIT.
- `tokens` on a generated lexer with `token_kind :struct` scans whole inputs in one loop, as it already did for `:array`. The JSON example runs about 1.6 times as fast with YJIT and 1.9 times as fast without it.
- `tokens` on a lexer class that is not generated collects tokens in one loop until the first rule with a block. A class whose rules only emit or skip runs about 4 times as fast with `:array` tokens and 1.5 to 2 times as fast with `:struct` tokens on inputs of 256 bytes or more.
- `token_kind :struct` creates tokens faster and with a third fewer objects. Locations always store their columns, so `case location in {column_begin:}` works without `option :eager_columns`, which now has no effect.
- Lexers with trailing context, lookahead, lookbehind, `^`, `$`, or `\b` scan String input about 1.3 to 2.5 times as fast with YJIT. One such rule slowed down every token of its state.
- A generated lexer with `^`, `$`, `\b`, lookaround, or trailing context scans the tokens of its other rules in the fast loop. With `^foo` or `;$` beside four simple rules, `next_token` runs about 1.7 times as fast with YJIT.
- `%backend auto` selects `direct` for [tables with more than 16,384 slots](https://github.com/ydah/flexr/blob/v4.0.0/docs/explanation/backends.md#auto), such as those of `\p{L}`. It usually selected `table`, which runs `tokens` at about a quarter of the speed there.
- A generated lexer with large tables, such as one that uses `\p{Lu}`, runs about 1.4 times as fast with YJIT.
- A lexer with `retain_input: false` scans about 1.4 to 1.5 times as fast with YJIT.
- `next_token` no longer allocates an extra object per call on the Ruby 4.1 development version.

### Fixes

- A token directly before a stray UTF-8 continuation byte keeps its full text in every lexer. A rule with `^`, `$`, `\b`, lookaround, or trailing context made the lexer drop the last character from such a token, and the JavaScript target disagreed with Ruby.
- A standalone lexer can load a separately generated child lexer without the flexr gem, as documented for `delegate`.
- Loading Flexr or a standalone lexer with `ruby -w` no longer prints warnings.

## [3.2.0](https://github.com/ydah/flexr/compare/v3.1.0...v3.2.0) - 2026-12-13

### Upgrade from 3.1

- A UTF-8 lexer that reads an IO now returns UTF-8 token text, as it does for String input. It returned binary text before. Code that calls `.b` on the text keeps working.
- `compile!` now rejects lexers that used to compile and then raise while lexing: trailing context that can match an empty string (`FLEXR-E005`), an unknown Unicode property in trailing context, and trailing context over `max_dfa_states` (`FLEXR-E006`). Trailing context now uses the lexer's `max_dfa_states` instead of the default limit.

### Unicode

- Accept every Unicode property name Ruby 4.0 accepts, such as `White_Space`, `Emoji`, `Extended_Pictographic`, `In_Basic_Latin`, `Age=...`, and long and short aliases.
- Read `\p{^L}` as `\P{L}`, as Ruby does.
- `[[:alnum:]]`, `[[:graph:]]`, `[[:print:]]`, and `[[:punct:]]` now match the same characters as in Ruby. Under `/i`, `[[:^upper:]]` and `[[:^lower:]]` also match Ruby.

### Performance

- Generated lexers run scanning, actions, and location tracking in one `next_token` loop, and batch `tokens` for any valid UTF-8 input.
- Line and column tracking no longer copies token text on ASCII input. `token_kind :struct` locations share one frozen filename.
- `next_token(expect:)` builds its expectation set once per frozen Array.
- A raised `LexError` searches for its continuation only when `continuation` or `diagnostic` is read.
- Lexers find acceleration regions only for the DFA states a scan reaches, and runtime lexers share trailing DFAs, acceleration regions, and push backup bounds across instances.
- DFA minimization is faster for rules with many character classes, such as Unicode properties.

### Fixes

- `parallel_tokens` no longer triggers a CRuby race that could crash Ruby 4.0 with a segmentation fault.

## [3.1.0](https://github.com/ydah/flexr/compare/v3.0.0...v3.1.0) - 2026-12-07

### Upgrade from 3.0

- `flexr certify --verify` now accepts schema 3 certificates only. If you have a schema 1 or 2 certificate, regenerate the lexer and rerun the original `flexr certify` command to replace it.
- For 1.x to 2.0 migration checks, run `flexr check --target 2.0` with Flexr 2.x. Flexr 3.1 removes that target.

### Lexer generation

- Write lexer rules and Ruby actions in a `.l`, `.lex`, or `.flexr` file. Rules can use named patterns, states, and trailing context.
- Generate a standalone StringScanner lexer with `--standalone --ruby-regexp`. It tries rules in source order and runs with Ruby's `strscan` library.
- Generate a standalone byte recognizer with `--recognizer` to get the matching token kind and ending byte offset.
- Use `--standalone --isolate-runtime` to load a generated lexer alongside Flexr or other generated lexers in the same process.
- Generated lexers reuse their interpreter for rules with trailing context, reducing per-token allocations.
- Generated Ruby files name the Flexr version and source specification at the top. Generation metadata appears at the end.
- `flexr new` creates Racc and Lrama projects with a Flexr 3.x dependency.

## [3.0.0](https://github.com/ydah/flexr/compare/v2.3.0...v3.0.0) - 2026-12-06

### Upgrade from 2.x

- Regenerate gem-backed lexers and deploy them together with flexr 3.0. Loading a lexer generated by 2.x with the 3.0 runtime raises `FLEXR-E020`. Existing standalone lexers continue to work.
- Remove `:experimental` from lexer options. Flexr 3.0 raises an error if a specification still declares it. See the [migration guide](https://github.com/ydah/flexr/blob/v3.0.0/docs/migration-v3.md).
- Flexr installs with no runtime gem dependencies. To generate standalone lexers for Ruby 2.5 or 3.0 with `--target-ruby`, add `gem "parser", "~> 3.3"` to the generator's Gemfile.
- The Unicode snapshot changes from 15.1.0 to 17.0.0. Review tokenization that depends on character properties or grapheme boundaries.

### Lexer features

- Match finite backreferences and lazy repetitions before fixed-width terminators. Control and meta escapes are supported in regexp sources.
- Filter rules with `after_token:` and `not_after_token:`. Call `reject!` before an action changes lexer state or emits a token to try the next matching rule.
- Use `Lexer.tape` to read token kinds and byte ranges without building a token object for every match.
- Generated lexers load faster. For rules that match UTF-8 text, `flexr generate --profile` can now select regexp acceleration.
- Generate Racc parser-state masks with `--racc-grammar` and type signatures with `--rbs`.

### Tools and targets

- Check portability with `flexr check --portable`, generate JavaScript with `--target js`, or export TextMate and Monarch grammars. The Playground runs portable examples in JavaScript.
- Serve semantic tokens and incremental updates with `flexr lsp`.
- Compare a specification against a Git revision with `flexr diff --base` or the lexer-diff GitHub Action. Use `flexr certify` to record and verify evidence for a generated lexer.
- Inspect lexer capabilities with `flexr explain --capabilities` and `flexr stats`. If the runtime lacks a capability a generated lexer needs, the load error names it.

## [2.3.0](https://github.com/ydah/flexr/compare/v2.2.0...v2.3.0) - 2026-11-25

### Added

- Regexp rules support positive and negative lookahead and lookbehind, `\b` and `\B`, and `^`, `$`, `\A`, `\z`, and `\Z` inside rules. Assertions use the active source across chunk boundaries. Lookbehind cannot see into a parent input paused by `push_input`.
- Use `\R` for line breaks, including atomic CRLF, and `\X` for extended grapheme clusters. Regexp rules also accept octal escapes, including multibyte UTF-8 sequences and binary bytes.
- Set `state(:raw, match: :shortest)` to select the shortest eligible token body in a lexical state. The next token can still read the trailing context.
- Feed chunks as they arrive with `Lexer.push`, `feed(bytes)`, and `finish`. Chunks can end inside a token, a UTF-8 character, or trailing context.
- Use `Lexer.incremental` and `document.relex(edit)` to update token streams after byte-range edits. Flexr reuses tokens where it can verify the surrounding context and falls back to a full scan for opaque actions by default.
- Use `Lexer.parallel_tokens` to scan large Strings with Ractors on CRuby 4.0.6 and later. Eligible table and direct lexers use declarative `emit:` and `skip:` rules. Other configurations use serial scanning.
- Generate Lrama parser-state token masks with `flexr generate --lrama-grammar` and use them with `next_token(parser_state:)`. `flexr check --lrama-grammar` reports tied terminals with a witness and a grammar state path.
- Use `flexr diff` to find the shortest input that changes rule selection, including comparisons between longest-match and `firstmatch` lexers. RSpec and Minitest helpers can check language inclusion, overlap, and equivalent rule selection with counterexamples.
- Collect DFA transition coverage from lexer tests. Reports include a shortest input and scan offset for an uncovered transition when one is reachable.
- Read valid continuation bytes and the shortest completion from `Flexr::LexError#continuation` for DFA lexical errors. The diagnostic points to the mismatching byte or EOF.
- Inspect DFA backup bounds with `flexr explain`, `trace`, or `dot`. `flexr check --warn all` can report a repeatable input for unbounded backup, and `--residuals` shows what longest-match rules can still match.
- Set `Flexr.cache_dir` to reuse compiled DFA tables across Ruby processes. Set it to `nil` to disable the cache.
- Pass representative input files with `flexr generate --profile GLOB` to tune the generated DFA scanner while preserving its token stream.
- Use `flexr generate --standalone --target-ruby 2.5` or `--target-ruby 3.0` to ship static DFA lexers for those versions without installing flexr on the target machine. The gem and generator still require Ruby 3.4 or later.
- Use `flexr export SPEC --to rouge` to generate a `Rouge::RegexLexer` from supported static rules. Use `--token-map` to map token kinds and channels. If Rouge would select a different match, export stops with a witness and the relevant rule location.

### Changed

- Overlapping rules such as `/a/` and `/a*b/` now scan long runs of `a` in linear time. Regenerate existing lexers to get this improvement.
- Runtime `table` and `direct` lexers start scanning sooner on uncached specifications with Unicode property rules. A lexer can now reach the DFA state limit during scanning, even if construction succeeded.
- `flexr check --warn all` reports `FLEXR-I005` when a named capture exceeds scanner limits. The capture remains available to the rule action.
- `flexr fix` checks rule selection before saving an edit. It shows a shortest counterexample if selection changes and asks for approval when a fix changes behavior or cannot be verified.

### Fixed

- Preserve ordered `firstmatch` alternatives and greedy repetition across chunk boundaries when Flexr can compile an ordered matcher. Regenerate existing `firstmatch` lexers to get the fix.
- Reject overlong UTF-8, surrogate encodings, and out-of-range code points when matching broad Unicode ranges.

### Upgrade notes

- `Lexer.new` and `push_input` now take a frozen snapshot of mutable Strings. If the lexer needs to see later changes to the caller's String, pass `freeze_input: false`.
- Deploy newly generated non-standalone lexers with the flexr 2.3 runtime when using the new scanner features. Standalone files embed the runtime.

## [2.2.0](https://github.com/ydah/flexr/compare/v2.1.0...v2.2.0) - 2026-11-22

### Added

- Read named regexp groups from `captures` in a rule action. Delegate a capture to another lexer with `delegate(ChildLexer, capture: :name)` while preserving the child tokens' locations in the parent source.
- Match a compiled DFA at a byte offset with `Lexer.recognizer` without running rule actions. Use `checkpoint`, `restore`, and `seek` to resume a lexer between token reads.
- Pass `expect:` to `next_token` or `racc_next_token` to let the parser restrict eligible token rules for the current read.
- Emit indent and dedent tokens for indentation-sensitive languages, pause the current source with `push_input` to scan an included file, and read runtime delimiters with `scan_until` or `scan_until_line`.
- Reuse named lexer rule sets with `use`, including in lexical states.
- Preview and apply supported diagnostic fixes with `flexr fix`. Ruby LSP offers the same fixes and adds state navigation, token symbol completion, and a rule and state outline for `.flexr.rb` files.
- Generate shortest inputs for DFA transitions with `flexr skeleton` and optionally verify scanner parity across runtime, generated, and standalone modes. Start a Racc or Lrama project with `flexr new --parser`.
- Import supported oedipus_lex `.rex` declarations with `flexr import --from oedipus_lex`, preserving first-match rule order.
- Try indentation, heredoc, and embedded JavaScript in the Playground when its runtime supports them. Copy a GitHub issue draft with the exact specification, input, runtime version, and diagnostics from a run.

### Upgrade notes

- Generated lexers using named regexp captures or lexer delegation require flexr 2.2 or later at runtime. Standalone files include their runtime.

## [2.1.0](https://github.com/ydah/flexr/compare/v2.0.0...v2.1.0) - 2026-11-22

### Added

- Use `(?~X)` in DFA rules to match text containing no substring matched by `X`. For example, `%r{/\*(?~\*/)\*/}` matches a C-style comment.
- Reuse named patterns across rules and combine them with alternatives, concatenation, intersection, difference, and complement. Use `upto` to consume through the first match of a terminator.
- Use `keywords` to turn exact identifier spellings into keyword tokens after the identifier rule matches. A longer identifier such as `ifx` still emits the identifier token.
- Retain comments and whitespace in named token channels for source tools. Collect them in input order with `tokens(channels: :all)` or read `leading_trivia` on structured tokens. Default iteration and parser token streams still return only default-channel tokens.
- Set `priority:` to break ties between equal-length DFA matches. Rules with equal priority continue to use source order.
- `flexr check` can flag shadowed keyword spellings and suggest replacing consecutive literal rules with a keyword table. With `--warn all`, it can also suggest `emit:` for simple emission blocks.

### Changed

- DFA scanning allocates fewer temporary objects. Regenerate lexer files to include the updated scanner paths.
- Generated lexers that use token channels or nonzero rule priorities require the Flexr 2.1 runtime. Standalone files include their runtime.

## [2.0.0](https://github.com/ydah/flexr/compare/v1.1.0...v2.0.0) - 2026-11-22

### Upgrade from 1.x

- Use Ruby 3.4 or newer to generate and run lexers, including standalone output.
- Regenerate v1 lexer files for v2. Loading a schema 1 file with the v2 runtime raises `FLEXR-E020`.
- With `token_kind :struct`, tokens and locations are immutable `Data` records. Replace field assignments such as `token.value = new_value` with `token = token.with(value: new_value)`. Field readers, read-only indexing, and the default array token format keep working.
- Use `:raise`, `:token`, or `:panic` for `error_mode`. An unknown value raises `ArgumentError` when the lexer is created.
- Run `flexr check SPEC --target 2.0` to identify structured-token declarations and check upgrade requirements. See the [v2 migration guide](https://github.com/ydah/flexr/blob/v2.0.0/docs/migration-v2.md).

### Added

- Edit and run lexer specifications in the browser Playground. Inspect diagnostics, DFA diagrams, trace steps, and generated code, or share an example by link.
- Use `flexr trace SPEC --input STRING` or `--input-file PATH` to see candidate lengths, rule selection, actions, and state changes as text or JSON. Tracing input executes the specification's Ruby code. Add `--generated` to trace the generated scanner.
- Compare a lexer's `emits` names with parser declarations using `flexr check SPEC --grammar parse.y`. Export them with `flexr tokens SPEC --format lrama`.
- Use token assertions and snapshots in RSpec and Minitest. Ruby LSP reports diagnostics and shows rule hovers for unsaved specifications. RBS signatures are available for the public API.
- Set `accel :strscan` to accelerate eligible whole-token ASCII matches.
- Call `Flexr::Generated.shareable!(Lexer)` before creating lexer instances in separate Ractors. Generated lexers with captured closures, EOF blocks, or firstmatch reference patterns are ineligible.

### Changed

- `backend :firstmatch` is stable and can be used without `option :experimental`. It selects the first matching rule in declaration order. The default backend still selects the longest match.
- Diagnostics show source locations and offending patterns when available. `FLEXR-W001` can show an input that shadows a rule, and some `FLEXR-E014` errors suggest regexp rewrites. Scripts can use `--format json` and match diagnostic codes.
- Scanning allocates fewer temporary objects when tracking token locations.

### Fixed

- Standalone lexers using `followed_by:` can run without the compiler.
- Generated lexers preserve UTF-8 literals in actions and surrounding Ruby source.
- Errors identify the source file when Prism cannot load and the generated file when its artifact format is incompatible.

## [1.2.0](https://github.com/ydah/flexr/compare/v1.1.0...v1.2.0) - 2026-11-22

### Upgrade to 2.0

- Run `flexr check SPEC --target 2.0` to identify structured-token declarations and
  see the Ruby and generated-artifact requirements for 2.0.
- Set `RUBYOPT=-W:deprecated` to find record mutations, unknown error modes,
  older Ruby versions, and generated lexers that need regeneration in 2.0.
  See the [migration guide](https://github.com/ydah/flexr/blob/v2.0.0/docs/migration-v2.md).
- 1.2 retains Ruby 3.1 runtime support, mutable `Struct` tokens and locations,
  and generated artifact ABI 1. The Ruby 3.3 minimum for static generation
  stays in effect.

### Added

- `trace --input` and `trace --input-file` show candidate lengths, rule
  selection, and actions in human or JSON output for runtime and generated lexers.
- Diagnostics identify specification locations and show examples for shadowed
  and overlapping rules. Unsupported regexp constructs include rewrite guidance.
- Compare `emits` with parser declarations using `check --grammar PATH` and
  export token declarations using `tokens --format lrama`.
- Optional Ruby LSP diagnostics and rule hovers, RSpec and Minitest token
  assertions, and RBS signatures for the stable public API.

### Changed

- The explicit `firstmatch` backend is stable and no longer requires
  `option :experimental`. The default still selects the longest match.

### Fixed

- Generated lexers preserve UTF-8 action literals and surrounding source.
- Missing Prism and incompatible generated-artifact errors identify the
  relevant source file and show how to resolve the problem.

## [1.1.0](https://github.com/ydah/flexr/compare/v1.0.0...v1.1.0) - 2026-08-13

### Added

- Runtime limits for lookahead, retained buffer size, and scanning steps, plus a
  cancellation callback. `retain_input: false` discards consumed input so
  streaming lexers can keep a sliding buffer.
- Regexp support for open repetition (`{n,}`), character-class intersection
  (`&&`), trailing hyphens in classes, and hexadecimal classes (`\h` and `\H`).
- Explicit `flexr/runtime`, `flexr/generator`, and `flexr/cli` entry points.
  `require "flexr"` loads build tools lazily.

### Changed

- Longest-match rules that use Unicode properties or POSIX classes match against the bundled Unicode 15.1.0 data.
- Looking up token positions no longer requires rescanning earlier input.
- Packed tables and the `direct` backend use less memory for transitions.

### Fixed

- Aligned action precedence, nested state membership, and structured errors
  across runtime, generated, and standalone modes.
- Static generation preserves heredocs and `__END__` data, resolves constants
  in source order, and retains interpolated regexp options. Unsupported DSL
  control flow and ambiguous lexer classes are rejected with `FLEXR-E017`.
- Generation refuses to overwrite its input, including symlink and hard-link
  aliases. Output writes are atomic and leave unchanged files untouched;
  non-`.flexr.rb` inputs default to a separate `.generated.rb` output.
- UTF-8 `less` and empty-match handling respect codepoint boundaries.
  Token limits apply before actions run, and non-progressing scan cycles raise
  a diagnostic instead of looping indefinitely.

### Upgrade notes

- Regenerate lexer artifacts when upgrading from v1.0.0. Generated files now
  record schema, runtime ABI, compiler, and Unicode versions; missing or
  incompatible metadata raises `FLEXR-E020`.
- The retained input buffer now defaults to a 64 MiB limit. Adjust
  `max_buffer_size` when retaining larger inputs, or use `retain_input: false`
  for streaming lexers that can discard consumed prefixes.
- Specifications become immutable after compilation. Later DSL changes raise
  `Flexr::FrozenSpecificationError`; unknown option names and conflicting state
  declarations are rejected immediately.
- Unknown alphabetic regexp escapes are rejected instead of treated as
  literals. Unknown `on_error` callback results raise
  `InvalidRecoveryActionError` instead of falling back to the default policy.
- `firstmatch` remains experimental. Runtime and generated modes share its
  rule-order behavior; differences from longest-match behavior produce
  `FLEXR-W010` instead of aborting generation.

## [1.0.0](https://github.com/ydah/flexr/tree/v1.0.0) - 2026-08-11

Initial release.

### Added

- A pure Ruby lexer DSL with deterministic longest-match selection and source
  order as the tie-breaker, available in runtime and generated modes.
- Static source generation with Prism, standalone output that does not require
  the flexr gem, and a Rake task for generating lexers during builds.
- Lexical states, trailing context, EOF actions, token locations, streaming IO,
  UTF-8 and binary input, and Unicode 15.1.0 property data.
- Stable `table`, `direct`, and `auto` backends, optional scanner acceleration,
  packed tables, and an experimental `firstmatch` backend.
- CLI diagnostics, rule and DFA inspection, Graphviz output, benchmarks, and
  import tooling for flex and Rexical specifications.

Runtime requires Ruby 3.1 or newer. Generation requires Ruby 3.3 or newer with
Prism available.
