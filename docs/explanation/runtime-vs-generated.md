# Runtime versus generated

Use a Ruby class for a lexer that builds patterns dynamically. Use a
[rule file](../reference/cli.md#lex-style-rule-files) to compile the DFA
before deploying your application.

| Concern | Runtime | Generated |
|---|---|---|
| Specification | Ruby class using the Flexr DSL | `.flexr`, `.l` or `.lex` rule file |
| DFA construction | First class use | Build time |
| Pattern definitions | Ruby expressions and methods | Named patterns, regular expressions and quoted text |
| Startup cost | Includes compilation | Loads compiled payload |
| Action code | Ruby block | Ruby source preserved in the artifact |

The Ruby generator preserves actions and the lexer class body. Treat generated
files as executable code and load only artifacts from trusted sources.

Both modes scan with loops from the same source. The generator writes the
scan loops into the artifact. Runtime mode defines general scanner methods from
that source when flexr loads. The first time each runtime lexer class scans, it
also generates methods for the table layout of its own compiled specification.
A runtime block action with no parameters runs as a method of the lexer, which
is how generated actions run. A block that takes parameters or leaves the block
with `return` or `break` still runs with `instance_exec`. So does every action
of a lexer whose class, ancestors, or instance override `instance_exec`.

The generated header and payload digest make artifact provenance visible. The
repository's mode-equivalence checks execute each example in both modes and
compare token streams.
