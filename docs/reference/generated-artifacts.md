# Generated artifacts

## Dependency matrix

| Use | Build-time requirement | Runtime requirement |
|---|---|---|
| Runtime mode | None beyond the flexr gem | `flexr` gem |
| Normal generated mode | `flexr` gem on Ruby 3.4+ | `flexr` gem and Ruby 3.4+ |
| Standalone generated mode | `flexr` gem on Ruby 3.4+ | Generated file and Ruby 3.4+ standard library |

The runtime gem and generator support Ruby 3.4 and newer. A generated file can be loaded by a compatible
runtime without the generator installed.

Generated files use artifact schema 3 and runtime ABI 3. The runtime rejects
schema 2 files with `FLEXR-E020`; regenerate them with the installed
generator. Standalone files embed their runtime and keep loading without the
gem, so regenerate them only to pick up generator changes.

## Ractor sharing

Load a generated class in the main Ractor, then explicitly prepare its data:

```ruby
load "lexer.rb"
Flexr::Generated.shareable!(Lexer)
worker = Ractor.new(Lexer) { |klass| klass.new("input").tokens }
tokens = worker.respond_to?(:value) ? worker.value : worker.take
```

This eagerly materializes transition rows and calls `Ractor.make_shareable` on
the compiled data and configuration. Each Ractor creates its own lexer and
input. Simple `emit` blocks, `emit:` rules, and `skip:` rules use generated
methods. Captured closures, runtime specifications, and EOF blocks are rejected
by `shareable!`; arbitrary user methods must also obey Ruby's Ractor rules.
`firstmatch` patterns that need the Unicode reference matcher are also rejected
before preparation, because its shared caches are not Ractor-safe. Use `table`,
`direct`, or `auto` for those patterns. Local variables that shadow action
methods such as `text`, `line`, or `lineno` keep their closure bindings and are
not converted to shareable method actions.
Preparation may use more memory than lazy packed tables. Call it before
starting workers; it does not make an existing lexer instance shareable.

## Static evaluation boundary

The generator accepts [rule files](cli.md#lex-style-rule-files) ending in
`.flexr`, `.l`, or `.lex`. It reads definitions, directives, patterns,
and actions without executing the Ruby section. The [Ruby DSL](dsl.md)
is available for lexers defined at runtime. A Ruby source file cannot
be passed to the generator.

Use a single Ruby expression or a method call for each action. Put longer
methods in the lexer class after the second `%%`. Loading the output runs
Ruby in the class body, and scanning input can run user actions. Only load
generated files from sources you trust.

## Source transformation

The generator inserts compiled tables and scanner methods into the lexer
class in the Ruby section. It uses the rule file's own source locations
to associate diagnostics with the original patterns and actions. Flexr
uses the public `Syntrix.parse` and `Syntrix.check` APIs in the optional
`syntrix` gem (0.1.1 or later) for legacy Ruby syntax, runtime isolation,
and locating a Ruby `__END__` marker.

The generated header records the following fields.

- source path;
- SHA-256 digest of the generated payload;
- artifact schema and runtime ABI versions;
- vendored Unicode version;
- effective backend;
- whether compilation used eval;
- whether the runtime is standalone; and
- the lexer capabilities.

Do not edit generated files by hand. Regenerate them when the specification,
generator, backend, table format, or Unicode snapshot changes.

Compiled payloads also record the artifact schema, compiler version, runtime
ABI, Unicode version, and lexer capabilities. Loading fails with `FLEXR-E020`
when those contracts are missing or incompatible. This prevents a stale
artifact from silently running against a runtime with different table or
Unicode semantics. When the runtime cannot provide a recorded capability, the
diagnostic names every missing capability, for example
`missing capabilities: captures, channels`. The capability check does not load
runtime modules that are still set to autoload. `flexr stats` lists the
capabilities of a specification, and the generated metadata lists the same
names. Standalone files do not run the capability check because their
embedded runtime is generated for the artifact.

Schema 3 payloads store rule metadata in columns, one array per field.
Optional fields are omitted when no rule uses them.

The same specification, options, and flexr version generate the same bytes
regardless of time zone or locale. `rake artifacts:reproducible` runs
`flexr generate` for each example in fresh processes with different settings,
for the default, `--table-format literal`, and `--standalone` outputs, and
compares the bytes. CI runs it on Linux, macOS, and Windows together with
`golden:verify`, which compares the default output of every operating system
with the same golden files.

Generation refuses to write through the input path, including aliases made with
symbolic or hard links. Outputs are written to a file in the destination directory,
synced, and atomically renamed. An unchanged output is left untouched so build
timestamps remain stable. The default output replaces the input extension
with `.rb` for Ruby or `.mjs` for JavaScript.

## Table formats

`--table-compression none|rows|full` controls row packing. `--table-format
packed|literal` controls whether transition tables are emitted as Base64, the
default, or as Ruby array literals. The `direct` backend has one flattened
transition table instead of row-packed arrays, and the format applies to it in
the same way.

A Base64 table hash has `encoding: :base64` and `bits: 16` or `bits: 32`.
Each array is a Base64 string of little-endian signed integers of that width.
The generator uses 16 bits when every value fits. A missing transition is
`-1`. Loading decodes each array once, and the loaded tables are equal to the
ones that the literal format produces.

Both formats load the same representation. Lexers whose tables have at most
16,384 transition cells build dense rows on their first scan. Larger tables
are scanned in their packed form, and their dense row view is populated only
when an inspection API requests a row. These settings affect artifact size and
loading cost, not matching semantics.

Standalone output embeds a runtime core, not the compiler or generator. The
regexp reference matcher and vendored Unicode tables are added only for a
`firstmatch` backend or trailing-context rules that can use that matcher.

The generator compiles trailing context after `/` into read-only DFA tables
stored with their rules. These tables use the selected compression and table
format, so scanning trailing context does not require the compiler at runtime.
Any errors found while compiling them are reported at the rule declaration
before an existing output file is replaced.
