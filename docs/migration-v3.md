# Migrating to flexr 3.0

This guide covers the upgrade from flexr 2.x to 3.0. Flexr 2.x keeps its
artifact format and runtime behavior. It provides a static check and opt-in
deprecation warnings so that you can prepare a lexer before you upgrade.

Run the checks on the 2.x release you use today:

```sh
flexr check lexer.flexr.rb --target 3.0
flexr check lexer.flexr.rb --target 3.0 --format json
RUBYOPT=-W:deprecated ruby application.rb
```

`--target 3.0` reports `FLEXR-I006` with the artifact requirements and
`FLEXR-W026` for each removed option. It reports migration diagnostics even
when ordinary compiler warnings are disabled with `--warn none`.
`--warn-as-error` fails on migration warnings. The mode uses the static reader
and cannot be combined with `--eval`. It does not execute the specification or
scan consumer files, dependencies, or metaprogramming. A clean result does not
prove that the application is ready. On 3.0, `--target 3.0` reports only
`FLEXR-I006`, because a removed option fails while the specification is read.

## Generated artifacts

Flexr 3.0 uses artifact schema 3 and runtime ABI 3. Regenerate every generated
lexer after upgrading, including standalone lexers, which bundle their runtime.
A 3.0 runtime rejects a schema 2 artifact with `FLEXR-E020`, and a 2.x runtime
rejects a schema 3 artifact the same way. Do not edit artifact metadata by hand
to bypass the check.

Schema 3 records the lexer capabilities in the payload, such as `channels`,
`captures`, or `lookbehind`. When a runtime cannot provide a capability that
an artifact requires, `FLEXR-E020` names the missing capabilities instead of
the first missing feature only. `flexr stats` lists the capabilities that a
specification uses.

Generated DFA tables use the packed Base64 format by default. Pass
`--table-format literal` to keep Ruby array literals, for example when you
review table changes in a diff. Both formats select the same tokens.

Generated files are reproducible: the same specification and options produce
the same bytes on Linux, macOS, and Windows. Commit generated lexers with the
line endings the generator writes.

## Removed options

`option :experimental` is no longer accepted. It has had no effect since
`firstmatch` became stable in 2.x. Delete it from the `option` call:

```ruby
# Before
option :unicode, :experimental

# After upgrading to v3
option :unicode
```

With deprecation warnings enabled, 2.x reports each `option :experimental`
call at its source location. Flexr 3.0 raises `ArgumentError` with a pointer to
this guide.

## Internal interfaces

`Flexr::Generated.install!` and `install_compiled!` accept only schema 3
payloads, which store rule metadata in columns. These helpers are internal.
Code that builds payloads by hand must call the generator instead.
