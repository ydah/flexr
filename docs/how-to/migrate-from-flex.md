# Migrate from flex

Translate a flex `.l` file into a Flexr rule file and generate a Ruby lexer.

```sh
flexr import scanner.l -o lexer.flexr
flexr check lexer.flexr
flexr lexer.flexr -o lexer.rb
```

Common rules and actions are translated, including `return`, `BEGIN`,
`yyless`, `yymore`, `ECHO`, `REJECT`, `yy_push_state`, `yy_pop_state`, and `|`. State
lists and `<STATE>{` blocks keep their meaning. The importer preserves header and footer text as
Ruby comments where possible. Run the result through `flexr check` before
loading it.

Patterns keep their flex meaning, including quoted text, trailing context such
as `ab/cd`, and the class operators `{-}` and `{+}`. The importer writes a final
`$` as `/\n`, because flex does not match `$` at the end of input without a
newline. flex accepts a pattern such as `[^*\n]*` that can also match an empty string,
which consumes nothing. The importer writes `[^*\n]+` instead. It also removes the spaces and
comments of `(?x:...)`.

After `yymore`, `yyless(n)` counts the kept text too, but `less(n)` counts only the
current match. The importer prints a warning if a file uses both.

An assignment to `yylval` followed by `return` becomes the token value. So does the value in a
token call of a Bison C++ parser. Flexr records the location itself:

| flex action | Rule-file action |
| --- | --- |
| `yylval.n = atoi(yytext); return INT;` | `emit :INT, text.to_i` |
| `yylval.n = strtol(yytext, NULL, 16); return INT;` | `emit :INT, text.to_i(16)` |
| `yylval.d = atof(yytext); return FLOAT;` | `emit :FLOAT, text.to_f` |
| `yylval.s = strdup(yytext); return ID;` | `emit :ID, text` |
| `return yy::parser::make_PLUS(loc);` | `emit :PLUS` |
| `return yy::parser::make_ID(yytext, loc);` | `emit :ID, text` |

Flexr tracks lines, so the importer drops a counter such as `++lineno;` and
prints a warning. Text that no rule matches is an error in Flexr. In flex the
default rule prints it, unless `%option nodefault` is set.

`%option caseless` (or `case-insensitive`) is kept. Options that describe
Flexr's normal behavior or only tune the generated C, such as `yylineno`,
`noyywrap`, `nodefault`, `stack`, `reentrant`, and `prefix`, need no translation. Any other
option, such as `lex-compat`, makes the import incomplete.

A rule for `<INITIAL>` does not run in the `%s` states of flex, but Flexr's `%s` states also use the
rules of the initial state. If a file has such a rule, the importer declares every state with
`%x` and writes the states of each rule. An `<<EOF>>` action without a state applies to every state
that has no action of its own.

A call of a function in your scanner, such as `{ count(); return(check_type()); }`, becomes
`count(); emit check_type()`. The importer adds a method for each function, which raises an error until
you write its body in Ruby. It reports each function once:

```text
warning: FLEXR-TODO: write the function count as a method of the lexer
```

A function that returns a token type must return the symbol, such as `:IDENTIFIER`.

Other C actions are reported as `FLEXR-TODO`; the command returns status 1
and does not create or overwrite the requested output file. Add `--draft` to
write the file anyway:

```sh
flexr import scanner.l --draft -o lexer.flexr
```

An untranslated action in the draft raises an error that quotes the C code.
Replace each one with Ruby and run `flexr check`. Also review rule overlaps: flexr uses
longest-match semantics, which can differ from a flex specification that relies
on rule order.

The importer translates `REJECT` without a condition. For this flex rule, however:

```text
[0-9]+[a-z]+    { if (is_unit(yytext)) return SIZE; REJECT; }
```

`flexr import` reports:

```text
warning: FLEXR-TODO: manual action translation required: if (is_unit(yytext)) return SIZE; REJECT;
```

Rewrite the action with `reject!`, and call `reject!` before the action emits
a token or changes state. Define helpers such as `unit?` as methods of the
lexer class.

```text
[0-9]+[a-z]+  unit?(text) ? emit(:SIZE) : reject!
```

See [Reject a match from an action](reject-a-match.md) for a runnable example.

The [CLI reference](../reference/cli.md) documents importer exit statuses and
the [errors reference](../reference/errors.md) documents `FLEXR-TODO` behavior.
