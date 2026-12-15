# Scanner tables

A deterministic finite automaton (DFA) records the next state for each input byte. A lexer with multiple lexical states can have a separate machine for each one. The generated code also needs to know which rule to run when a machine accepts.

## Byte classes

If two bytes always select the same transition, the table can give them a single column. For a decimal integer pattern the ten ASCII digits often share one column. Adding a rule for a leading zero can split that column. Use `flexr stats` before and after the change to see the effect on the machine.

## Representation

The `table` and `direct` backends implement longest match with different layouts. The representation on disk is a separate choice. Packed output encodes the tables compactly. Literal output exposes Ruby arrays and is useful when reviewing a small machine.

```shell
bundle exec ruby exe/flexr examples/calculator/lexer.flexr --table-format literal -o literal.rb
bundle exec ruby exe/flexr examples/calculator/lexer.flexr --table-format packed -o packed.rb
wc -c literal.rb packed.rb
```

Compare generated file size, startup cost and steady-state throughput separately. A smaller file can take longer to load. Generate a coverage corpus with `flexr skeleton` to exercise machine transitions, then check real inputs with the same token API your application uses.

See the [automaton implementation](https://github.com/ydah/flexr/tree/main/lib/flexr/automaton) and [generator](https://github.com/ydah/flexr/tree/main/lib/flexr/codegen).
