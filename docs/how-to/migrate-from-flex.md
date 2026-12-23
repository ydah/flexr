# Migrate from flex

Translate a flex `.l` file into a Flexr rule file and generate a Ruby lexer.

```sh
flexr import scanner.l -o lexer.flexr
flexr check lexer.flexr
flexr lexer.flexr -o lexer.rb
```

Common rules and actions are translated, including `return`, `BEGIN`,
`yyless`, `yymore`, `ECHO`, and `|`. State lists and `<STATE>{` blocks keep
their meaning. The importer preserves header and footer text as
Ruby comments where possible. Run the result through `flexr check` before
loading it.

`%option caseless` (or `case-insensitive`) is kept. Options that describe
Flexr's normal behavior or only tune the generated C, such as `yylineno`,
`noyywrap`, `nounput`, and `noinput`, need no translation. Any other option,
such as `reentrant`, makes the import incomplete.

Untranslated C actions are emitted as `FLEXR-TODO`; the command returns status 1
and does not create or overwrite the requested output file. Complete the Ruby
action manually and repeat the check. Also review rule overlaps: flexr uses
longest-match semantics, which can differ from a flex specification that relies
on rule order.

The importer does not translate `REJECT`. For this flex rule:

```text
[0-9]+[a-z]+    { if (is_unit(yytext)) return SIZE; REJECT; }
```

`flexr import` reports:

```text
warning: FLEXR-TODO: manual action translation required: if (is_unit(yytext)) return SIZE; REJECT;
warning: FLEXR-TODO: could not translate flex return action: if (is_unit(yytext)) return SIZE; REJECT;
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
