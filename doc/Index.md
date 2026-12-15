# Flexr

Flexr turns text into tokens for Ruby applications. A rule file describes the patterns to match and the action to take for each match. Flexr can generate a scanner ahead of time or build a lexer from a Ruby class at runtime.

## Quick Start

Install the released gem and check its version.

```shell
gem install flexr
flexr --version
```

To try the rule-file generator described on this branch, run these commands in a source checkout.

```shell
bundle install
bundle exec ruby exe/flexr check examples/calculator/lexer.flexr
bundle exec ruby exe/flexr examples/calculator/lexer.flexr -o calculator.rb
bundle exec ruby -r ./calculator.rb -e 'p CalculatorExample::Lexer.new("12 + 3").tokens'
```

The last command prints `[[:INTEGER, 12], [:PLUS, "+"], [:INTEGER, 3]]`.

[Open the Playground](https://ydah.github.io/flexr/playground/) to run an example in your browser. The public Playground uses the released gem.

## Reference Manual

The [Flexr Reference Manual](https://ydah.github.io/flexr/manual.html) covers installation, rule files, scanner behavior, diagnostics and parser integration on one page.

- [Getting started](https://ydah.github.io/flexr/learn/getting-started/) and [Japanese guide](https://ydah.github.io/flexr/learn/getting-started-ja/)
- [Stable documentation](https://ydah.github.io/flexr/stable/learn/getting-started/)
- [Examples](https://ydah.github.io/flexr/examples/) and [project overview](https://ydah.github.io/flexr/overview/)
- [Guides and reference](https://github.com/ydah/flexr/tree/main/docs)

## Development Documents

- [Profiling](development/profiling.md)
- [Scanner tables](development/scanner_tables.md)
- [Contributing to Flexr](https://github.com/ydah/flexr/blob/main/CONTRIBUTING.md)

## Supported Ruby Version

Building and running Flexr requires Ruby 3.4 or later. The standalone generator can also produce scanners for Ruby 2.5 and 3.0 with a restricted set of features.

## License

Flexr is distributed under the [MIT License](https://github.com/ydah/flexr/blob/main/LICENSE.txt).
