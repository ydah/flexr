# Split the runtime load boundary

Both `require "flexr"` and `require "flexr/runtime"` load the scanner kernel.
The kernel defines the generated artifact installer, the DFA table types,
and the interpreter used when a generated scanner falls back to table
execution. For example, filtering tokens with `next_token(expect:)` can
use that interpreter with the artifact's existing tables.

A generated DFA lexer can install its tables and scan without loading the
compiler, the regexp parser, or the Unicode automata. Runtime lexer
definitions load the compiler when they first compile. A generated artifact
with contextual captures loads the replay class when it restores those
captures. A firstmatch lexer loads the Unicode property data when it first
matches a pattern that needs the data. A lexer loads error continuation when
it needs to describe unmatched input.

Standalone generation embeds its runtime source in the artifact. The
runtime entrypoint and its autoload declarations are for gem-backed lexers.

The load-boundary tests generate lexer files and execute them in fresh Ruby
processes. They check the tokens and the files Ruby loaded. The parity tests
compare runtime, generated, and standalone scanners.

```sh
bundle exec rspec spec/load_boundary_spec.rb spec/parity_contract_spec.rb
```
