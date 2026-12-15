# Reject a match from an action

Call `reject!` in a rule action when the action decides at runtime that its
match should not count. Flexr then runs the next candidate that starts at the
same byte, like `REJECT` in flex.

## Fall back to shorter matches

This lexer reads a number followed by a unit as one `SIZE` token, but only for
units in a list that the application controls. Save it as
`sizes.flexr`:

```text
%%
[ \t\n]+      skip
[0-9]+[a-z]+  UNITS.include?(text[/[a-z]+/]) ? emit(:SIZE) : reject!
[0-9]+        emit :NUMBER
[a-z]+        emit :NAME
%%
class Sizes < Flexr::Lexer
  UNITS = %w[px em rem].freeze
end
```

```sh
flexr generate sizes.flexr -o sizes.rb
ruby -e 'require "./sizes"; p Sizes.new("12px 3em 5kg").tokens'
```

```text
[[:SIZE, "12px"], [:SIZE, "3em"], [:NUMBER, "5"], [:NAME, "kg"]]
```

For `5kg`, the first rule matches three bytes and rejects them. The remaining
candidates rank as longest match does, so the same rule runs again on `5k`
and rejects it, and then the `NUMBER` rule accepts `5`. Lexing continues after
the accepted candidate, so `kg` becomes a `NAME`.

## Reject before any effect

Call `reject!` before the action emits a token or changes state. Flexr does
not undo effects, so it stops the lexer instead:

```text
[0-9]+[a-z]+  emit :SIZE; reject!
```

```text
Flexr::RejectAfterEffectError: reject! after emit
```

The error's `effect` is `:emit` and its `code` is `FLEXR-E013`. Changes that
an action makes outside Flexr, such as appending to an array, are not undone
either.

## Review lexers that reject

`flexr diff` cannot predict a runtime decision, so it reports each state with
a rejecting rule as inconclusive and exits with status 2:

```text
state initial:
  inconclusive (a rule in this state can call reject!)
```

Lexers that enable `reject!` accept `max_reject_candidates:` in `new`. It
limits how many candidates one rejected match may rank, and defaults to 4,096.
See [`reject!`](../reference/actions.md#reject) for the ranking rules, the
states where rejection works, and its effect on incremental and parallel
scanning.
