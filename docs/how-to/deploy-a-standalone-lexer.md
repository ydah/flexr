# Deploy a standalone lexer

Use `--standalone` to embed the flexr runtime into the generated file:

```sh
flexr lexer.flexr --standalone -o lexer_standalone.rb
```

The generated file embeds the runtime needed to execute its compiled tables.
Compiler, generator and minimizer sources are omitted. The regexp reference matcher and Unicode tables
are included only when the selected backend or trailing context needs them. It
can be loaded by a Ruby process that does not have the flexr gem installed:

```sh
ruby -e 'load ARGV.fetch(0); p Lexer.new("12").tokens' lexer_standalone.rb
```

Generate with the flexr gem on Ruby 3.4 or newer. Install `syntrix` 0.1.1 or later when
using `--target-ruby`, `--isolate-runtime`, or a Ruby section with an
`__END__` marker. Running the artifact requires only Ruby and any libraries
your own actions use.

Standalone output is larger and duplicates the runtime for every artifact.
Prefer ordinary generated output when several lexers share one application and
can depend on the flexr gem. The standalone behavior is covered by the CLI
end-to-end test.
