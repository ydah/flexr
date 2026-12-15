# Ruby LSP integration

Flexr includes an optional add-on for [Ruby LSP](https://shopify.github.io/ruby-lsp/add-ons.html)
for editing runtime lexer classes in Ruby files named `*.flexr.rb`. The
add-on uses Ruby LSP `~> 0.26.11`. Incompatible versions skip activation.
The lexer runtime does not depend on Ruby LSP.

To generate a lexer, write a rule file with a `.flexr`, `.l`, or `.lex`
extension. To highlight documents in the language your lexer recognizes,
use the [Flexr language server](language-server.md).

Keep Flexr in the project's bundle. Ruby LSP discovers the add-on
automatically. Hover over a rule to see its literal priority and channel.
Hover over a keyword table for a description of token remapping. The
add-on uses the editor's current syntax tree without evaluating the Ruby
file. Use `flexr check` on a rule file to see compiler diagnostics.

## Navigation and completion

- Go to Definition jumps from literal state names in `begin_state`, `push`,
  `push_state`, and `self.state =` inside lexer actions to their `state` blocks.
- Completion suggests token symbols in `emit :PREFIX` and `emit: :PREFIX`.
  Suggestions come from literal `emits` declarations, other shorthand
  rules, and keyword tables in the same lexer. Ruby LSP identifies the call
  under the cursor, so completion may omit calls with ambiguous literal
  value arguments.
- The document outline shows rules and nested lexical state blocks under
  the lexer class. Select an entry to jump to its pattern or state name.

Navigation uses the syntax tree Ruby LSP recovers from the unsaved
`.flexr.rb` buffer. It is available while an action is unfinished.

The add-on honors the server's negotiated UTF-8, UTF-16, or UTF-32
position encoding.

To run the integration tests against the real Ruby LSP server:

```sh
BUNDLE_GEMFILE=gemfiles/ruby_lsp.gemfile bundle install
BUNDLE_GEMFILE=gemfiles/ruby_lsp.gemfile bundle exec rspec -Ilib -Ispec test/ruby_lsp_addon_spec.rb
```
