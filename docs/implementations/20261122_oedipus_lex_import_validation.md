# oedipus_lex import validation

`Flexr::Importer::OedipusLex` resolves only declared regexp macros. It
translates skip actions and statically recognizable token pairs, validates
patterns against the first-match backend, and reports unsupported constructs
at their source positions. See the [migration guide](../how-to/migrate-from-oedipus-lex.md#supported-forms)
for the accepted subset.

On 2026-11-22, the parity trial matched 274 token pairs across six inputs
against oedipus_lex 2.6.3 in Flexr's runtime, generated, and standalone modes
on Ruby 3.4.9 and 4.0.9. The [ruby_parser 3.22.0 trial](../how-to/migrate-from-oedipus-lex.md#trial-against-ruby_parser)
exposed unsupported hooks, guards, and actions and produced no output.

On 2026-12-26, the importer gained states, lookahead, and `$`. Random
specifications with these forms gave the same tokens as oedipus_lex 2.6.3 on
about 84,000 inputs on Ruby 4.0.10. Inputs on which oedipus_lex loops forever were
skipped.

See [20261122_import_oedipus_firstmatch.md / Decision](../adr/20261122_import_oedipus_firstmatch.md#decision) for the compatibility decision.
