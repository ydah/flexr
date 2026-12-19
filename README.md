<h1 align="center">
  <img src="site/src/assets/flexr-logo.png" alt="flexr" width="160" height="160">
</h1>

<p align="center">
  <strong>A lexer generator for Ruby</strong><br>
  Generate a Ruby scanner from a rule file or define a lexer directly in Ruby.
</p>

<p align="center">
  <a href="https://rubygems.org/gems/flexr"><img src="https://img.shields.io/gem/v/flexr?style=flat-square&amp;label=gem&amp;color=319e8c&amp;logo=rubygems&amp;logoColor=white" alt="RubyGems version"></a>
  <a href="https://rubygems.org/gems/flexr"><img src="https://img.shields.io/gem/dt/flexr?style=flat-square&amp;label=downloads&amp;color=4d69af" alt="Total RubyGems downloads"></a>
  <a href="flexr.gemspec"><img src="https://img.shields.io/badge/Ruby-3.4%2B-cc342d?style=flat-square&amp;logo=ruby&amp;logoColor=white" alt="Ruby &gt;= 3.4.0"></a>
  <a href="https://github.com/ydah/flexr/actions/workflows/runtime.yml"><img src="https://img.shields.io/github/actions/workflow/status/ydah/flexr/runtime.yml?style=flat-square&amp;branch=main&amp;label=CI" alt="CI status"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-356aa0?style=flat-square" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/ydah/flexr/actions/workflows/codeql.yml"><img src="https://img.shields.io/github/actions/workflow/status/ydah/flexr/codeql.yml?style=flat-square&amp;branch=main&amp;label=CodeQL" alt="CodeQL status"></a>
  <a href="https://ydah.github.io/flexr/"><img src="https://img.shields.io/badge/website-project-317a66?style=flat-square" alt="Website"></a>
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/changelog-history-626b80?style=flat-square" alt="Changelog"></a>
  <a href="https://github.com/ydah/flexr/issues"><img src="https://img.shields.io/github/issues/ydah/flexr?style=flat-square&amp;label=issues" alt="Open issues"></a>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="https://ydah.github.io/flexr/playground/">Playground</a> ·
  <a href="https://ydah.github.io/flexr/">Documentation</a> ·
  <a href="https://ydah.github.io/flexr/manual.html">Reference manual</a>
</p>

---

## Quick start

Install flexr on Ruby 3.4 or newer.

```sh
gem install flexr
```

Save these rules as `lexer.flexr`. The two `%%` lines separate declarations,
rules, and the Ruby class that will contain the scanner.

```text
%emits INTEGER PLUS
%%
[ \t\r\n]+  skip
[0-9]+      emit :INTEGER, text.to_i
"+"         emit :PLUS
%%
class Lexer < Flexr::Lexer
end
```

## Generate a scanner

```sh
flexr lexer.flexr -o lexer.rb
ruby -r ./lexer.rb -e 'p Lexer.new("12 + 3").tokens'
```

```ruby
[[:INTEGER, 12], [:PLUS, "+"], [:INTEGER, 3]]
```

Load `lexer.rb` in your application with the flexr gem installed. Use
[`--standalone`](docs/how-to/deploy-a-standalone-lexer.md) to embed the runtime
when you need to distribute a single file that runs without the gem.

The generator accepts [rule files](docs/reference/cli.md#lex-style-rule-files)
ending in `.flexr`, `.l`, or `.lex`. It copies Ruby actions and helpers into
the scanner without executing them during generation. Only load scanners
built from trusted rules.

## Define a lexer in Ruby

Applications that build rules in Ruby can use the [runtime DSL](docs/reference/dsl.md) directly.

```ruby
require "flexr"

class Words < Flexr::Lexer
  rule(/[a-z]+/, emit: :WORD)
end

p Words.new("hello").tokens
```

## Matching rules

By default, flexr chooses the longest match at each input position. For
example, `==` wins over `=` even if the `=` rule comes first. For matches of
equal length, higher `priority:` values win. Definition order breaks ties
between rules with the same priority.

Rules support a [subset of Ruby regexp syntax](docs/reference/regexp.md)
designed for DFA matching.

## Playground

Run a lexer in the [browser playground](https://ydah.github.io/flexr/playground/)
to inspect its tokens, diagnostics, and match decisions.

![Playground scans two separate comments with an absence group, then shows the input that shadows an if rule.](docs/assets/playground-absence-and-diagnostics.gif)

[Open the specifications from the demo](docs/how-to/try-playground-demos.md).

## Documentation

- [Calculator tutorial](docs/tutorial/build-a-calculator-lexer.md) walks through building, checking, and generating a lexer.
- [Reference manual](doc/manual/manual.md) describes the rule file, commands and scanner interface in one document.
- [Documentation map](docs/README.md) links to how-to guides, including parser integration and migration.
- [Reference](docs/reference/README.md) covers the DSL, CLI, diagnostics, and API stability.
- [Examples](examples/) contains runnable lexers and parser integrations.
- [Changelog](CHANGELOG.md) lists release highlights and upgrade notes.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for local checks and
[RELEASING.md](docs/RELEASING.md) for the release process.

## License

MIT. See [LICENSE.txt](LICENSE.txt).
