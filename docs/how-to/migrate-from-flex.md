# Migrate from flex

Use the importer to translate a flex `.l` file into a Ruby specification:

```sh
flexr import scanner.l -o lexer.flexr.rb
```

Common rules and actions are translated, including `return`, `BEGIN`,
`yyless`, `yymore`, and `ECHO`. The importer preserves header and footer text as
Ruby comments where possible. Run the result through `flexr check` before
loading it.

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

```ruby
rule(/[0-9]+[a-z]+/) do
  unit?(text) ? emit(:SIZE) : reject!
end
```

See [Reject a match from an action](reject-a-match.md) for a runnable example.

The [CLI reference](../reference/cli.md) documents importer exit statuses and
the [errors reference](../reference/errors.md) documents `FLEXR-TODO` behavior.
