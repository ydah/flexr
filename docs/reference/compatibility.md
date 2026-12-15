# Compatibility

## Ruby and dependencies

| Surface | Requirement |
|---|---|
| Runtime gem | Ruby 3.4+ |
| Generator | Ruby 3.4+ with the flexr gem |
| Standalone runtime | Compatible Ruby plus the generated file |
| Optional acceleration | Ruby `strscan` when available; regexp fallback remains valid |

The generator reads Flexr rule files directly. Install `syntrix` 0.1.1 or later for
`--target-ruby`, `--isolate-runtime`, or a Ruby section containing a line
that reads `__END__`. Generated scanners run without Syntrix.
Alternate Ruby implementations must implement Ruby 3.4 before using this
major version. The former JRuby and TruffleRuby jobs targeting older language
versions are removed; this does not claim those engines have been verified.

## Matching and encoding

UTF-8 and binary are the supported specification encodings. The automaton is
byte-oriented, but UTF-8 boundaries and Unicode properties are validated using
the vendored data snapshot. Invalid UTF-8 is not silently repaired.

## Unicode snapshot

The current Unicode Character Database snapshot is 17.0.0. It supplies Unicode
properties, POSIX behavior where applicable, Unicode shorthand behavior under
`option :unicode`, and case folding. Updating the snapshot can change generated
output and is therefore a minor-version compatibility change. Run
`bundle exec rake unicode:verify` and regenerate golden artifacts after an
update.

## Generated files and SemVer

Runtime and generated-file compatibility is preserved within a major version
unless a migration is explicitly documented. Generated artifacts include a
payload digest and Unicode version so stale or cross-version output can be
detected. Do not assume that internal table layouts are stable.
The generator writes artifact schema 3 for runtime ABI 3. The runtime rejects
artifacts with other schema or ABI versions with `FLEXR-E020` and a note such
as `schema_version=2 (expected 3)`, so regenerate schema 2 artifacts from
their specifications. A schema 2 runtime rejects schema 3 artifacts in the
same way.

Schema 3 artifacts record the capabilities they need. When the runtime cannot
provide one, it rejects the artifact with `FLEXR-E020` and names every
missing capability, for example `missing capabilities: captures, channels`.
The check covers capability names that the runtime does not know.

When upgrading to Unicode 17.0.0, regenerate non-standalone lexers built
with the prior snapshot.

All four backends are stable. `table`, `direct`, and `auto` use longest-match
selection; `firstmatch` follows rule and regexp alternative order. It does not
share the longest-match promise and must be selected explicitly.
