# Migrating to flexr 3.0

Remove `:experimental` from your specifications before upgrading from 2.x.
After installing flexr 3.0, run its static migration check:

```sh
flexr check lexer.flexr.rb --target 3.0
flexr check lexer.flexr.rb --target 3.0 --format json
```

The check reports the artifact requirements with `FLEXR-I006`. It reads the
specification without executing it and rejects removed options. Regenerate
the lexers your application loads and test them with the new runtime.

## Generated artifacts

Flexr 3.0 uses artifact schema 3 and runtime ABI 3. Regenerate gem-backed
lexers when upgrading. Existing standalone lexers bundle their own runtime.
Regenerate them to pick up 3.0 behavior.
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

## Internal interfaces

`Flexr::Generated.install!` and `install_compiled!` accept only schema 3
payloads, which store rule metadata in columns. These helpers are internal.
Code that builds payloads by hand must call the generator instead.
