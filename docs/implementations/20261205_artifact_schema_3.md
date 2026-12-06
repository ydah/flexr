# Artifact schema 3 and runtime ABI 3

The format contract is in
[20261205_artifact_schema_3.md / Decision](../adr/20261205_artifact_schema_3.md#decision).
This record keeps the implementation choices and the measurements behind
them.

## Implementation

- `Generated::ARTIFACT_SCHEMA_VERSION` and `RUNTIME_ABI_VERSION` are 3.
  `Generator#generated_payload` records `Capabilities.derive` names in the
  artifact metadata and writes rule fields as columns. `Generated.install!`
  turns the columns back into rule hashes.
- `Generated::RuntimeCapabilities` lists the ABI 3 capability names and
  prepends a `validate_artifact!` step to `Flexr::Generated`. It probes only
  the recorded capabilities. Probes use `defined?` and `Module#autoload?`, so
  checking an artifact does not load a module that is still set to autoload.
  The generator no longer writes per-feature guards.
- Standalone runtimes do not embed `RuntimeCapabilities`. The standalone core
  that `spec/generator_safety_spec.rb` checks grew by 168 bytes, from 120,228
  to 120,396 bytes in a local measurement with a shorter temporary path, and
  stays under the 120,480-byte budget.
- `Codegen::TablePacker.encode` and `encode_direct` write Base64 tables with
  `bits: 16` when every value is between -1 and 32,767, and `bits: 32`
  otherwise. `Generated.decode_table` decodes both shapes. It turns `-1` into
  `nil` for row-packed tables and keeps `-1` in the direct `nxt` table, which
  the scanners compare with zero.
- The `direct` backend still emits only its flattened `nxt` table. No row
  table or packed table is emitted beside it in either format.
- `Codegen::Table#source` no longer takes a `packed:` argument. Tables with at
  most 16,384 cells build dense rows in both formats. Before this change a
  packed table always used per-byte packed lookups.

## Memory after loading

`ObjectSpace.memsize_of` on the loaded 600-keyword `direct` table (101,996
entries) was 816,008 bytes in the packed format, 8 bytes per entry. The
literal format's loaded Array reported 40 bytes because it shares the buffer
of the Array literal in the compiled file. Neither format keeps a second copy
of a table in the loaded DFA. After `GC.start`, no Base64 string longer than
512 bytes remained in the process.

## Compatibility checks

These ran on Ruby 3.4.13 (arm64-darwin25) with artifacts that the flexr 2.3.0
generator at `837c49b` and this change generated from the same specification.

| Artifact | Runtime | Result |
|---|---|---|
| Schema 2, normal | 2.3.0 | Tokens |
| Schema 2, normal | This change | `FLEXR-E020`, note `schema_version=2 (expected 3)` |
| Schema 3, normal | 2.3.0 | `FLEXR-E020`, note `schema_version=3 (expected 2)` |
| Schema 3, normal | This change | Tokens |
| Schema 2 or 3, standalone | Either, without `require "flexr"` | Tokens |

`spec/fixtures/schema2_artifact.rb` is the schema 2 artifact that the 2.3.0
generator wrote, and `spec/artifact_schema3_spec.rb` loads it. Loading any
standalone file that uses channels into a process that already loaded the gem
fails with `superclass mismatch for class ChannelToken`. The same failure
occurs with 2.3.0 artifacts and runtimes.

`--target-ruby 3.0` standalone output for the JSON and TOML examples ran on
Ruby 3.1.0 with the same tokens in both table formats.

## Reproducibility

`rake artifacts:reproducible` runs `flexr generate` for every verification
specification with `TZ=UTC LC_ALL=C` and with
`TZ=Asia/Tokyo LC_ALL=en_US.UTF-8`, for the default, `--table-format literal`,
and `--standalone` outputs. It printed the same 30 digests on Ruby 3.4.13 and
Ruby 4.0.10 on macOS. CI runs the task on Linux, macOS, and Windows, and
`golden:verify` compares the default output of each operating system with the
same golden files.

## Artifact size

Bytes that `Flexr::Generator#generate` returned for each verification
specification:

| Specification | Literal | Packed |
|---|---:|---:|
| `examples/calculator` | 14,169 | 14,067 |
| `examples/graphql` | 18,908 | 18,362 |
| `examples/json` (`direct`) | 25,020 | 22,223 |
| `examples/ruby_subset` | 18,193 | 17,469 |
| `examples/sql` | 70,821 | 47,962 |
| `examples/toml` | 19,861 | 18,691 |
| `examples/toy_lang` | 15,592 | 15,413 |
| `examples/with_lrama` | 13,084 | 13,081 |
| `examples/with_racc` | 13,079 | 13,076 |
| `lib/flexr/regexp/tokenizer.flexr.rb` | 17,372 | 17,212 |

With the 32-bit encoding that 2.3.0 used for `--table-format packed`, the SQL
and JSON artifacts of the cold-loading measurement below were 77,803 and
28,104 bytes, against 70,867 and 25,066 bytes in the literal format.

## Cold loading

The measurement generated each specification with four trees: flexr 2.3.0 at
`837c49b` (HEAD), this change, the slim runtime branch `1ae95a4` applied on
HEAD (slim), and this change applied on slim. HEAD and slim use the 2.3.0
default literal format. Each cell is the median of 21 fresh Ruby 3.4.13
processes on arm64-darwin25. Every round ran the variants of a specification
in a shuffled order. `require` is `require "flexr"`, `load` is `load` of the
artifact, `scan` is the first `tokens` call, and `process` is the time from
spawning Ruby to its exit. All variants of a specification returned the same
number of tokens. The 600-keyword specifications have 600 string rules and an
identifier rule.

| Specification | Tree | Format | Bytes | Files | require | load | scan | process |
|---|---|---|---:|---:|---:|---:|---:|---:|
| JSON (`direct`) | HEAD | literal | 25,966 | 76 | 23.54 | 0.92 | 0.07 | 61.76 |
| JSON (`direct`) | This change | packed | 22,290 | 77 | 24.07 | 0.80 | 0.07 | 63.54 |
| JSON (`direct`) | This change | literal | 25,066 | 77 | 24.03 | 0.91 | 0.07 | 64.52 |
| JSON (`direct`) | Slim | literal | 25,966 | 48 | 13.76 | 0.94 | 0.08 | 53.84 |
| JSON (`direct`) | Slim and this change | packed | 22,290 | 49 | 14.01 | 0.81 | 0.07 | 52.72 |
| SQL | HEAD | literal | 71,767 | 76 | 24.02 | 1.37 | 1.36 | 66.69 |
| SQL | This change | packed | 48,029 | 77 | 24.09 | 1.36 | 1.40 | 65.62 |
| SQL | This change | literal | 70,867 | 77 | 24.03 | 1.37 | 1.38 | 63.93 |
| SQL | Slim | literal | 71,767 | 48 | 13.92 | 1.39 | 1.37 | 54.23 |
| SQL | Slim and this change | packed | 48,029 | 49 | 14.06 | 1.35 | 1.36 | 55.07 |
| 600 keywords (`table`) | HEAD | literal | 540,034 | 76 | 24.23 | 20.84 | 2.59 | 91.00 |
| 600 keywords (`table`) | This change | packed | 335,273 | 77 | 23.89 | 19.29 | 3.30 | 89.81 |
| 600 keywords (`table`) | This change | literal | 486,607 | 77 | 24.30 | 19.54 | 3.26 | 91.15 |
| 600 keywords (`table`) | Slim | literal | 540,034 | 48 | 13.67 | 20.79 | 3.31 | 80.17 |
| 600 keywords (`table`) | Slim and this change | packed | 335,273 | 49 | 14.49 | 19.14 | 3.43 | 80.39 |
| 600 keywords (`direct`) | HEAD | literal | 555,332 | 76 | 23.97 | 23.26 | 1.95 | 95.48 |
| 600 keywords (`direct`) | This change | packed | 445,287 | 77 | 24.24 | 18.29 | 2.73 | 94.41 |
| 600 keywords (`direct`) | This change | literal | 501,905 | 77 | 24.44 | 21.98 | 2.64 | 95.51 |
| 600 keywords (`direct`) | Slim | literal | 555,332 | 48 | 13.85 | 23.42 | 2.69 | 86.44 |
| 600 keywords (`direct`) | Slim and this change | packed | 445,287 | 49 | 14.08 | 18.49 | 2.75 | 77.05 |

The TOML and Ruby subset examples loaded in 0.73 to 0.82 ms in every tree and
format.

- Packed loading was at most 0.02 ms slower than literal loading for the
  small examples and faster for the larger tables. The largest difference was
  the 600-keyword `direct` lexer, 21.98 ms literal and 18.29 ms packed.
- The slim runtime reduced `require "flexr"` by about 10 ms, from 76 to 48
  loaded flexr files. This change adds one file in both trees and did not
  change the `require` time beyond the run-to-run spread. The capability check
  took 0.008 to 0.021 ms per artifact.
- The process medians varied by several milliseconds between rounds, more
  than the load differences of the small examples.
- The first scan of the 600-keyword lexers was about 0.7 ms slower in every
  tree except HEAD, including the slim tree with 2.3.0 artifacts. In separate
  runs, one minor GC ran during that scan in those trees and none ran in HEAD.
  The total GC time of a process was not measured.

A separate run split one load of each large artifact into compiling the file
and evaluating it, median of five processes:

| Artifact | Compile | Evaluate | Table decoding |
|---|---:|---:|---:|
| SQL, literal | 1.23 | 0.15 | 0 |
| SQL, packed | 0.73 | 0.62 | 0.46 |
| 600 keywords (`table`), literal | 15.65 | 3.69 | 0 |
| 600 keywords (`table`), packed | 12.94 | 6.14 | 2.48 |
| 600 keywords (`direct`), literal | 18.28 | 3.84 | 0 |
| 600 keywords (`direct`), packed | 13.12 | 5.06 | 1.37 |

Base64 shortens compilation more than decoding costs. Turning `-1` into `nil`
with `Array#map` was about 60 percent of row-packed decoding. Decoding keeps
that step so that both formats load equal arrays. In the packed 600-keyword
`direct` artifact, the Base64 table compiled in 1.49 ms on its own, the accept
table in 1.42 ms, and the rule columns in 1.01 ms. The rest of its compile
time is outside the payload literal.

## Verification

```sh
bundle exec rspec spec/artifact_schema3_spec.rb spec/table_packer_spec.rb spec/flexr_spec.rb spec/generator_safety_spec.rb
bundle exec rake artifacts:reproducible golden:verify direct:verify
```

`spec/artifact_schema3_spec.rb` covers the metadata, a runtime without the
channel and capture modules, an unknown capability, the 2.3.0 artifact, a
capability check that leaves an autoload pending, every derivable capability,
packed row and direct tables, columns, and environment-independent output.
`spec/table_packer_spec.rb` round-trips 16-bit, 32-bit, and direct tables.
