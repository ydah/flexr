# ADR: Run portable Playground examples as prebuilt JavaScript modules

- Status: Proposed
- Decision date: 2026-12-05
- Related: [ECMAScript lexer target](20261205_generate_ecmascript_lexer_modules.md)

## Context

The Playground's editable Ruby modes download a WebAssembly VM and load flexr
before the first scan. The repository's JSON, TOML, GraphQL, and SQL examples
can run as generated ECMAScript modules. A release can change their lexer
behavior, so mixing the development generator with example sources from the
published release could produce misleading demonstrations.

## Decision

Build one module for each example and use the same source in the manifest and
in the generator. A public build uses the generator and examples from the
selected release tag. Older tags keep the Ruby modes. Load the selected module
when scanning. Enable JavaScript execution only while the editor matches a
packaged specification, and let users change the input freely.

## Alternatives considered

Generating modules in the browser on demand would accommodate edited
specifications. It would still require the Ruby VM and generator before the
first scan.

## Consequences

The client can scan portable examples without downloading Ruby. The release
build needs Ruby to produce the modules. The existing Ruby modes handle source
edits, compiler diagnostics, match decisions, and DFA diagrams.
