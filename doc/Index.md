# Flexr

Flexr turns text into tokens for Ruby applications. A rule file describes the patterns to match and the action to take for each match. Flexr can generate a scanner ahead of time or build a lexer from a Ruby class at runtime.

## Start here

- [Getting started](https://ydah.github.io/flexr/learn/getting-started/) and [Japanese guide](https://ydah.github.io/flexr/learn/getting-started-ja/) walk through your first lexer on `main`.
- [Stable documentation](https://ydah.github.io/flexr/stable/learn/getting-started/) follows the latest release.
- [Playground](https://ydah.github.io/flexr/playground/) runs examples in your browser with the released gem.

## Reference

- [Flexr Reference Manual](https://ydah.github.io/flexr/manual.html) covers the rule file format, matching, actions and parser integration on one page.
- [Guides and reference](https://ydah.github.io/flexr/docs/) includes tutorials, recipes, migration guides and detailed contracts.
- [Ruby API](https://ydah.github.io/flexr/Flexr.html) lists classes, modules and methods.

## Development

[Development documents](https://ydah.github.io/flexr/development/) cover contributing, architecture decisions, implementation records, internals, performance and releases.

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

The calculator is one of the [worked examples](https://ydah.github.io/flexr/examples/).

## Supported Ruby Version

Building and running Flexr requires Ruby 3.4 or later. The standalone generator can also produce scanners for Ruby 2.5 and 3.0 with a restricted set of features.

## License

Flexr is distributed under the [MIT License](https://github.com/ydah/flexr/blob/main/LICENSE.txt).
