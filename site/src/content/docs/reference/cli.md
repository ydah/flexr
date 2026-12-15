---
title: CLI reference
description: Validate, inspect, and generate lexers from the command line.
---

Use a `.flexr`, `.l`, or `.lex` rule file wherever a command expects `SPEC`.

| Command | Purpose |
| --- | --- |
| `flexr check SPEC` | Parse and diagnose a specification |
| `flexr diff LEFT RIGHT` | Find the shortest change to first rule selection in each lexical state |
| `flexr generate SPEC -o OUTPUT` | Write generated Ruby |
| `flexr trace SPEC --input STRING` | Run the lexer and inspect each match |
| `flexr new NAME --parser PARSER` | Create a calculator project for Racc or Lrama |
| `flexr --help` | Print command and option help |

Use `check` in CI and treat warnings according to the compatibility policy of your project. Run `trace` without `--input` to inspect the automaton without executing the actions.

```sh
bundle exec flexr check examples/calculator/lexer.flexr
bundle exec flexr generate examples/calculator/lexer.flexr -o tmp/calculator_lexer.rb
```

For complete options, output formats, and exit status behavior, see the repository's [CLI reference](https://github.com/ydah/flexr/blob/main/docs/reference/cli.md).

Follow the [calculator parser tutorial](https://github.com/ydah/flexr/blob/main/docs/tutorial/build-a-calculator-parser.md) to build a new project.
