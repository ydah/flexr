# Verify and regenerate the vendored Unicode snapshot

The decision in [20260810_vendored_unicode_contract.md / Decision](../adr/20260810_vendored_unicode_contract.md#decision)
defines which Unicode data flexr uses. `tools/gen_unicode_tables.rb`
regenerates the source tables from an explicitly supplied Unicode Character
Database directory.

Run `ruby tools/gen_unicode_automata.rb` after refreshing the source tables.
It builds UTF-8 property automata from the vendored ranges and case folds.
`rake unicode:verify` checks that the automata regenerate byte for byte, and
that the snapshot version and range invariants hold. Its UTF-8 checks cover
all scalar singletons and 100,000 deterministic random ranges. Regenerate
the golden artifacts when updating the snapshot.

Run `ruby tools/gen_grapheme_automaton.rb UCD_DIRECTORY` with the same snapshot
to regenerate the grapheme automaton. It uses Grapheme_Cluster_Break,
Indic_Conjunct_Break, and Extended_Pictographic to produce both byte transitions
and the regexp used for ordered capture matching. The grapheme specs exercise
the official Unicode grapheme break corpus over one-byte input chunks. Refresh
the versioned `spec/fixtures/grapheme_break_test_*.txt` and its reference in the
spec when changing the snapshot version.

## Unicode 17.0.0 refresh

The refresh used the official versioned UCD archive. Its SHA-256 is
`2066d1909b2ea93916ce092da1c0ee4808ea3ef8407c94b4f14f5b7eb263d28e`.
[Unicode 17.0.0 UCD archive](https://www.unicode.org/Public/17.0.0/ucd/UCD.zip)

Unicode 16 extended `Grapheme_Cluster_Break=V` to Kirat Rai vowel signs.
The existing grapheme generator already applies GB6 through GB8 to that
property value, so regenerating the table picked up the new characters.
[UAX #29 revision 45](https://www.unicode.org/reports/tr29/tr29-45.html#Modifications)

Unicode 17 extended `Word_Break=ALetter` to U+00B8 for Saanich. Flexr's
regexp `\b` uses word-character membership, so it follows the regenerated
word-character table. [UAX #29 revision 47](https://www.unicode.org/reports/tr29/tr29-47.html#Modifications)

`rake unicode:verify` checks representative regexp results against Ruby when
the Ruby build reports Unicode 17.0.0. The grapheme spec compares Ruby
`\X` to all 766 official cases under the same condition. Ruby 3.4 builds
still exercise the vendored data against the official expected results.

Set `Flexr::Unicode::VERSION` to the new snapshot. Set the committed
tokenizer's Unicode header and embedded Unicode version to the same value
so the generator can load it during bootstrapping. Then regenerate the
tables, tokenizer, test fixture, and golden sources.

```sh
ruby tools/gen_unicode_tables.rb UCD_DIRECTORY lib/flexr/unicode/data
ruby tools/gen_unicode_automata.rb
ruby tools/gen_grapheme_automaton.rb UCD_DIRECTORY
ruby -Ilib exe/flexr generate lib/flexr/regexp/tokenizer.flexr.rb -o lib/flexr/regexp/tokenizer.rb
ruby -Ilib exe/flexr generate spec/fixtures/generated.flexr.rb -o spec/fixtures/generated.rb
bundle exec rake golden:update
```
