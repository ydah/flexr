# Performance log

## DFA stretch experiments (2026-11-22)

Run `ruby benchmark/dfa_stretch.rb` to reproduce the results below. The probe
walks compiled flexr DFA rows and checks them against lexer and recognizer
results. It uses fixed ASCII fixtures and adds no scanner options or backends.
Ruby 4.0.9 and 3.4.9 produced the same results on arm64-darwin25.

### Shortest match

For `aaa!`, the earliest accept is `SINGLE` at byte 1. The latest is `RUN`
at byte 3, and the lexer emits `[:RUN, "aaa"]`. A separate grammar declaring
`/a+/` before `"a"` also has an accept at byte 1, but flexr's `firstmatch`
backend takes Ruby's `"aaa"` match for `/a+/`. OCamllex describes `shortest`
as choosing the shortest matching prefix.
[OCaml 5.4 reference manual, section 17.2.3](https://ocaml.org/manual/5.4/ocaml-5.4-refman.pdf)

An early exit from the DFA can select the shortest eligible prefix when the
body length is the ranking length. Trailing context makes that distinction
observable. On `abcd`, `"a"` followed by `"bcd"` ends its body at byte 1 and its
context at byte 4. The competing `"ab"` ends at byte 2. The current recognizer
chooses `"a"` because its full match is longer. The
[per-state shortest policy](adr/20261124_select_shortest_eligible_body_by_state.md#decision)
compares the body lengths 1 and 2. The trailer still has to accept.

### REJECT

The compiled history for `aaa!`, in retry order, is `RUN@3`, `PAIR@2`,
`RUN@2`, `SINGLE@1`, `RUN@1`. `PAIR` has higher priority than `RUN` at byte 2.
This history includes both the lower-ranked rule at the same endpoint and the
same rule at shorter endpoints. Keeping just the losing rules at the winning
byte or a single match per rule would discard candidates. Recording every
acceptance took 2, 10, 66, and 1,026 entries for 1, 8, 64, and 1,024 `a` bytes.
Flex describes `yyreject()` as continuing directly to the next-ranked choice
after the effects of the preceding action have occurred.
[Flex manual, Actions](https://westes.github.io/flex/manual/Actions.html)

In the probe, the first action appends `[:run, "aaa"]` to an array and switches
the scanner to `:inside` at byte 3. Checkpoint restoration returns the scanner
to `:initial` at byte 0. The parser filter selects `[:PAIR, "aa"]` on the next
call, and the array still holds the original entry. The filter lets a parser
choose token kinds before any action runs, so it cannot select a shorter
`RUN` after `RUN`'s action. A REJECT API would need an explicit action contract
for emissions, state transitions, input changes, and effects already visible
to callers. It would also need bounded retry work and streaming retention.
The probe leaves REJECT at the feasibility stage until that contract exists.

### Tagged captures

`/(?<head>a|aa)(?<tail>a+)/` and `/(?<head>aa|a)(?<tail>a+)/` compile to identical
three-state DFAs. The probe checks every state/byte transition and acceptance.
For `aaa!`, both recognize a three-byte body with the same rule and pattern
indices. Ruby replay gives `head = "a", tail = "aa"` for the first and
`head = "aa", tail = "a"` for the second. The respective boundaries are
`[0, 1), [1, 3)` and `[0, 2), [2, 3)`.

The bounded model runs two compiled lanes, `/aa+/` and `/aaa+/`, in one pass.
It retains the two active states and the split/end offsets of the last accept.
The alternative order selects the split if both lanes accept. The model agreed
with recognition and capture replay on 126 matching cases and six cases with
no match. It handles this fixed-width-head example. A general TDFA needs tag
updates and a way to distinguish and choose competing subgroup paths. re2c
provides separate leftmost-greedy and POSIX policies.
[re2c manual, Submatch extraction](https://re2c.org/manual/manual_c.html#submatch-extraction)

Keep lazy replay as described in the [capture replay implementation record](implementations/20261122_replay_named_regexp_captures.md).
Before replacing it, compare subgroup values and byte ranges against Ruby for
ambiguous alternatives, empty and optional groups, repetitions, and Unicode.
Then check trailing context, streaming, delegation, and generated artifacts.
Measure state growth, code size, and capture throughput under the supported
Ruby engines. This small model establishes how to preserve the split in one
case. Throughput remains an open question for a general TDFA.

## State-specific dispatch experiment (2026-11-20)

`benchmark/state_dispatch.rb` compares generated table dispatch, the existing
flattened direct representation, and per-state Ruby `case` branches. It checks
token equality before timing. The transition test compares every state/byte pair.
It is a development experiment and does not add a public backend.

```sh
bundle exec ruby benchmark/state_dispatch.rb --iterations 5
RUBYOPT=--yjit bundle exec ruby benchmark/state_dispatch.rb --iterations 5
RUBYOPT=--zjit bundle exec ruby benchmark/state_dispatch.rb --iterations 5
```

Measured on Ruby 4.0.9, arm64-darwin25, built-in 140,000-byte JSON input:

| Engine | Table MB/s | Direct MB/s | State cases MB/s |
|---|---:|---:|---:|
| Interpreter | 1.170 | 1.729 | 1.709 |
| YJIT | 1.922 | 2.796 | 2.768 |
| ZJIT | 0.458 | 0.425 | 0.483 |

These short local samples are not release qualification or confidence intervals.
State cases do not improve on the existing direct representation in the
interpreter or YJIT samples, and ZJIT needs longer warm-up investigation.
Keep the existing direct backend and `auto` selection until repeatable gains
justify adding and maintaining another backend. No regression baseline changes
are warranted by this experiment.
## Lrama standalone recognizer experiment (2026-11-20)

At flexr revision `80b5d13`, `benchmark/lrama_lexer.rb` built a standalone
grammar-token recognizer and adapted Lrama's lexer to use it for normal
grammar tokens. It retained Lrama's trivia, C-code scanning, identifier
lookahead, token classes, locations, and parser. The adapter deliberately uses private scanner positions; this
is an experiment, not a supported Lrama integration or a production replacement.

```sh
git clone https://github.com/ruby/lrama.git /tmp/lrama
git -C /tmp/lrama checkout 22de9d99f6402290a637627f3516a1a2db6c9aab
bundle exec ruby benchmark/lrama_lexer.rb /tmp/lrama
```

The pinned upstream revision's 78 grammar fixtures produced identical token
kinds, values, locations, and parser errors: 77 parsed successfully, and 3,767
tokens were compared. Both paths include the same parser and event collection.
On Ruby 4.0.9, arm64-darwin25, three corpus passes took 0.0434 seconds with
Lrama's scanner and 11.9124 seconds with the standalone recognizer adapter.
These short local timings are illustrative, not a statistical benchmark.

The standalone experiment stopped at local benchmarking. The embedded
recognizer experiment below revisits the adapter overhead.

## Lrama embedded recognizer experiment (2026-11-22)

The benchmark uses Flexr's `Recognizer#match` with the original grammar text
and the current byte offset. The embedded lexer recognizes symbols, integers,
and identifiers. The pinned Lrama scanner checks `%{`, `%}`, and `%%` before
directives. Integers and identifiers start with different bytes from the
other token kinds. Lrama handles quoted tokens, tags, directives, trivia,
identifier lookahead, and C declarations. The subclass reads Lrama's
scanner and advances it through `StringScanner#pos=`.

On Lrama revision `22de9d99f6402290a637627f3516a1a2db6c9aab`, the complete
token classes, kinds, values, source locations, and parser errors matched
across 78 fixtures. Both lexers successfully parsed 77 fixtures. Flexr
recognized 2,618 of 3,767 tokens (69.5 percent), including 1,539 symbols,
1,067 identifiers, and 12 integers.

Each measurement uses Ruby 4.0.9 on arm64-darwin25 and the same 78 inputs.
The harness checks token parity before timing, then runs three warmup and
30 measured passes per lexer. It uses the same Lrama parser in both modes
and swaps the lexer class outside the timed passes. The table reports
medians from three processes per engine, with the ratio calculated per sample.

| Engine | Native seconds | Embedded seconds | Embedded / native runtime |
|---|---:|---:|---:|
| Interpreter | 0.3712 | 0.4425 | 1.195x |
| YJIT | 0.2872 | 0.2949 | 1.026x |
| ZJIT | 0.3750 | 0.3870 | 1.047x |

All nine samples met the 2.0x target for complete parser passes.
Use the same pinned Lrama checkout as in the previous experiment.

```sh
for engine in --disable=yjit,zjit --yjit --zjit; do
  bundle exec ruby "$engine" -Ilib -r ./benchmark/lrama_lexer \
    -e 'Flexr::Benchmarking::LramaLexer.run(ARGV.fetch(0), iterations: 30)' /tmp/lrama
done
```

## Lexer throughput benchmarks

The benchmark harness reports bytes/s, tokens/s, and allocations per token.
Numbers are intentionally recorded only after running the harness on the
target Ruby and hardware; no unmeasured figures are presented as guarantees.

Run:

```sh
ruby -Ilib benchmark/run.rb
```

For independent Ruby interpreter, YJIT, and ZJIT processes, run
`bundle exec rake bench:matrix`. The JSON report checks that each engine is
actually enabled and marks unavailable builds explicitly. It does not replace
the baseline with a different engine's measurements. Use
`ruby benchmark/matrix.rb --input-file PATH --iterations 3` for a custom input.

### Fixed workload matrix

Use `--workloads` to run the same corpus bytes as frozen and mutable strings
for JSON, TOML, GraphQL, SQL, and the Ruby subset. Each result records the
specification and input hashes, the input mode, and the measured Ruby engine.
Before reporting a cell, the harness compares complete tokens from runtime,
generated, and standalone scanners. The standalone check runs in a separate
Ruby process. Parity checks run outside the timed scans.

```sh
ruby -Ilib benchmark/matrix.rb --workloads --iterations 10
FLEXR_BENCHMARK_CHECK_MATRIX=1 ruby -Ilib benchmark/matrix.rb --workloads --iterations 10
```

The gate takes the median of three generated/runtime samples for every cell.
A ratio below `1.0` or an unavailable engine fails the check and identifies
its workload, input mode, and engine in the JSON report. Run this gate on
the reference machine. For a single custom input, pass `--input-mode frozen`
or `--input-mode mutable` to select the String mode explicitly.

### Scan phase profiling

`bundle exec rake bench:profile` provides an optional TracePoint profile without
an extra gem. It excludes class loading and compilation after a warm-up run and
reports non-overlapping time in scanning, actions, token handling, locations,
and other work for runtime and generated modes. Scanning includes the DFA byte
loop and matcher overhead; token handling includes `next_token`, `emit`, and
text materialization; locations include position updates and lazy location
construction. These are instrumented costs: TracePoint adds substantial
overhead and changes JIT behavior, so do not compare these times with normal
throughput. Use `ruby benchmark/profile.rb --input-file PATH --iterations 1`
to profile a custom input. `FLEXR_BENCHMARK_ITERATIONS` controls either rake task.

The JSON result includes `mb_per_s`, `tokens_per_s`, and cumulative Ruby
`allocations_per_token` for runtime, generated, and handwritten modes. JSON
also records each Flexr mode as a ratio against the handwritten baseline.
The large deterministic corpus can be materialized when needed:

```sh
ruby benchmark/corpora/generate_json.rb > benchmark/corpora/json_10mb.json
ruby -Ilib benchmark/run.rb --spec examples/json/lexer.flexr.rb \
  --input-file benchmark/corpora/json_10mb.json
```

## 2026-08-10

On the local Ruby 4.0.0 environment, the default 140,000-byte JSON input and
three measured iterations produced the following sample. These are recorded
observations, not cross-machine guarantees.

| mode | MB/s | tokens/s | allocations/token | handwritten ratio |
|---|---:|---:|---:|---:|
| runtime | 1.671 | 596,789 | 5.201 | 0.194x |
| generated | 1.604 | 572,954 | 4.201 | 0.187x |
| handwritten | 8.597 | 3,070,499 | 3.4 | 1.000x |

This sample is above the v1.0 measured regression floor of 0.18x, but below the
0.7x handwritten stretch target. The measured ratios are recorded explicitly
rather than presented as a claim that the stretch target has been reached.
Runtime is 1.042x generated in this sample, above the 0.2x runtime-mode risk
threshold. The [measured performance floor record](implementations/20260810_measured_performance_floor.md) explains the target revision.

### Byte/token cost estimate

The same 10 MB JSON corpus was measured with compact records and with 100
padding spaces after each numeric value. The compact sample had 3,448,271
tokens; the padded sample had 775,191 tokens. Solving
`elapsed = c_byte * bytes + c_token * tokens` from the two measurements gives
the following local estimates (one iteration, `backend :direct`):

| mode | c_byte | c_token |
|---|---:|---:|
| runtime | 619 ns/byte | 1.090 us/token |
| generated | 611 ns/byte | 0.983 us/token |

The padded corpus can be reproduced with
`FLEXR_JSON_PADDING_BYTES=100 ruby benchmark/corpora/generate_json.rb`.

## 2026-08-12

After adding bounded scanning and the compiler/generated-runtime
optimizations, the same Ruby 4.0.0 host produced this three-iteration sample:

| mode | MB/s | tokens/s | allocations/token | handwritten ratio |
|---|---:|---:|---:|---:|
| runtime | 1.603 | 572,508 | 5.2 | 0.203x |
| generated | 1.607 | 573,857 | 5.21 | 0.203x |
| handwritten | 7.902 | 2,822,254 | 3.4 | 1.000x |

Both the portable baseline comparison and the ordinary 0.18x performance
floor pass in this sample. `auto` acceleration now stops trying a region after
repeated short runs, while explicit `strscan` and `regexp` modes remain fixed
choices for workloads that have measured long runs.

## 2026-11-20

On Ruby 4.0.9 (`3e93b23afc`, arm64-darwin25), revision `0391a6e`, the default
140,000-byte JSON input produced 50,000 tokens. `ruby benchmark/matrix.rb
--iterations 3` warmed each mode for three iterations, then measured three
iterations in a separate process per engine. All three engines were available.
This is one local sample from a development session, not an isolated performance
qualification or a reason to raise the regression baseline.

| Engine | Mode | MB/s | allocations/token | handwritten ratio |
|---|---|---:|---:|---:|
| Interpreter | runtime | 1.700 | 5.200 | 0.204x |
| Interpreter | generated | 1.668 | 5.210 | 0.200x |
| Interpreter | handwritten | 8.343 | 3.400 | 1.000x |
| YJIT | runtime | 4.789 | 5.200 | 0.464x |
| YJIT | generated | 2.894 | 5.210 | 0.281x |
| YJIT | handwritten | 10.316 | 3.400 | 1.000x |
| ZJIT | runtime | 1.958 | 5.200 | 0.203x |
| ZJIT | generated | 0.414 | 5.210 | 0.043x |
| ZJIT | handwritten | 9.639 | 3.400 | 1.000x |

The input SHA-256 is
`f15489cc8fa286cd365fb167b3f99d3d216dc90c0de6279fe9f36c8d2215d7a7`.
ZJIT's generated result is slow in this short run; it needs investigation with
longer warm-up before drawing conclusions about steady-state performance.

A separate `ruby benchmark/profile.rb --iterations 1` run reported the
following instrumented times:

| Mode | Scanning | Actions | Token handling | Locations | Other |
|---|---:|---:|---:|---:|---:|
| runtime | 2.495 s | 0.470 s | 1.479 s | 0.132 s | 0.002 s |
| generated | 2.669 s | 0.459 s | 1.466 s | 0.132 s | 0.001 s |

Scanning is the largest category in this instrumented sample, followed by token
handling. These categories identify work to investigate; they do not establish
uninstrumented phase percentages or prove a particular optimization will help.
## 2026-11-20: whole-token acceleration

Ruby 4.0.9 on arm64-darwin-25, the default 140,000-byte JSON corpus, 50,000
emitted tokens, and five warmup plus five measured iterations produced these
sequential local samples. The control checkout was `0391a6e`. The explicit
StringScanner variant adds only `accel :strscan` to the JSON specification.

| accelerator | engine | runtime MB/s before → after | generated MB/s before → after | allocations/token after, runtime / generated |
|---|---|---:|---:|---:|
| auto | interpreter | 1.739 → 1.856 | 1.645 → 1.815 | 4.200 / 4.210 |
| auto | YJIT | 4.967 → 5.210 | 2.977 → 3.184 | 4.200 / 4.210 |
| auto | ZJIT | 1.301 → 2.119 | 0.373 → 0.441 | 4.200 / 4.210 |
| strscan | interpreter | 1.767 → 1.973 | 0.785 → 1.090 | 4.200 / 4.610 |
| strscan | YJIT | 4.983 → 5.182 | 1.224 → 1.633 | 4.200 / 4.610 |
| strscan | ZJIT | 2.029 → 1.838 | 0.875 → 0.791 | 4.200 / 4.610 |

The default mode's change removes temporary ranges when extracting text and
location spans. Its allocations fell from 5.200 / 5.210. Explicit StringScanner
mode also uses proven whole-token scans; its generated allocations fell from
6.210 to 4.610. This does not meet the 4.0 or 3.4 allocation targets. Whole-token
scanning remains explicit because the ZJIT sample regressed; these samples do
not establish a universal speedup or a release performance qualification.

Reproduce the default sample with:

```sh
ruby -Ilib benchmark/run.rb --iterations 5 --json
ruby --yjit -Ilib benchmark/run.rb --iterations 5 --json
ruby --zjit -Ilib benchmark/run.rb --iterations 5 --json
```

To measure explicit StringScanner mode without changing the maintained example:

```sh
mkdir -p tmp/whole-token/examples/json
ruby -e 'source = File.read("examples/json/lexer.flexr.rb"); File.write("tmp/whole-token/examples/json/lexer.flexr.rb", source.sub("backend :direct", "backend :direct\n    accel :strscan"))'
ruby -Ilib benchmark/run.rb --spec tmp/whole-token/examples/json/lexer.flexr.rb --iterations 5 --json
```

Repeat the last command with `--yjit` or `--zjit` immediately after `ruby`.

### JSON punctuation with `emit:`

Replacing the JSON example's six punctuation action blocks with the existing
`emit:` option preserved token types and values across runtime, generated,
standalone, String, and one-byte IO input, including Unicode and escaped quotes.
The same Ruby 4.0.9 host, default corpus, and five warmup plus five measured
iterations produced this interpreter sample after the range-allocation change:

| mode | MB/s before → after | allocations/token before → after | handwritten ratio before → after |
|---|---:|---:|---:|
| runtime | 1.863 → 1.928 | 4.200 → 3.600 | 0.221x → 0.249x |
| generated | 1.794 → 1.963 | 4.210 → 3.610 | 0.213x → 0.254x |

The 4.0 allocations/token target is met for this JSON example; 3.4 and the 0.35x
throughput target remain unmet. This sample does not establish results for
other lexers or JIT engines. Conversion actions for strings, numbers, booleans,
and null remain blocks.

The JSON golden digest and regression baseline's source fingerprint were
updated for the equivalent shorthand specification. Input identity, captured
baseline metrics, ratio thresholds, and the 0.18x performance floor were kept.
Use the default benchmark commands above to reproduce the new example.


## 2026-11-21: combined v2 readiness sample

The integration checkout at `f9c629c` combines the v2 Data records and generated
method actions with whole-token scanning support and the JSON `emit:` shorthand.
Ruby 4.0.9 on arm64-darwin-25, without a JIT, processed the default 140,000-byte
JSON corpus with 50,000 emitted tokens. Five warmup and five measured iterations
ran after the test and browser checks finished.

| mode | MB/s | allocations/token | throughput relative to handwritten |
|---|---:|---:|---:|
| runtime | 1.906 | 3.600 | 0.235x |
| generated | 1.933 | 3.210 | 0.238x |
| handwritten | 8.118 | 3.400 | 1.000x |

Both flexr modes meet the 4.0 allocations/token target for this corpus. The
3.4 target is met by generated mode; runtime remains above it. Neither mode
meets the 0.35x handwritten throughput target. This local readiness sample is
not a release performance qualification and does not establish results for
other lexers or JIT engines.

`rake bench:regression` also passed with the existing baseline metrics, identity,
ratio thresholds, and 0.18x floor unchanged. Reproduce the five-iteration sample
with `ruby -Ilib benchmark/run.rb --iterations 5 --json`.

## 2026-11-22: generated frozen-input scan

The generated simple scanner now follows the runtime's DFA path for frozen
strings with the default `accel :auto` and no active scan guards. It reads
the region cache and token-limit parameters only when it needs the fallback
path. A warmed diagnostic run on `0d1cc81` reported 8,748,740 megamorphic
instance-variable reads and 1,699,605 writes across five generated scans of
the JSON corpus with YJIT statistics enabled. Both counters reached zero
when the acceleration cache fields were initialized up front in an
experiment. The DFA path avoids those lazy cache writes on eligible input.

The comparison below uses Ruby 4.0.9 on arm64-darwin25 and the default
140,000-byte JSON input with 50,000 emitted tokens. Baseline `0d1cc81` and
the updated scanner were run in alternating order. Each result is the median
of three runs with ten warmup and ten timed iterations per engine. Ratios
are calculated per run before taking the median.

| Engine | Generated MB/s before → after | Generated / runtime before → after | Generated / handwritten before → after |
|---|---:|---:|---:|
| Interpreter | 1.874 → 1.964 | 0.992x → 1.036x | 0.223x → 0.234x |
| YJIT | 3.635 → 5.633 | 0.606x → 0.958x | 0.388x → 0.519x |
| ZJIT | 0.431 → 2.080 | 0.200x → 0.972x | 0.043x → 0.202x |

YJIT generated throughput reaches the 0.50x handwritten target in this sample.
Both JITs remain below the 1.0x generated/runtime target. Runtime allocations
stay at 3.600 per token, and generated allocations move from 3.210 to 3.200.
A separate check compared the full runtime, generated, and standalone token
sequences for frozen JSON, TOML, GraphQL, SQL, and Ruby subset inputs in all
three engines.

Run the reference JSON matrix with:

```sh
ruby -Ilib benchmark/matrix.rb --iterations 10
```

The other lexer samples use one run with five warmup and five timed
iterations per engine on the same machine. The values are generated/runtime
throughput ratios. TOML, GraphQL, and SQL use the frozen built-in inputs.
Ruby subset uses the mutable string loaded by `--input-file`.

| Lexer | Interpreter before → after | YJIT before → after | ZJIT before → after |
|---|---:|---:|---:|
| TOML | 0.631x → 0.647x | 0.291x → 0.424x | 0.188x → 0.626x |
| GraphQL | 0.725x → 0.722x | 0.319x → 0.496x | 0.388x → 0.683x |
| SQL | 0.643x → 0.681x | 0.350x → 0.467x | 0.409x → 0.664x |
| Ruby subset | 0.845x → 0.849x | 0.419x → 0.404x | 0.244x → 0.243x |

Run these workloads with:

```sh
for lexer in toml graphql sql; do
  ruby -Ilib benchmark/matrix.rb --spec "examples/$lexer/lexer.flexr.rb" --iterations 5
done
ruby -e 'STDOUT.write(%q(class Foo "ok" end ) * 10_000)' > /tmp/flexr-ruby-subset-input.txt
ruby -Ilib benchmark/matrix.rb --spec examples/ruby_subset/lexer.flexr.rb \
  --input-file /tmp/flexr-ruby-subset-input.txt --iterations 5
```

## 2026-11-22: packed lookup and token-loop allocations

The packed transition lookup and `next_token` use condition-controlled loops,
avoiding the block allocation on each packed lookup or token call. The token
loop still returns the result of an exhausted action enumerator. Packed rows
remain lazy. A warmed check exercises inherited transitions and confirms that
reading them leaves the dense rows unmaterialized. The generated direct fast
path keeps its negative transition sentinel as an integer until the scan
loop exits.

The JSON comparison uses Ruby 4.0.9 on arm64-darwin25 and the same 140,000-byte,
50,000-token input as the previous sample. Baseline `73a6587` and the updated
loops ran in alternating order. Each result is the median of three runs with
ten warmup and ten timed iterations per engine.

| Engine | Runtime MB/s before → after | Generated MB/s before → after | Generated / runtime before → after | Generated / handwritten before → after |
|---|---:|---:|---:|---:|
| Interpreter | 1.897 → 2.022 | 1.978 → 2.199 | 1.043x → 1.088x | 0.237x → 0.282x |
| YJIT | 6.033 → 6.482 | 5.720 → 6.743 | 0.948x → 1.012x | 0.523x → 0.728x |
| ZJIT | 2.092 → 2.342 | 2.083 → 2.388 | 0.994x → 1.010x | 0.206x → 0.269x |

Runtime allocations fell from 3.600 to 2.600 per token on all three engines,
below the 3.4 target. Generated allocations fell from 3.200 to 2.200.
The YJIT sample reached the 0.70x handwritten stretch target. The three paired
runs reached the 1.0x generated/runtime target on all three engines, with
ZJIT ratios from 1.007x to 1.024x. A separate single run through
`rake bench:matrix` measured 0.980x on YJIT and 0.984x on ZJIT. This
variation leaves the 1.0x ratio as a measurement target.

The full frozen JSON, TOML, GraphQL, SQL, and Ruby subset token sequences
matched across runtime, generated, and standalone on all three engines.
Use the matrix commands in the previous section to repeat the timings.

The non-JSON runs used five warmup and five measured iterations per engine.
The allocation counts were identical across engines. Ruby subset timing
uses the mutable input-file control from the previous section.

| Lexer | Generated allocations/token before → after | Interpreter generated/runtime | YJIT generated/runtime | ZJIT generated/runtime |
|---|---:|---:|---:|---:|
| TOML | 10.334 → 2.000 | 0.610x → 0.775x | 0.413x → 0.589x | 0.621x → 0.837x |
| GraphQL | 7.333 → 2.000 | 0.722x → 0.844x | 0.506x → 0.652x | 0.674x → 0.878x |
| SQL | 9.889 → 2.667 | 0.703x → 0.836x | 0.447x → 0.570x | 0.639x → 0.854x |
| Ruby subset | 14.778 → 7.009 | 0.824x → 0.952x | 0.416x → 0.414x | 0.243x → 0.250x |

## 2026-11-22: frozen scan EOF check

The unguarded generated DFA loop uses the end-of-input result from
`String#getbyte` to stop scanning. This removes a separate size lookup and
comparison per byte. A zero byte still participates in the DFA.

The paired runs use Ruby 4.0.9 on arm64-darwin25 and the same reference
JSON input as the previous entry. Run
`ruby -Ilib benchmark/matrix.rb --iterations 10` three times per revision,
alternating baseline `76c13b4` and the updated scanner. Each run warms each
engine with ten scans before timing ten more.

| Engine | Generated MB/s before → after | Median generated/runtime before → after | Generated/runtime range after |
|---|---:|---:|---:|
| Interpreter | 2.182 → 2.247 | 1.077x → 1.104x | 1.084x–1.108x |
| YJIT | 6.828 → 6.803 | 1.030x → 1.059x | 1.026x–1.089x |
| ZJIT | 2.392 → 2.409 | 1.019x → 1.020x | 1.015x–1.027x |

Runtime stayed at 2.600 allocations per token and generated stayed at 2.200.
The ZJIT sample clears the 1.0x target with about two percent headroom on
this machine. The YJIT generated rate was nearly unchanged despite
variation in the ratio.

A separate experiment saved each accepting state in locals and filled the
reused match record once after the longest match was known. The
generated/runtime medians moved from 1.097x to 1.097x for the interpreter,
1.037x to 0.978x for YJIT, and 1.006x to 0.992x for ZJIT. The scanner
continues to update the match record during traversal.

## 2026-11-22: whole-token selection by engine and workload

This experiment compares whole-token `StringScanner` plans with the frozen
DFA path on Ruby 4.0.9, arm64-darwin25. The runtime uses the same lexer with
`accel :strscan`. Generated measurements include both the complete explicit
`:strscan` mode and a control that keeps the explicit artifact's whole-token
plans but sets the instance's `@accel_mode` to `:auto`. The control keeps the
DFA fallback so its ratio isolates the native whole-token attempt from the
per-region fallback.

Each engine and workload runs in its own process. The test compares all
token kinds and values before warming up each variant. The reference JSON
workload uses ten warmup and ten timed scans per sample. The rest use six
of each. Three samples rotate the order of the variants. The Ruby subset
input repeats `class Foo "ok" end ` 10,000 times and is frozen for this
experiment. The two synthetic JSON inputs repeat 680 JSON objects, with
192 spaces after each object or 192 ASCII letters in each string value.
The complete token sequences matched across all variants and engines.

Values are throughput relative to the corresponding runtime or generated
DFA baseline. Each cell lists interpreter, YJIT, and ZJIT in that order.

| Workload | Bytes | Runtime explicit | Generated explicit | Generated whole-token only |
|---|---:|---:|---:|---:|
| JSON | 140,000 | 1.056x / 0.776x / 0.992x | 0.520x / 0.279x / 0.550x | 1.027x / 0.663x / 1.008x |
| JSON with long space runs | 140,080 | 3.906x / 2.528x / 4.052x | 1.818x / 0.851x / 1.927x | 3.571x / 1.744x / 3.546x |
| JSON with long strings | 139,400 | 1.002x / 0.850x / 0.992x | 0.830x / 0.284x / 0.914x | 0.978x / 0.789x / 0.975x |
| TOML | 160,000 | 1.008x / 0.688x / 0.946x | 0.506x / 0.286x / 0.544x | 1.138x / 0.764x / 1.132x |
| GraphQL | 320,000 | 1.217x / 0.743x / 1.099x | 1.577x / 1.092x / 1.546x | 1.570x / 1.063x / 1.545x |
| SQL | 390,000 | 1.026x / 0.758x / 0.947x | 0.700x / 0.439x / 0.306x | 1.153x / 0.714x / 0.934x |
| Ruby subset | 190,000 | 1.033x / 0.780x / 0.974x | 0.656x / 0.425x / 0.313x | 1.179x / 0.782x / 1.017x |

The whole-token attempt paid off on long whitespace runs but slowed the
similarly sized long-string workload. GraphQL gained in generated mode
while runtime mode slowed on YJIT. These results leave whole-token
scanning on explicit `accel :strscan`. A default needs a cheap way to
recognize profitable matches and measurements that include the cost of
that choice and its fallback.

## 2026-11-22: select the frozen scan's transition layout at generation

The generated artifact already determines whether its state transitions use
flat direct tables. Selecting the lookup when generating the loop removes
that choice from each byte scanned on the frozen, unguarded path.

On the integrated branch, the EOF change alone measured a ZJIT ratio of
0.992x with ten iterations. Adding packed-table lookups to the same loop
lowered YJIT throughput on the reference direct lexer.

Run `FLEXR_BENCHMARK_CHECK_MATRIX=1 FLEXR_BENCHMARK_ITERATIONS=15 bundle exec rake bench:matrix`
with Ruby 4.0.9 on arm64-darwin25 and the same 140,000-byte JSON input.
The medians of three fresh processes passed on all engines.

| Engine | Generated/runtime samples | Median | Generated/handwritten at the median |
|---|---:|---:|---:|
| Interpreter | 1.093x, 1.198x, 1.101x | 1.101x | 0.279x |
| YJIT | 1.009x, 1.017x, 0.982x | 1.009x | 0.686x |
| ZJIT | 1.014x, 1.007x, 1.032x | 1.014x | 0.262x |

Runtime remained at 2.600 allocations per emitted token. Both JIT ratios have
limited headroom, and the interpreter remains below the 0.30x target.

## 2026-11-22: cache the direct scan layout per DFA

The generated direct scanner gathers the start state, transition table,
byte classes, acceptances, and rule array in its existing per-DFA cache.
The scanner reuses that layout when it returns to a lexical state.
The simple scan reads the cached layout instead of repeating the DFA
lookups for every token.

The comparison uses Ruby 4.0.9 on arm64-darwin25 and the 140,000-byte
reference JSON workload, which emits 50,000 tokens. Baseline `e6dd953`
and the updated scanner ran in alternating order. Each row reports medians
from three runs with ten warmup and ten timed scans per engine.

| Engine | Generated MB/s before → after | Generated/runtime before → after | Generated/handwritten before → after |
|---|---:|---:|---:|
| Interpreter | 2.265 → 2.422 | 1.115x → 1.184x | 0.286x → 0.315x |
| YJIT | 7.424 → 8.149 | 1.144x → 1.198x | 0.753x → 0.868x |
| ZJIT | 2.453 → 2.524 | 1.042x → 1.084x | 0.271x → 0.270x |

The separate reference run used the same gate as the previous comparison.

```sh
FLEXR_BENCHMARK_CHECK_MATRIX=1 FLEXR_BENCHMARK_ITERATIONS=15 bundle exec rake bench:matrix
```

| Engine | Generated/runtime samples | Median | Generated/handwritten at the median |
|---|---:|---:|---:|
| Interpreter | 1.177x, 1.180x, 1.165x | 1.177x | 0.307x |
| YJIT | 1.062x, 1.064x, 1.073x | 1.064x | 0.763x |
| ZJIT | 1.034x, 1.068x, 1.060x | 1.060x | 0.274x |

The interpreter crossed the 0.30x handwritten target in the reference
run and all three paired samples. The reference matrix passed on all
three engines. Runtime and generated allocations stayed at 2.600 and
2.200 per emitted token.

A separate interpreter screening run tested a preselected winning rule,
early exit from a terminal accepting state, and their combination.
The baseline measured 2.300 MB/s generated. The three variants measured
2.304, 2.308, and 2.303 MB/s, respectively.

A one-rule direct standalone sample measured 99,698 bytes before and
99,760 bytes after. The ordinary standalone size checks passed for LF and
CRLF source files.

TOML, GraphQL, and SQL were also measured on temporary copies with
`backend :direct`. The table reports generated MB/s before and after the
change. Each measurement used five warmup and five timed scans.

| Workload | Interpreter | YJIT | ZJIT |
|---|---:|---:|---:|
| TOML | 2.701 → 2.924 | 8.418 → 9.561 | 2.890 → 2.982 |
| GraphQL | 1.655 → 1.791 | 5.244 → 5.899 | 1.784 → 1.871 |
| SQL | 2.190 → 2.372 | 6.351 → 6.634 | 2.295 → 2.335 |

SQL on ZJIT is the median of three follow-up runs with seven warmup and
seven timed scans, alternating the two revisions. The initial pair
slowed both runtime and generated scanners in the candidate process.
In the follow-up, the generated/runtime medians were 1.024x and 1.035x.

Runtime, generated, and standalone produced identical frozen-input
token sequences on all three engines for the five stock workloads
and the three direct variants.

## Optional lexer feature costs

Run the feature benchmark on a quiet machine. Each case uses the same
input and checks emitted token types and values with and without the
feature in both runtime and generated scanners. It reports bytes per
second and time spent preparing each lexer. This includes static
generation for the generated scanner and runtime compilation for the
runtime scanner. The throughput measurement excludes both.

```sh
ruby -Ilib benchmark/feature_costs.rb --iterations 10 > feature-baseline.json
ruby -Ilib benchmark/feature_costs.rb --iterations 10 --baseline feature-baseline.json
```

Capture the baseline on the revision before changing a feature. Run the
same benchmark script against both revisions by pointing `-I` at each
revision's `lib` directory. Keep the machine, Ruby build, JIT, and input
mode fixed. The benchmark refuses baseline results with different input
or token output. Use `--input-mode mutable` to benchmark mutable strings.

The regression check compares the scanners that leave the feature unused.
Each must reach at least 99% of its baseline throughput. The report shows
which feature and scanner failed. The measurements with the feature
enabled quantify its cost for the fixture without affecting that check.

On 2026-11-23, Ruby 4.0.9 on arm64-darwin25 measured these ranges with
three warmup scans and three samples of three timed scans. The range
covers frozen and mutable inputs on the interpreter, YJIT, and ZJIT.
The ratios compare throughput with the feature enabled to throughput
of the fixture that leaves it unused. All 54 comparisons matched the
token stream.

| Feature | Runtime | Generated |
| --- | ---: | ---: |
| Captures | 0.13× to 0.36× | 0.44× to 0.89× |
| Channels | 0.46× to 0.92× | 0.70× to 0.98× |
| `expect:` | 0.34× to 0.75× | 0.30× to 2.03× |
| Keyword tables | 0.98× to 1.01× | 0.98× to 1.04× |
| Rule priority | 1.00× to 1.09× | 0.96× to 1.02× |
| Pattern algebra | 0.96× to 1.01× | 0.83× to 1.06× |
| Delegation | 0.08× to 0.18× | 0.15× to 0.50× |
| Indentation | 0.53× to 0.86× | 0.64× to 0.82× |
| `push_input` | 0.21× to 0.50× | 0.28× to 0.69× |
## 2026-11-23: Compiled DFA disk cache

Fresh Ruby 4.0.9 processes on arm64-darwin25 compiled a lexer with
`/\p{L}[\p{L}\p{N}_]*/` and checked its first token. Setup starts after
requiring flexr and selecting the cache directory. Total time includes
loading flexr and configuring the cache.

| Cache state | Lexer setup | Total time |
| --- | ---: | ---: |
| Disabled, median of three processes | 0.649 s | 0.665 s |
| First compilation and write | 0.656 s | 0.679 s |
| Cache hit, median of five processes | 0.0012 s | 0.024 s |

## 2026-11-23: Prebuilt UTF-8 property automata

The Unicode identifier fixture above was rerun with the prebuilt data
and the updated cache schema. Each median uses five fresh Ruby 4.0.9
processes on arm64-darwin25. Every process checked the first token.

| Cache state | Lexer setup | Total time |
| --- | ---: | ---: |
| Disabled, median | 0.138 s | 0.158 s |
| First compilation and write | 0.147 s | 0.181 s |
| Cache hit, median | 0.0017 s | 0.029 s |

The decoded UTF-8 tables occupy 411,997 bytes. The asset includes ordinary,
case-folded, negated, and negated case-folded variants for 225 property
names. The automata were checked against the exact Unicode scalar ranges.

## 2026-11-23: Compare DFA construction by derivatives

```sh
ruby -Ilib benchmark/derivative_compile.rb
```

The comparison uses Ruby 4.0.9 on arm64-darwin25, disables the DFA disk
cache, and alternates the order of subset and derivative compilation.
Each value is the median of seven runs after warmup. The timer covers
compiling the parsed specification and excludes reading the source.

| Workload | Subset construction | Derivative construction |
| --- | ---: | ---: |
| json | 5.23 ms | 5.74 ms |
| toml | 10.86 ms | 9.57 ms |
| graphql | 9.01 ms | 7.60 ms |
| sql | 43.98 ms | 42.80 ms |
| ruby_subset | 5.12 ms | 3.66 ms |
| pattern_algebra | 3.17 ms | 3.58 ms |
| unicode_identifier | 121.90 ms | 145.38 ms |

The test corpus compares minimized graphs byte for byte, allowing
different state numbers and byte class partitions. Acceptance labels
include rule and pattern indices in priority order and anchor
conditions. Trailing-context DFAs are compared separately.

With derivatives as the runtime default, requiring flexr, defining a lexer
with `/\p{L}[\p{L}\p{N}_]*/`, and scanning one identifier took 176 ms
with the disk cache disabled and 25 ms with a populated cache. Each figure
is the median of five fresh Ruby 4.0.9 processes on the same machine.

## Lrama parser-state contexts

The probe uses the LR action tables for Lrama's own Racc grammar and runs
its parser on 81 valid upstream fixtures. All 4,242 non-EOF requests had
their token in the top state's terminal set. The parser has 232 states
and 22 distinct terminal sets.
[Pinned Lrama source](https://github.com/ruby/lrama/tree/22de9d99f6402290a637627f3516a1a2db6c9aab)

Use that checkout with the benchmark.

```sh
bundle exec ruby benchmark/lrama_parser_contexts.rb /tmp/lrama 15
```

The timing uses a generated direct lexer over 3,359 original lexemes from
those requests. It joins those lexemes with spaces into one frozen binary
input and checks every token kind and value on each run. Lrama's C code
blocks, strings, and other tokens handled by its native lexer contribute
to the terminal-set check. The timed replay covers punctuation,
directives, identifiers, integers, and tags.

| Token request | Median | Range |
| --- | ---: | ---: |
| Unrestricted | 6.59 ms | 6.37 to 9.67 ms |
| `parser_state:` | 7.15 ms | 6.78 to 9.25 ms |
| Manual `expect:` | 29.31 ms | 28.08 to 33.11 ms |

These are 15 interleaved runs per mode on Ruby 4.0.9 on arm64-darwin25.
The parser-state mode reuses filtered acceptance rows. The manual
`expect:` mode normalizes the expectations and checks eligibility during
each scan. Both modes produced the same replayed token sequence.

Use the same Lrama checkout and Racc 1.8.1 to verify parser-state ambiguity.

```sh
ruby benchmark/lrama_parser_contexts.rb --check-ambiguity /tmp/lrama
```

The check rebuilds the Racc tables, compares them with the generated parser,
and replays the grammar paths for all 232 states. The replay lexer produced
no diagnostics. Giving `%type` and `%token` the same pattern produced a
warning in state 46 with `"%token"` and the grammar path to the state.

## 2026-11-23: Construct runtime DFA transitions on demand

The Unicode identifier fixture took 180.2 ms with eager derivatives and
19.4 ms with on-demand derivatives. Both measurements use five fresh
Ruby 4.0.9 processes on arm64-darwin25, with the disk cache disabled. The
timer covers requiring flexr, defining the lexer, and checking the first
token.

These ratios compare warm on-demand runtime throughput with eager runtime
throughput. Each ratio divides the median of three on-demand runs by the
median of three eager runs. Runs alternate which compiler goes first.
The [workload matrix](https://github.com/ydah/flexr/pull/105) checks identical
typed tokens across runtime, generated, and standalone modes in each cell.

| Workload | Frozen interpreter | Frozen YJIT | Frozen ZJIT | Mutable interpreter | Mutable YJIT | Mutable ZJIT |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| JSON | 1.042 | 1.064 | 1.017 | 1.006 | 1.112 | 0.996 |
| TOML | 1.072 | 1.250 | 1.063 | 1.072 | 1.133 | 1.123 |
| GraphQL | 1.088 | 1.181 | 1.065 | 1.051 | 1.068 | 1.015 |
| SQL | 1.102 | 1.241 | 1.095 | 1.062 | 1.175 | 1.077 |
| Ruby subset | 1.089 | 1.179 | 1.059 | 1.038 | 1.132 | 1.048 |

Mutable JSON on ZJIT measured 0.996 in the full matrix and 1.016 in a
separate seven-run comparison with the same implementation.
## 2026-11-23: Frozen and mutable workload baseline

Ruby 4.0.9 on arm64-darwin25 measured the scanners from `f718499` using the
fixed workload matrix. Each cell is the median of three samples, each with
three warmup and three timed scans. The values show generated/runtime
throughput for frozen input followed by mutable input. All 30 cells matched
complete tokens across runtime, generated, and standalone lexers.

| Workload | Interpreter | YJIT | ZJIT |
|---|---:|---:|---:|
| json | 1.219x / 1.144x | 1.230x / 0.587x | 1.119x / 0.238x |
| toml | 0.797x / 0.918x | 0.592x / 0.426x | 0.867x / 0.241x |
| graphql | 0.872x / 0.960x | 0.654x / 0.454x | 0.904x / 0.278x |
| sql | 0.844x / 0.932x | 0.647x / 0.415x | 0.886x / 0.246x |
| ruby_subset | 0.841x / 0.944x | 0.672x / 0.442x | 0.903x / 0.252x |

The `1.0x` gate passed in 4 of 30 cells. The lowest ratio was
`0.238x`. Use this matrix to locate slow workloads and compare changes on
the same machine.

```sh
FLEXR_BENCHMARK_CHECK_MATRIX=1 ruby -Ilib benchmark/matrix.rb --workloads --iterations 3
```

## 2026-11-23: Snapshot mutable String input

The same Ruby 4.0.9 machine and fixed workload matrix compared mutable
inputs before and after taking one frozen snapshot per lexer. Each cell
is the median of three samples with three warmup and three timed scans per
sample. Runtime, generated, and standalone token parity passed in all 30
cells, including frozen inputs. This table shows the generated/runtime
ratios for inputs supplied as mutable Strings.

| Workload | Interpreter | YJIT | ZJIT |
|---|---:|---:|---:|
| json | 1.144x to 1.215x | 0.587x to 1.221x | 0.238x to 1.109x |
| toml | 0.918x to 0.810x | 0.426x to 0.592x | 0.241x to 0.871x |
| graphql | 0.960x to 0.874x | 0.454x to 0.665x | 0.278x to 0.918x |
| sql | 0.932x to 0.849x | 0.415x to 0.652x | 0.246x to 0.883x |
| ruby_subset | 0.944x to 0.842x | 0.442x to 0.659x | 0.252x to 0.902x |

All six JSON cells met the `1.0x` threshold. Across the full matrix the
lowest ratio was `0.592x`. The other four workloads still need
attention before the gate can pass.

## 2026-11-23: Reuse failed longest-match continuations

For rules `/a/` and `/a*b/` on a frozen string of `a` bytes, Ruby 4.0.9 on
arm64-darwin25 returned the expected single-byte tokens at each input size.
Times include collecting every token, with compilation outside the timed
region. Each value is the median of three runs.

| Input bytes | Seconds |
| ---: | ---: |
| 125,000 | 0.187 |
| 250,000 | 0.365 |
| 500,000 | 0.737 |
| 1,000,000 | 1.490 |

The five workload specifications were also measured against the combined
backup-analysis and snapshot baseline (`a31b39f`). Three alternating
baseline and candidate pairs per condition used three warmup and three
timed scans. Each column shows the lowest median candidate-to-baseline
throughput ratio across frozen and mutable inputs and the interpreter,
YJIT, and ZJIT.

| Workload | Runtime | Generated |
| --- | ---: | ---: |
| JSON | 1.0556x | 1.0046x |
| TOML | 1.0681x | 1.1938x |
| GraphQL | 1.0437x | 1.1364x |
| SQL | 1.0652x | 1.1910x |
| Ruby subset | 1.0521x | 1.1749x |

Every condition was within the 1% regression threshold. The workload
matrix separately confirmed typed token parity across runtime, generated,
and standalone scanners in all 30 conditions.

## 2026-11-23: Reuse the generated scan layout

Ruby 4.0.9 on arm64-darwin25 measured the five workload specifications
with `FLEXR_BENCHMARK_CHECK_MATRIX=1 ruby -Ilib benchmark/matrix.rb --workloads --iterations 3`.
The generated scanner materializes one dense layout per lexical DFA for
small tables and reuses it across tokens. Explicit packed artifacts keep
their packed lookup path. Each cell reports generated/runtime throughput
on frozen input followed by mutable input. Runtime, generated, and
standalone token streams matched in all 30 conditions.

| Workload | Interpreter | YJIT | ZJIT |
| --- | ---: | ---: | ---: |
| json | 1.231x / 1.196x | 1.166x / 1.201x | 1.008x / 1.011x |
| toml | 1.234x / 1.232x | 1.068x / 1.037x | 1.033x / 1.034x |
| graphql | 1.226x / 1.221x | 1.076x / 1.082x | 0.961x / 0.976x |
| sql | 1.179x / 1.218x | 1.059x / 1.055x | 1.039x / 1.045x |
| ruby_subset | 1.222x / 1.262x | 1.216x / 1.220x | 1.061x / 1.054x |

The 1.0x gate passed in 28 conditions. GraphQL on ZJIT measured
0.961x for frozen input and 0.976x for mutable input.

## 2026-11-24: Scan a TOML token stream with four Ractors

```sh
bundle exec ruby -Ilib benchmark/parallel_lexing.rb 4
```

The benchmark uses the example TOML lexer on 1,385,780 bytes of generated
TOML fields and comments. All three cuts were certified. The 96,000 tokens
matched a serial scan on every run.

On Ruby 4.0.9 on arm64-darwin25, seven alternating runs gave a median of
443 ms for serial scanning and 232 ms for four Ractors. The ranges were
430 to 465 ms and 184 to 286 ms. Parallel timings include planning,
creating the workers, and collecting their tokens.

## 2026-11-24: Select generated fast paths from a corpus

The profile needs repeated observations and a mean run of at least 384 bytes
before it selects an optimization. This keeps short tokens on the DFA loop,
where YJIT can be faster than the call to `StringScanner`. A proven whole-token
plan takes precedence when it covers every observed entry to a profiled loop.

Train the example JSON lexer on 680 repetitions of `{"training": 13}` followed
by 1,024 spaces. Use `flexr generate examples/json/lexer.flexr.rb --profile
corpus.json -o profiled.rb` and generate a baseline without `--profile`. Scan
680 repetitions of `{"answer": 42}` with the same spacing. The 705,840-byte
input produced the same 3,400 tokens with both generated lexers. The profile
selected a whole-token scan for the space byte.

On Ruby 4.0.9 on arm64-darwin25, seven alternating scans of the frozen input
gave these medians and ranges in milliseconds.

| Engine | Baseline | Profiled |
| --- | ---: | ---: |
| Interpreter | 49.7 (48.8 to 50.1) | 8.8 (8.7 to 10.4) |
| YJIT | 8.0 (7.4 to 8.1) | 7.8 (6.1 to 8.8) |
| ZJIT | 49.1 (48.5 to 54.1) | 8.5 (8.2 to 11.8) |

On this input the interpreter and ZJIT spent less time scanning the long
whitespace runs. The YJIT ranges overlap. The mutable path uses the ordinary
scanner.

## 2026-12-02: Record the longest runtime match once per token

The runtime scanner used to look up the rule and update the match each time
another byte completed an accepted prefix. For `customer_account_identifier`,
that meant 27 updates. The scanner now records the winning acceptance and
end offset during the scan, then fills in the match once.

The SQL example scanned 4,000 copies of this query, each followed by one
space, on Ruby 4.0.10 on arm64-darwin25. The frozen input contained 416,000
bytes and produced 36,000 tokens.

```sql
select customer_account_identifier from monthly_billing_transactions where invoice_total_cents >= 1200;
```

Each process warmed up once, then timed three calls to `SqlExample::Lexer.new(input).tokens`.
Every call returned the expected token types and values. The table gives the
median of five process medians in milliseconds, with their range in parentheses.
The first version to run alternated across pairs.

| Ruby engine | Before | After |
| --- | ---: | ---: |
| Interpreter | 111.5 (107.4 to 114.8) | 97.1 (95.8 to 100.4) |
| YJIT | 28.5 (28.0 to 30.0) | 22.1 (21.9 to 22.9) |
| ZJIT | 101.7 (100.2 to 103.2) | 84.6 (82.5 to 89.6) |

On the shorter SQL query in `benchmark/run.rb`, median scan time fell from
53.9 to 47.4 ms on YJIT and from 187.5 to 169.8 ms on ZJIT. The interpreter
ranges overlapped. The compact JSON workload had overlapping ranges on all
three engines.

## 2026-12-02: Generate the SQL lexer with fewer repeated searches

The SQL example has a case-insensitive keyword rule and repeated row shapes
in its packed transition table. The packer can resume at the last successful
offset plus one when the next row has the same occupied columns. The regexp
parser can reuse the Unicode case folds for repeated ASCII characters in
one pattern. The cache has at most 128 slots and each AST node gets its own
ranges.

The table shows elapsed milliseconds on Ruby 4.0.10 on arm64-darwin25, with
JIT disabled. Each experiment compared the change with the code from PR
#151. Each side ran in five fresh processes, with the starting side
alternating across pairs. For the API, each process warmed up with one call
to `Flexr::Generator.new("examples/sql/lexer.flexr.rb").generate` and timed
three more. The table gives the median of the five process medians and their
range.

| Change | Before (ms) | After (ms) |
| --- | ---: | ---: |
| Table packing | 83.7 (82.9 to 84.0) | 63.8 (62.5 to 64.1) |
| Case folding | 84.1 (81.6 to 85.3) | 70.4 (69.9 to 70.9) |
| Both | 85.1 (84.1 to 86.8) | 52.6 (51.3 to 54.0) |

The same five-pair comparison timed one CLI invocation per process, including
Ruby startup and the output write. Median time fell from 194.8 ms (191.3 to
199.7) to 168.0 ms (162.6 to 169.9). All runs produced the same 71,682 bytes.

```sh
ruby -Ilib exe/flexr generate examples/sql/lexer.flexr.rb -o /tmp/flexr-sql.rb
```

The combined API change also reduced the YJIT median from 70.0 to 49.0 ms.
The JSON generator control had overlapping ranges on both engines.

Five runtime experiments used compact or multiline JSON. Direct token text
slicing changed the result for a String subclass with a custom byte reader.
Three variants of newline and column tracking changed observable behavior
when a rule customized its matched string. Skipping the cleanup for `more`
on ordinary tokens left allocation counts unchanged and gave overlapping
timings on both the interpreter and YJIT.

## 2026-12-02: Repeated edits and action-free recognition

On Ruby 4.0.10 (arm64-darwin25), the incremental lexer and the action-free
recognizer spent less time rebuilding or comparing information for unchanged
matches. These are elapsed milliseconds from five fresh processes per revision,
with the starting revision alternating across pairs. Each process did one
warm-up and three timed runs. The table gives the median of the five process
medians and their range.

| Workload | Before (ms) | After (ms) |
| --- | ---: | ---: |
| Build one snapshot and apply 20 edits, interpreter | 652 (647–735) | 194 (188–197) |
| Match 24,000 tokens, interpreter | 42.7 (42.5–45.3) | 29.0 (28.4–29.3) |
| Match 24,000 tokens, YJIT | 9.8 (9.6–10.0) | 7.9 (7.8–8.5) |
| Short identifiers and an anchored rule, interpreter | 25.0 (24.7–25.8) | 25.1 (24.9–25.2) |
| Short identifiers and an anchored rule, YJIT | 6.2 (6.1–7.2) | 6.3 (6.2–6.4) |
| Build 500 recognizers and make one match with each, interpreter | 1.71 (1.66–1.75) | 1.81 (1.81–1.84) |

The editing session started with 6,000 lines of `setting = 123` followed by a
newline (84,000 bytes, 18,000 tokens). The lexer emitted words, digits and `=`
and skipped whitespace. Starting on line 32, the edits replaced a three-digit
value every 31 lines through line 621. The final input and tokens matched a
fresh scan. Allocations per session fell from 3,074,309 to 351,029.

At the point where scanning rejoins the old token stream, the lexer can share
the remaining boundary records when the full records at the join are equal.
This includes the byte, line, column, token index and furthest byte read. A
three-byte replacement on the first line allocated 146 objects, down from
144,122. Replacing `123` with `5678` shifted the suffix and allocated
144,123 objects in both versions.

The recognizer scanned 3,000 repetitions of `select customer_account_identifier from orders `
with the rules `select|from`, `[a-z_]+`, and ` +`. All 24,000 rule identities
and end offsets matched the expected values. It only needs to rank the rules
at the last accepting state when there are no anchors or trailing conditions.
The control shortened the identifier to `id` and added the rule `^UNUSED$`.

Precomputing a winning rule for every state also reduced scan time, but
building 500 recognizers and making one match with each allocated 19,001
objects. Reusing existing acceptance rows kept that count at 6,501. The Lrama
adapter matched the native lexer on 3,977 tokens from 82 grammar fixtures at
Lrama revision `a365116a`. Both lexers parsed 81 fixtures and returned the
same error for the remaining fixture. End-to-end parser timings overlapped.

```sh
ruby benchmark/lrama_lexer.rb /path/to/lrama
```

Three sliding-window experiments scanned 25,000 JSON tokens from `StringIO`
with 256-byte reads and `retain_input: false`. The fastest variant calculated
a storage index before the exposed backing string ran its `bytesize` method.
If that method discarded more input, the variant returned a discarded byte.
The two alternatives preserved the public string and IO callbacks. Both had
overlapping CPU time ranges with the original implementation.

## 2026-12-05: Scanner throughput and cold require baselines

Flexr `33b2604` on Ruby 4.0.10 (`a704b7cd95`, arm64-darwin25) ran on an Apple
M4 Pro MacBook Pro with 12 cores, 48 GB of memory, and macOS 26.3 (25D125).
On this shared host, the one-minute load average was 4.77 at setup and
5.83 after the run.

```sh
ruby -Ilib benchmark/workload_baseline.rb > workload-baseline.json
```

The driver starts each process with `--disable=yjit,zjit`, `--yjit`, or
`--zjit` and clears `RUBYOPT` and `RUBYLIB`. It uses the fixed inputs from
`benchmark/run.rb`. Each workload uses identical bytes for the frozen and
mutable cases. The driver confirmed token kinds, values, byte ranges, and
positions across the runtime, generated, and standalone scanners in all 30
cells before timing. For JSON, it also compared
all token kinds and values with the handwritten `StringScanner` lexer.

### Scanner throughput

Each cell ran five groups in fresh Ruby processes and reversed the scanner
order in every other group. Each process ran three warmup scans, then three
timed scans. Each timed scan checked its returned token count. Time includes
lexer construction and token iteration. The driver resets GC before each
timed scan.

Throughput is the input bytes divided by elapsed time in decimal MB/s.
Numbers show the median of the five process medians, with the range of
process medians in parentheses. Each ratio uses the two process
medians from the same group. The table shows the median and range of the
five ratios. Allocations are the change in Ruby's total allocated objects
divided by the number of tokens.

| Workload | Input | Engine | Runtime MB/s | Generated MB/s | Generated/runtime | Generated alloc/token |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| json | frozen | Interpreter | 1.94 (1.92–1.96) | 2.48 (2.47–2.50) | 1.282 (1.263–1.292) | 2.20 (2.20–2.20) |
| json | frozen | YJIT | 7.92 (7.85–8.02) | 10.31 (10.25–10.45) | 1.301 (1.294–1.332) | 2.20 (2.20–2.20) |
| json | frozen | ZJIT | 2.28 (2.25–2.31) | 2.80 (2.78–2.80) | 1.227 (1.204–1.240) | 2.20 (2.20–2.20) |
| json | mutable | Interpreter | 1.92 (1.90–1.95) | 2.47 (2.44–2.48) | 1.279 (1.274–1.295) | 2.20 (2.20–2.20) |
| json | mutable | YJIT | 7.91 (7.75–8.17) | 9.99 (9.87–10.25) | 1.253 (1.237–1.302) | 2.20 (2.20–2.20) |
| json | mutable | ZJIT | 2.27 (2.25–2.30) | 2.80 (2.79–2.81) | 1.231 (1.216–1.247) | 2.20 (2.20–2.20) |
| toml | frozen | Interpreter | 2.36 (2.23–2.41) | 3.14 (3.10–3.16) | 1.326 (1.288–1.416) | 2.00 (2.00–2.00) |
| toml | frozen | YJIT | 11.42 (11.26–11.57) | 13.42 (13.33–13.61) | 1.174 (1.155–1.197) | 2.00 (2.00–2.00) |
| toml | frozen | ZJIT | 2.71 (2.62–2.72) | 3.53 (3.49–3.54) | 1.306 (1.298–1.345) | 2.00 (2.00–2.00) |
| toml | mutable | Interpreter | 2.38 (2.26–2.39) | 3.15 (2.98–3.22) | 1.321 (1.317–1.346) | 2.00 (2.00–2.00) |
| toml | mutable | YJIT | 11.49 (9.86–11.77) | 13.38 (13.36–13.65) | 1.172 (1.135–1.379) | 2.00 (2.00–2.00) |
| toml | mutable | ZJIT | 2.73 (2.71–2.75) | 3.52 (3.50–3.55) | 1.291 (1.275–1.302) | 2.00 (2.00–2.00) |
| graphql | frozen | Interpreter | 1.51 (1.50–1.52) | 1.96 (1.95–1.98) | 1.295 (1.292–1.305) | 2.00 (2.00–2.00) |
| graphql | frozen | YJIT | 6.78 (6.58–6.90) | 8.02 (7.61–8.10) | 1.172 (1.156–1.183) | 2.00 (2.00–2.00) |
| graphql | frozen | ZJIT | 1.77 (1.74–1.79) | 2.24 (2.23–2.25) | 1.261 (1.253–1.291) | 2.00 (2.00–2.00) |
| graphql | mutable | Interpreter | 1.50 (1.48–1.51) | 1.95 (1.86–1.97) | 1.296 (1.234–1.332) | 2.00 (2.00–2.00) |
| graphql | mutable | YJIT | 6.76 (6.59–6.95) | 8.00 (7.72–8.05) | 1.168 (1.158–1.215) | 2.00 (2.00–2.00) |
| graphql | mutable | ZJIT | 1.77 (1.74–1.77) | 2.18 (1.33–2.21) | 1.249 (0.752–1.260) | 2.00 (2.00–2.00) |
| sql | frozen | Interpreter | 2.03 (1.99–2.05) | 2.54 (2.52–2.56) | 1.259 (1.230–1.276) | 2.67 (2.67–2.67) |
| sql | frozen | YJIT | 8.80 (8.44–8.96) | 10.15 (9.62–10.39) | 1.158 (1.131–1.183) | 2.67 (2.67–2.67) |
| sql | frozen | ZJIT | 2.38 (2.35–2.38) | 2.88 (2.88–2.89) | 1.214 (1.212–1.223) | 2.67 (2.67–2.67) |
| sql | mutable | Interpreter | 2.02 (2.00–2.05) | 2.58 (2.50–2.58) | 1.270 (1.250–1.277) | 2.67 (2.67–2.67) |
| sql | mutable | YJIT | 8.60 (8.46–8.82) | 9.87 (9.58–10.10) | 1.152 (1.086–1.175) | 2.67 (2.67–2.67) |
| sql | mutable | ZJIT | 2.31 (2.29–2.40) | 2.89 (2.73–2.91) | 1.206 (1.183–1.251) | 2.67 (2.67–2.67) |
| ruby_subset | frozen | Interpreter | 2.03 (2.02–2.11) | 2.63 (2.59–2.69) | 1.278 (1.270–1.295) | 4.00 (4.00–4.00) |
| ruby_subset | frozen | YJIT | 8.34 (8.11–8.46) | 9.53 (9.24–9.93) | 1.144 (1.103–1.192) | 4.00 (4.00–4.00) |
| ruby_subset | frozen | ZJIT | 2.31 (2.28–2.36) | 2.93 (2.92–3.04) | 1.268 (1.266–1.292) | 4.00 (4.00–4.00) |
| ruby_subset | mutable | Interpreter | 2.03 (2.00–2.07) | 2.58 (2.43–2.63) | 1.275 (1.188–1.297) | 4.00 (4.00–4.00) |
| ruby_subset | mutable | YJIT | 8.29 (7.95–8.32) | 9.46 (9.32–9.57) | 1.146 (1.121–1.176) | 4.00 (4.00–4.00) |
| ruby_subset | mutable | ZJIT | 2.35 (2.34–2.37) | 2.99 (2.96–3.01) | 1.275 (1.250–1.282) | 4.00 (4.00–4.00) |

Generated throughput had a higher median in all 30 cells. GraphQL with mutable
input on ZJIT had a generated/runtime ratio below 1.0 in one of the five pairs.
The JSON lexer allocated 2.20 objects per token across all six generated cells.

The JSON workload contains 140,000 bytes and emits 50,000 tokens. The handwritten
`StringScanner` reference ran in an additional fresh process in each group.

| Input | Engine | Handwritten MB/s | Runtime/handwritten | Generated/handwritten |
| --- | --- | ---: | ---: | ---: |
| frozen | Interpreter | 8.39 (8.30–9.09) | 0.229 (0.214–0.235) | 0.295 (0.271–0.301) |
| frozen | YJIT | 10.63 (10.47–10.85) | 0.747 (0.724–0.756) | 0.970 (0.957–0.985) |
| frozen | ZJIT | 11.05 (10.31–11.14) | 0.206 (0.204–0.220) | 0.253 (0.251–0.271) |
| mutable | Interpreter | 8.35 (8.22–8.93) | 0.230 (0.213–0.235) | 0.295 (0.273–0.300) |
| mutable | YJIT | 10.62 (10.30–11.55) | 0.741 (0.685–0.774) | 0.958 (0.854–0.965) |
| mutable | ZJIT | 10.89 (10.76–11.24) | 0.209 (0.200–0.211) | 0.256 (0.250–0.260) |

A separate interpreter TracePoint run put most of the instrumented JSON
time in scanner and token methods. Both lexers returned 50,000 tokens.

```sh
ruby --disable=yjit,zjit -Ilib benchmark/profile.rb --input-mode frozen --iterations 1
```

### Cold require

Each engine ran five pairs of fresh processes and alternated which target
loaded first. The clock brackets the first `require` in each process.
The generated target is a 25,929-byte non-standalone artifact from
`examples/json/lexer.flexr.rb`. Its load includes its dependencies. Artifact
generation, Ruby process startup, and the post-load JSON token check are
outside the timed interval. The operating system file cache was left in place.

The elapsed column gives the median and range across five processes per
target. Loaded features count the new entries in `$LOADED_FEATURES` during
the timed require. Compared with the runtime entrypoint, the generated
target adds `lib/flexr.rb` and the artifact itself.

| Engine | Require target | Elapsed ms | Loaded features |
| --- | --- | ---: | ---: |
| Interpreter | `flexr/runtime` | 22.84 (22.45–24.14) | 85 |
| Interpreter | Generated JSON lexer | 23.85 (23.48–24.10) | 87 |
| YJIT | `flexr/runtime` | 23.72 (23.17–24.26) | 85 |
| YJIT | Generated JSON lexer | 25.71 (25.09–26.27) | 87 |
| ZJIT | `flexr/runtime` | 25.20 (23.64–27.07) | 85 |
| ZJIT | Generated JSON lexer | 27.41 (25.11–27.94) | 87 |

## 2026-12-05: Previous-token rule filters

`after_token:` and `not_after_token:` keep one DFA per lexical state. A scan
with filters reads a view of that DFA whose acceptance rows omit the rules
the previous default-channel token disables. Lexers without filters keep
their scan paths. For every example specification, the table and direct
generated sources are byte-identical to the previous revision. On the JSON
example, per-token method calls, allocations, and Ruby VM cache counters
matched the previous revision in generated and runtime scans. The
standalone core grew by 79 bytes. The incremental sources shrank by 2 bytes
because boundary convergence now compares every field except the coordinates.

These timings come from Ruby 3.4.13 (arm64-darwin25) on a host with a load
average near 8. The JSON scan comparison ran 11 alternating fresh processes
per revision, timing process CPU over seven scans each. The table gives the
median of the process medians.

| JSON example, filters unused | Before (tokens/s) | After (tokens/s) |
| --- | ---: | ---: |
| Runtime | 401,117 | 403,655 |
| Generated | 507,316 | 491,701 |

Single runs varied by more than the 3% generated difference. Two
alternating pairs of `benchmark/feature_costs.rb --iterations 5` from the
previous revision compared unused scanners. Their geometric mean ratios
were 1.032 and 0.970. Single ratios ran from 0.87 to 1.30, and different
features fell below 0.99 in each pair. These runs therefore neither confirm
nor rule out a 1% regression. Repeat the check on a quiet machine.

The `after_token` case added to `benchmark/feature_costs.rb` measures the
active feature. A masked rule still extends the DFA walk, so `/` after a
word reads ahead through the regexp rule's states. With a regexp rule that
cannot extend past `/x/`, filtered scanning ran at 0.78× (runtime) and
0.72× (generated) of the unfiltered lexer. With `%r{/[a-z ]+/}` it ran at
0.51× and 0.39×. Pruning transitions into states that cannot reach an
eligible acceptance would remove the read-ahead for eager DFAs.

The filtered scanner later read the previous token through a method so a
pending indentation token can count, and it tracked tokens from a module
prepended after keywords and delegation. One run of
`benchmark/feature_costs.rb --iterations 5` at a load average near 5 measured
the `after_token` case at 0.49× (runtime) and 0.40× (generated). These
ratios are within the variation reported above. The table and direct
sources for every example specification remained byte-identical to the
previous revision.

## 2026-12-05: `reject!` and its effect journal

Only lexers whose actions call `reject!`, or that set `option :reject`,
include the REJECT module. Other runtime lexers pay a one-time scan of each
block action's instruction sequence while declaring rules. It measured
9.2–9.9 µs per action across three runs. The standalone core grew by 7 bytes
for the option name. `runtime/reject.rb` is embedded only when a
specification uses `reject!`.

Run `ruby -Ilib benchmark/reject_candidates.rb` to reproduce the tables. The
throughput fixture scanned `aa aaa a ` repeated 4,000 times (36,000 bytes)
with `rule(/a+/)`, `rule("aa", emit: :PAIR)`, and skipped spaces. Ruby 3.4.13
(arm64-darwin25) timed process CPU over three scans per sample, with seven
alternating samples per lexer, on a host with a load average of 7–9. The
table gives the median throughput relative to the same lexer without REJECT
across four runs.

| Lexer | Runtime | Generated |
| --- | ---: | ---: |
| `option :reject`, no action rejects | 0.75–0.84× | 0.72–0.78× |
| `reject!` only in a state the scan never enters | 0.93–0.98× | 0.88–0.93× |
| `/a+/` rejects matches longer than two bytes | 0.37–0.38× | 0.30–0.32× |

An enabled lexer runs each action of an enabled state inside `catch` and
records calls such as `emit` in the journal. Actions in other states skip the
`catch` and pay only for the forwarding methods. The first version wrapped
those calls with `define_method` and measured 0.71× for generated scans, in a
run that overlapped the test suite. Explicit forwarding methods measured
0.75–0.78×. A rejection replays the DFA from the token start to the rejected
match's total end to rank the candidates once per token, then runs them in
order.

### Candidate limit

The worst case for one token rejects every candidate. With `rule(/a+/)`,
`rule("aa")`, and `rule("a")` all rejecting, a run of n `a` bytes ranks
n + 2 candidates. The table gives the range of the five-sample medians
across four runs.

| `a` bytes | Candidates | CPU per token | Allocated objects |
| ---: | ---: | ---: | ---: |
| 64 | 66 | 0.19–0.21 ms | 562 |
| 256 | 258 | 0.66–0.68 ms | 2,099 |
| 1,024 | 1,026 | 2.57–2.66 ms | 8,243 |
| 4,096 | 4,098 | 10.44–10.79 ms | 32,819 |
| 16,384 | 16,386 | 42.61–43.70 ms | 131,123 |

The flex manual's word-count example rejects `frob` and counts it as a word.
With every whitespace-delimited `def` in the repository's Ruby sources
replaced by `frob` (about 1.7 MB), it rejected 1,593 times, with at most 5
candidates per rejection. `max_reject_candidates` defaults to 4,096. That
admits the 1,026 candidates of a 1,024-byte run with three accepting rules
and keeps one token near 11 ms and 33,000 objects on this host.

## Regexp acceptance on pinned lexer corpora (2026-12-06)

The comparison used the corpus driver from the merge of
[#199](https://github.com/ydah/flexr/pull/199) with Ruby 4.0.10 and the
Flexr library from each revision. An entry counts as accepted when
`Flexr.parse_pattern` parses its pattern.

| Corpus | Rules measured | Accepted at `33b2604` | Accepted after #199 |
| --- | ---: | ---: | ---: |
| Rouge 5.1.0 | 8,360 | 7,596 | 7,925 |
| Rexical samples | 45 | 23 | 45 |
| Oedipus Lex sample | 17 | 16 | 17 |

Of the 764 Rouge entries rejected at `33b2604`, 329 (43.1%) now parse.
All 7,596 previously accepted entries still parse. Unsupported lazy
quantifiers account for 426 of the 435 remaining rejections.

Run `bundle exec rake corpus:regexp` at the merge commit of #199 to reproduce
the last column. The [corpus notes](../benchmark/corpora/README.md#regexp-acceptance)
describe the pinned inputs and which entries the driver excludes.

## Struct token construction (2026-12-23)

The comparison used `6be3e56` and the change that stores columns as ordinary
`Location` members, with Ruby 4.0.10 and YJIT on macOS arm64. Each cell is the
median and range of five alternating processes. Each process reports the
fastest of five passes in process CPU time. Other work kept the host's load
average above 35, so compare the two columns and not the absolute times.

| `token_kind :struct`, `tokens` | Before (ns per token) | After (ns per token) | Speedup |
| --- | ---: | ---: | ---: |
| JSON example, runtime | 1,895 (1,829–2,058) | 1,239 (1,132–1,362) | 1.53× |
| JSON example, generated | 1,687 (1,497–1,803) | 1,108 (1,090–1,348) | 1.52× |
| Rules with Ruby actions, runtime | 2,089 (1,836–2,140) | 1,574 (1,367–1,678) | 1.33× |
| Rules with Ruby actions, generated | 1,985 (1,643–2,225) | 1,211 (1,123–1,390) | 1.64× |

Allocations fell from about 12 to 8 objects per token. A profile of the old
version spent 33% of its samples in garbage collection, 25% in `Location.new`,
and 16% in `Token.new`. The Ruby `initialize` methods rebuilt the keyword Hash,
and each location kept its columns in a separate frozen Array. Lexers now call
the constructor that `Data` defines. `token_kind :array` allocates the same
number of objects as before, and its times stayed within the run-to-run range.

## Whole-input scanning for generated struct tokens (2026-12-23)

Generated `tokens` already collected `:array` tokens in one loop. This change
does the same for `token_kind :struct` and carries the line and column from
token to token. The setup matches the previous section: Ruby 4.0.10, median
and range of five alternating processes, and a load average above 40.

| Generated `tokens`, `token_kind :struct` | Before (ns per token) | After (ns per token) | Speedup |
| --- | ---: | ---: | ---: |
| JSON example, YJIT | 1,107 (1,004–1,201) | 688 (652–770) | 1.61× |
| JSON example with non-ASCII strings, YJIT | 1,397 (1,285–1,517) | 772 (747–886) | 1.81× |
| JSON example, interpreter | 2,138 (2,104–2,220) | 1,143 (1,055–1,217) | 1.87× |
| JSON example with non-ASCII strings, interpreter | 2,550 (2,272–2,586) | 1,270 (1,225–1,343) | 2.01× |

Rules with other Ruby actions leave the loop at their first match, so a lexer
that starts with one keeps its previous speed. The remaining cost is the
creation of about seven objects per token.

## Whole-input scanning for runtime lexers (2026-12-23)

`tokens` on a class that uses the DSL directly now collects tokens in a loop
that the runtime generates for the class. The loop stops at the first match of
a rule with a block, and `next_token` continues from there. The lexer below has
three `emit:` rules and one `skip:` rule. The table compares `e70ebed` with this
change on Ruby 4.0.10: median and range of five alternating processes, in CPU
nanoseconds per token, at a load average near 18.

| Input | Tokens | Before, YJIT | After, YJIT | Before, interpreter | After, interpreter |
| --- | --- | ---: | ---: | ---: | ---: |
| 300 KB | `:array` | 404 (400–409) | 97 (96–100) | 1,860 (1,828–1,980) | 457 (453–461) |
| 300 KB | `:struct` | 1,125 (1,112–1,233) | 742 (684–758) | 2,662 (2,579–2,844) | 1,215 (1,189–1,241) |
| 300 bytes | `:array` | 420 (420–425) | 163 (160–166) | 1,922 (1,901–1,938) | 587 (578–588) |

Inputs under 256 bytes skip the loop, because checking the lexer for replaced
methods costs more than it saves. The JSON example has rules with blocks near
the start of its input, and its runtime speed did not change.

The check used `singleton_class`, which gave every lexer its own class. YJIT
could then not reuse its inline caches in later `next_token` calls. The first
version of this change ran the JSON example at 0.70× for that reason. The check
no longer creates the class, which also raised generated `tokens` for rules
that mix `emit` with other Ruby code from 434 (426–440) to 326 (322–330) ns.

## Conditions at the last accepting state (2026-12-24)

One rule with trailing context, lookaround, an anchor, or `\b` moved its whole
state to the general scan, which checks the conditions of every accepting state
that a token passes. The scan now runs the plain DFA loop and checks only the
last accepting state. It falls back to the general scan when that check fails,
or when the next byte can start the trailing context of a rule. The general scan
still handles IO input, invalid UTF-8, limits, captures, parser contexts, and
explicit `accel` modes.

Each lexer below has four plain rules and one conditional rule. The table
compares `e70ebed` with this change on Ruby 4.0.10 with YJIT and String input:
median and range of five alternating processes, in CPU nanoseconds per
`next_token` call, at a load average between 26 and 72.

| Conditional rule | Generated, before | Generated, after | Runtime, before | Runtime, after |
| --- | ---: | ---: | ---: | ---: |
| `[a-z]+/\(` | 2,900 (2,755–2,986) | 1,548 (1,498–1,581) | 2,486 (2,475–2,640) | 1,147 (1,138–1,512) |
| `[a-z]+(?=\()` | 1,949 (1,879–2,004) | 769 (761–781) | 1,185 (1,157–1,197) | 712 (689–716) |
| `^\#.*` | 1,232 (1,218–1,304) | 968 (944–1,016) | 1,325 (1,266–1,352) | 704 (661–707) |
| `[a-z]+$` | 2,908 (2,821–2,935) | 1,125 (1,103–1,146) | 1,436 (1,375–1,491) | 961 (928–1,155) |
| `if\b` | 2,366 (2,282–2,544) | 1,482 (1,391–1,511) | 2,081 (2,018–2,116) | 1,328 (1,251–1,554) |
| None | 274 (271–282) | 276 (272–278) | 381 (373–391) | 380 (367–398) |

With `accel auto`, the general scan could skip repeated characters with
StringScanner, but it stopped doing so after nine short attempts. Input that
mixes 10 KB words with short tokens did not slow down without the skip.

Replacing the conditions loop in generated lexers with the interpreter was
measured and rejected. It shortened each artifact by about 40 lines, but error
recovery on the JSON example ran at 0.82× and IO input with a `^` rule at 0.70×.

## IO input loaded as a String (2026-12-24)

Scans of an IO called the buffer for each byte and could not use the loops that
read a frozen String. With `retain_input: true`, the lexer now loads a regular
file or a StringIO on the first `next_token`, freezes it, and scans it as String
input. A pipe still arrives in chunks and joins the same path once a read
returns fewer bytes than requested.

The table compares `e70ebed` with this change on the JSON example, a 150 KB
input, and Ruby 4.0.10: median and range of five alternating processes, in CPU
nanoseconds per `next_token` call, at a load average near 25.

| Mode | Input | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | --- | ---: | ---: | ---: | ---: |
| Generated | StringIO | 1,333 (1,162–1,561) | 323 (279–335) | 2,587 (2,567–3,017) | 1,056 (997–1,179) |
| Generated | String | 261 (254–269) | 257 (254–263) | 1,086 (1,038–1,151) | 1,130 (1,091–1,144) |
| Runtime | StringIO | 1,433 (1,431–1,586) | 381 (377–397) | 5,107 (4,647–5,395) | 1,685 (1,657–1,999) |
| Runtime | String | 416 (389–440) | 407 (393–422) | 1,600 (1,594–1,740) | 1,625 (1,609–1,781) |

Pipes longer than one chunk and `retain_input: false` did not change measurably.

## Constant-time `firstmatch` rules (2026-12-24)

For each rule it tried, a `firstmatch` lexer copied the input after the current
position, checked its UTF-8 characters in Ruby, and searched all of it with
`Regexp#match`. When the rule failed, it parsed the pattern again to compute the
bytes that could start a match. The time per token grew with the input length.

Input that is fully loaded now goes through one StringScanner, which matches at
the current position only. It treats `^`, `\b`, and lookbehind as the copy did.
Pipes, invalid UTF-8, `\p{...}`, and rules with captures still use the copy, but
the characters checked for one rule are not checked again for the next.

The input has 1,120 tokens in 5,280 bytes from a lexer with six rules. The table
compares `75084ce` with this change on Ruby 4.0.10: median and range of five
alternating processes, in CPU microseconds per token, at a load average near 30.

| Mode | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| Generated | 825 (816–845) | 15.8 (14.3–16.9) | 2,947 (2,886–2,999) | 13.2 (12.2–15.3) |
| Runtime | 848 (818–883) | 15.4 (12.7–16.0) | 2,902 (2,821–3,043) | 12.2 (10.4–17.1) |

Compilation dominates the YJIT time of so short an input. On 528,000 bytes the
generated lexer takes 6.8 µs per token with YJIT and 13.7 µs without it.

## Streaming buffers and large tables (2026-12-24)

With `retain_input: false`, each scanned byte called `Buffer#bytesize`,
`#getbyte`, and three helper methods. `bytesize` and `getbyte` now compute the
position themselves. Generated lexers whose tables exceed 16,384 cells called
`DFA#transition` for each byte, which searches the packed table. They now read
transition rows, which are built when a scan first enters a state. Looking up
such a row no longer calls `Comparable#between?`, which took about a tenth of
the time of a generated lexer with a `^` rule.

The table compares `f810d71` with this change on Ruby 4.0.10: median and range
of five alternating processes, in CPU nanoseconds per token, at a load average
between 5 and 28. The first two rows use the JSON example. The others add one
rule, `\p{Lu}+` or `^foo`, to four simple rules.

| Mode | Input | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | --- | ---: | ---: | ---: | ---: |
| Generated | `retain_input: false` | 1,938 (1,861–2,034) | 1,282 (1,242–1,369) | 3,449 (3,415–3,877) | 2,839 (2,796–3,429) |
| Runtime | `retain_input: false` | 2,194 (2,167–2,196) | 1,564 (1,549–1,573) | 5,364 (5,226–5,397) | 4,739 (4,672–5,354) |
| Generated, `\p{Lu}+` | String | 921 (869–1,029) | 645 (611–713) | 2,735 (2,613–2,839) | 2,301 (2,173–2,964) |
| Generated, `^foo` | String | 1,212 (1,147–1,320) | 1,036 (1,011–1,092) | 3,660 (3,544–3,839) | 3,364 (3,184–3,427) |

String input with small tables and pipes did not change measurably.

## Fast loop beside conditional rules (2026-12-24)

One rule with `^`, `$`, `\b`, lookaround, or trailing context kept a generated
lexer out of its fast `next_token` loop, so every token went through the general
interpreter. The loop now covers these lexers. A state that accepts such a rule
hands the token back to the interpreter, and left context selects the start state.

The input is 44,000 bytes from `foo e bar 123 + iffy;` lines. Each lexer adds one rule to
four simple rules. The table compares `2de6f59` with this change on Ruby 4.0.10:
median and range of five alternating processes, in CPU nanoseconds per token, at
a load average between 5 and 27.

| Rule | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| `^foo` | 765 (756–795) | 423 (414–427) | 2,763 (2,705–2,784) | 1,541 (1,519–1,561) |
| `;$` | 771 (748–775) | 446 (430–451) | 2,752 (2,747–2,793) | 1,477 (1,464–1,506) |
| `foo\b` | 1,365 (1,326–1,383) | 1,062 (1,040–1,106) | 3,899 (3,826–4,021) | 2,850 (2,788–2,869) |
| `[a-z]+(?!:)`, every word | 863 (828–1,073) | 759 (735–784) | 2,983 (2,981–3,015) | 2,314 (2,307–2,351) |
| `[a-z]+/[ ;]`, every word | 2,823 (2,778–2,923) | 2,597 (2,563–2,684) | 7,674 (7,521–7,757) | 7,071 (6,944–7,130) |

## Batches that continue after a fallback (2026-12-24)

`tokens` left its batch for good at the first token with an opaque action, and
lexers with conditional rules had no batch. The batch now hands over single
tokens and continues. One hand-over costs about as much as two to four batched tokens save, so a
credit of 32 tokens, less 4 for each hand-over, ends the batch where they are frequent.
Generated lexers also recognize `emit(:NAME, text)` with parentheses.

The table compares `b48cc80` with this change on Ruby 4.0.10: median and range of
five alternating processes, in CPU nanoseconds per token of `tokens`, at a load
average between 7 and 18. The short lines are `foo e bar 123 + iffy;`. The wide lines are
`foo ab + xyz - ab ; xyz 12 ab + xyz - ab + xyz`. Each file has 2,000 lines.

| Lexer | Lines | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | --- | ---: | ---: | ---: | ---: |
| `^foo` | short | 435 (427–441) | 338 (331–347) | 1,565 (1,553–1,574) | 971 (968–983) |
| `^foo` | wide | 364 (360–371) | 199 (191–203) | 1,394 (1,392–1,396) | 634 (624–641) |
| `;$` | short | 467 (459–477) | 347 (338–413) | 1,512 (1,505–1,523) | 1,007 (1,000–1,018) |
| `[0-9]+` with an opaque action | short | 314 (312–316) | 216 (208–227) | 1,211 (1,208–1,218) | 642 (634–650) |
| `emit(:ANY, text)` only | short | 313 (307–318) | 90 (87–91) | 1,208 (1,201–1,221) | 361 (355–362) |
| Simple actions only | short | 89 (85–90) | 89 (88–90) | 368 (362–431) | 364 (356–368) |
| `[a-z]+(?!:)`, every word | short | 752 (733–756) | 754 (734–773) | 2,387 (2,378–2,394) | 2,351 (2,345–2,390) |

`[a-z]+/[ ;]` beside `[a-z]+` did not change measurably, because every word needs a
hand-over. Neither did `foo\b`: lexers with `\b` or lookbehind track the text before each
token and still have no batch.

## Backend for large tables (2026-12-24)

`auto` weighed dense and packed bytes and picked `table` for most Unicode
lexers. Generated `table` lexers above 16,384 slots have neither the fast loop
nor batches. The table shows the median of three processes on Ruby 4.0.10 with
YJIT, in CPU nanoseconds per token of `tokens`, at a load average up to 54. The input
is 2,000 lines of `foo e bar 123 + iffy;`.

| Rules beside three simple ones | Slots | `table` | `direct` | Size, `table` | Size, `direct` |
| --- | ---: | ---: | ---: | ---: | ---: |
| 120 keywords | 21,084 | 448 | 106 | 101 KB | 109 KB |
| 480 keywords | 61,404 | 453 | 106 | 297 KB | 306 KB |
| `\p{L}+` | 69,426 | 467 | 116 | 190 KB | 207 KB |
| `[\p{L}_][\p{L}\p{N}_]*` | 74,008 | 461 | 109 | 390 KB | 220 KB |
| `\p{Lu}\p{L}*` and `\p{L}+` | 113,014 | 513 | 128 | 517 KB | 325 KB |
| `\p{Greek}+` | 4,218 | 89 | 98 | 29 KB | 32 KB |

With 1,400 keywords and Unicode identifiers (565,524 slots, one run of `tokens`), `direct` also
halved the artifact to 1.9 MB, and cut the time to the first token from 50 to 30 ms and the growth of
resident memory from 35 to 26 MB. Runtime lexers showed no difference. `auto`
now selects `direct` above the limit and keeps its cost model below it.

## Conditions in the fast loop (2026-12-25)

A generated lexer handed every match that passed a state with `^`, `$`, `\b`, or
lookaround to `next_token`, and lexers with `\b` or lookbehind had no batch. Both loops
now keep the longest match and check its conditions once. The batch also
advances the left context itself instead of calling a method for each token.

The table compares 4.0.0 with this change on Ruby 4.0.10: median and range of five
alternating processes, in CPU nanoseconds per token of `tokens`, at a load average between 2 and
6. The input is 2,000 lines of `foo e bar 123 + iffy;`. Each rule stands before four simple ones.

| Rule | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| `foo\b` | 1,004 (995–1,026) | 145 (138–164) | 2,806 (2,753–2,866) | 672 (660–690) |
| `(?<=;)foo` | 810 (785–821) | 125 (124–133) | 2,336 (2,309–2,350) | 590 (582–601) |
| `^foo` | 323 (319–328) | 87 (86–89) | 968 (965–974) | 419 (414–429) |
| `;$` | 335 (312–360) | 86 (84–90) | 994 (958–1,276) | 421 (414–474) |
| `[a-z]+(?!:)` | 830 (817–1,010) | 150 (144–153) | 2,586 (2,550–2,619) | 585 (579–588) |
| `[a-z]+/[ ;]` | 2,669 (2,584–2,716) | 2,566 (2,537–3,637) | 6,695 (6,694–7,475) | 6,700 (6,636–6,954) |
| `foo` | 75 (74–149) | 75 (73–151) | 357 (352–384) | 356 (355–372) |

Trailing context stays in the general scan, because a shorter text can win with it.

Standalone lexers have no fast loop with `table`. With the last lexer, `direct` takes 284
(283–287) instead of 394 (388–397) nanoseconds with YJIT and 1,257 (1,247–1,266) instead of 1,614
(1,585–1,695) without it. The file grows from 164 to 168 KB. `auto` now selects `direct` for them.

The native adapter no longer extends each lexer that has the generated loop. On JSON,
`next_token` takes 218 (216–220) instead of 309 (304–313) nanoseconds with YJIT, and `tokens` stays at 52.

## Trailing context in the fast loop (2026-12-25)

A generated lexer handed every match that passed a state with trailing context to the general
scan. The loops now finish such a match in a generated method that uses the same tables. It looks at the
context only where the next byte can start it, and keeps the longest text with its
context. After 64 bytes of context in one match, the general scan takes over, because it
reads overlapping contexts once. Contexts that contain anchors, `\b`, or lookaround also stay there.

The setup is the one above, with 4.1.0 as the base, at a load average between 20 and 45.

| Rule | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| `[a-z]+/[ ;]` | 2,933 (2,769–3,012) | 157 (144–166) | 7,338 (6,725–7,685) | 618 (613–648) |

The artifact of this lexer grows from 21.8 to 25.5 KB. Lexers without trailing context do not change.
With `[a-z]+/[a-z]*;` and words of 1,000 to 8,000 letters, both versions take the same, linear time.

## Trailing context in runtime lexers (2026-12-25)

The scan that checks only the last accepting state also gave up where trailing context could start.
It now compares each such body itself. After 256 bytes of context in one token, the general
scan takes over, so the time stays linear in the length of a word.

Times are nanoseconds for each token with `tokens` on one lexer with a rule for `[a-z]+` as well: the median
(range) of five alternating processes, at a load average between 20 and 32.

| Rule and input | Before | After |
| --- | ---: | ---: |
| `[a-z]+/[ ;]`, 6 letters, YJIT | 4,986 (4,727–6,248) | 950 (889–1,070) |
| `[a-z]+/[ ;]`, 6 letters, no JIT | 17,763 (14,815–20,383) | 4,282 (3,883–4,396) |
| `[a-z]+/[a-z]*;`, 12 letters and `;`, YJIT | 18,028 (16,382–18,544) | 4,108 (3,892–4,496) |
| `[a-z]+/[a-z]*;`, 40 letters without `;`, YJIT | 54,772 (51,261–66,721) | 59,874 (54,557–76,432) |

The last row passes the limit in each word, so it pays for both scans.

## Parallel scans on separate slices (2026-12-25)

`benchmark/parallel_lexing.rb` stopped loading when the examples moved to rule files in 4.0.0.
It works again and shows that 4.0.0 made serial scans about six times faster, but not the workers.
From then on, `parallel_tokens` took longer than `tokens` for most lexers.

Workers now call `tokens` on their own slice when no match depends on text around it, and lexers with
a fast serial loop that cannot do this stay serial. All runs use Ruby 4.0.10 on arm64-darwin25 with
8 performance cores, at a load average between 8 and 13. Other programs used some of the cores.

The benchmark with four workers and YJIT, as the median of seven runs (range) in milliseconds. The middle one of three processes:

| Scan | Before | After |
| --- | ---: | ---: |
| `tokens` | 19.4 (18.1–20.6) | 19.6 (18.9–20.3) |
| `parallel_tokens` | 48.0 (42.8–55.3) | 9.6 (7.8–24.5) |

The same lexer by input size after the change, as the median in milliseconds:

| Input | JIT | `tokens` | 2 workers | 4 workers | 8 workers |
| --- | --- | ---: | ---: | ---: | ---: |
| 256 KB | YJIT | 3.7 | 2.2 | 2.0 | 1.6 |
| 1 MB | YJIT | 14.0 | 8.6 | 5.6 | 5.2 |
| 8 MB | YJIT | 121.5 | 75.3 | 48.9 | 43.1 |
| 1 MB | none | 72.1 | 38.3 | 20.9 | 15.5 |
| 8 MB | none | 592.3 | 314.0 | 167.5 | 108.0 |

Struct tokens work the same way, but each worker reads its range of the whole input, so that locations
stay correct. A lexer like the TOML one with 96,000 tokens and four workers, as the median of five runs in
milliseconds from one process each, at a load average of about 12:

| Tokens | JIT | `tokens` | `parallel_tokens`, before | `parallel_tokens`, after |
| --- | --- | ---: | ---: | ---: |
| `:struct` | YJIT | 195 | 300 | 85 |
| `:struct` | none | 307 | 482 | 121 |

About 27,800 comparisons with random rules and inputs found no difference from a serial scan. Workers
returned the tokens in about 2,200 of them. The others used a serial scan or ended in the same lexical error.

## Fast loop for large tables (2026-12-26)

Generated `table` lexers above 16,384 slots had neither the fast loop nor batches, because the loop
copies all rows first. It can also read the rows that a scan builds when it enters a state. Such rows
already existed for the general scan, so memory does not grow. Ten of 23 lexers imported from
public flex scanners have tables above the limit.

The table compares `a83f1c2` with this change on Ruby 4.0.10: median and range of five alternating
processes, in CPU nanoseconds per token, at a load average between 30 and 46. The keyword lexer has 120
keywords beside `[a-z]+`. Thrift and libpcap are imported scanners that read 30 KB of flex source.

| Lexer and method | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| Keywords, `tokens` | 558 (486–667) | 153 (116–173) | 2,367 (2,229–2,469) | 590 (548–686) |
| Keywords, `next_token` | 534 (459–632) | 342 (335–370) | 2,549 (2,187–2,720) | 1,590 (1,525–1,764) |
| `\p{L}+`, `tokens` | 540 (519–707) | 171 (143–193) | 2,425 (2,300–2,524) | 569 (551–654) |
| `\p{L}+`, `next_token` | 575 (533–660) | 377 (341–397) | 2,397 (2,087–2,670) | 1,684 (1,623–1,841) |
| Thrift, `tokens` | 722 (646–847) | 142 (125–163) | 1,479 (1,392–1,632) | 502 (471–583) |
| Thrift, `next_token` | 539 (491–658) | 345 (274–370) | 1,518 (1,427–1,593) | 1,167 (1,013–1,206) |
| libpcap, `tokens` | 770 (632–799) | 213 (186–275) | 1,389 (1,368–1,608) | 524 (493–595) |
| libpcap, `next_token` | 736 (623–832) | 300 (280–410) | 1,476 (1,381–1,544) | 1,083 (1,001–1,224) |

Copying every row was about a tenth faster still, but a lexer with 272,840 slots would then hold 2 MB.
`direct` stays the choice of `auto` for these tables.

## Smaller search for ordered rules (2026-12-26)

`flexr export` proves that ordered rules select the same tokens as the lexer, and repeats the proof
after each repair. A Soufflé scanner needs 74 proofs. Nearly all the time went to hashing search
positions, which held a slot for every rule, even for rules that the first byte had ruled out. Now:

- A position holds only rules that can still win. A finished match drops every later rule.
- Steps that read no byte are followed once per position, not once per byte.
- Bytes that lead to the same position are merged before the position is built.
- The ordered side no longer builds a DFA, because the proof reads only its instructions.

CPU seconds for `flexr export --to rouge` on Ruby 4.0.10 without YJIT, `1134c98` against this change:

| Lexer | Before | After | Runs |
| --- | ---: | ---: | --- |
| bison_code | 1.18 | 0.64 | median of 3, alternating |
| Thrift (refused) | 2.16 | 0.44 | median of 3, alternating |
| jq (refused) | 30.65 | 4.85 | median of 3, alternating |
| Kconfig | 52.0 | 6.9 | 1 |
| Soufflé | 274.0 | 19.2 | 1 |

The proof then also stopped at the first state that differs, instead of comparing every state first. The
refused jq export went from 4.87 to 1.54 seconds (median of 3, alternating). The others changed little.

All 93 exports of the examples and test lexers were byte-identical, including the error messages. About
850 comparisons of random rule files gave the same status, input, and rule numbers.

## Faster compilation of word boundaries (2026-12-26)

`\b` follows the word character before the token, so its automaton has 323 left contexts. The compiler
derived every rule in every context, about a million derivatives for twenty keywords. A derivative
depends only on which lookbehinds hold, so contexts that agree on that now share it. The condition of
a skipped `\b` is also derived only for bytes that the next part of the rule accepts. `firstmatch`
built the same boundary automaton twice for each rule and now builds it once for each lexer.

CPU milliseconds of `compile!` on Ruby 4.0.10 without YJIT, `97a239a` against this change: median and
range of five alternating processes. Both lexers also have `/[a-z]+/` and a rule that skips spaces.

| Lexer | Backend | Before | After |
| --- | --- | ---: | ---: |
| `/\bif\b/` | `table` | 271 (242–283) | 174 (157–210) |
| `/\bif\b/` | `firstmatch` | 673 (634–717) | 360 (332–390) |
| 20 keywords with `\b` | `table` | 1,741 (1,594–1,850) | 246 (225–279) |
| 20 keywords with `\b` | `firstmatch` | 10,296 (9,647–11,512) | 534 (470–578) |

For 279 random lexers with `\b`, lookaround, and trailing context, the automata, instructions, and
diagnostics were identical before and after.

## Shared Unicode classes in first-match rules (2026-12-26)

`firstmatch` prepares each rule on its own. It split `\p{L}` into byte sequences again for every rule,
and built the automaton of an equal lookaround again. Rules of a lexer now share both.

CPU milliseconds of `compile!` for 20 keywords, `/[a-z]+/`, and a rule that skips spaces, on Ruby 4.0.10
without YJIT, `22546fd` against this change: median and range of five alternating processes. Other
programs kept the machine busy (load average about 40), so compare the ratios.

| Rule for each keyword | Before | After |
| --- | ---: | ---: |
| `/if(?!\p{L})/` | 6,672 (6,062–6,861) | 496 (468–526) |
| `/(?<=\P{L})if/` | 7,428 (6,747–7,576) | 662 (576–678) |
| `/if\p{L}*/` | 5,323 (4,889–5,510) | 1,923 (1,713–1,998) |

For 211 random lexers, most of them `firstmatch` with Unicode classes and lookaround, the automata,
instructions, and diagnostics were identical before and after.

## First-match rules by first byte (2026-12-26)

For each token, `firstmatch` tried every rule in order until one matched. The compiler now records, for
each character class, the rules whose automaton can start with it. The runtime tries only those. It
still tries every rule before a non-ASCII byte, on input that is not fully loaded, and under
`max_steps`. Rules such as `/ß/i` are always tried, because Ruby also matches `ss` for them.

US-ASCII input took the path that copies the rest of the input for each rule. It now uses the
StringScanner, as UTF-8 does. In one run without YJIT, 28 keywords took 6 µs per token instead of 130.

CPU nanoseconds per token on Ruby 4.0.10, `ea771ca` against this change: median and range of five
alternating processes at a load average near 35. The input has 3,000 words in UTF-8. The lexers also
have `/[a-z]+/` and a rule that skips spaces.

| Rules | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| 10 keywords | 7,808 (7,741–8,929) | 2,151 (1,866–2,417) | 14,074 (13,556–14,301) | 5,030 (4,597–5,997) |
| 40 keywords | 23,730 (22,601–26,158) | 2,320 (2,174–3,143) | 42,160 (39,337–42,948) | 5,343 (5,201–6,554) |
| 10 keywords with `\b` | 34,633 (30,718–35,373) | 5,671 (5,593–5,860) | 59,252 (53,149–62,473) | 10,473 (9,337–10,985) |

Creating a lexer for a two-word input was not slower. A generated file with five rules grew by 115
bytes. About 1,300 random lexers on 10,000 inputs gave the same tokens and errors, except that a rule
that cannot match no longer raises a size limit or encoding error, and that some lookbehind rules no
longer raise `NoMethodError`.

## Named captures read on demand (2026-12-26)

A lexer with named captures updated tag registers for each byte of each token, and could not use the
fixed-source loop. The scanners now record only the winning pattern, and `captures` matches the body
again. The [implementation note](implementations/20261124_tagged_capture_programs.md) describes when
a tagged automaton does that instead of Ruby.

CPU nanoseconds per token on Ruby 4.0.10, `a2e5149` against this change: median and range of five
alternating processes at a load average between 20 and 70. The input has 8,000 tokens. One rule has
two groups, its action reads both, and it matches about a fifth of the words.

| Lexer | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| Generated, `tokens` | 1,724 (1,663–1,761) | 629 (600–732) | 4,165 (3,958–4,249) | 1,891 (1,881–1,997) |
| Runtime, `tokens` | 4,844 (4,767–5,164) | 1,103 (988–1,118) | 12,886 (12,111–13,433) | 2,322 (2,211–2,622) |

Runtime lexers without captures now also assign the empty capture for each token. Alone in a process,
their median changed from 491 to 479 nanoseconds with YJIT and from 2,101 to 2,174 without, with
overlapping ranges in seven runs. Skipping the assignment left the capture of the previous token in
place, so it stays.

About 150 random lexers gave the same tokens and captures in nine modes, except where the old
registers were wrong: `/(?<y>b)+cc?/` captured `bc` in `bbbcc`. Tagged automata agreed with Ruby on
about 7,200 random regexps.

## Fast loops for lexers with named captures (2026-12-26)

One rule with named captures kept the whole lexer out of the generated `next_token` loop and the token
batches, because the scanners recorded groups. If the lexer also had a rule with a condition, such as
`^#.*`, it also left the scan that checks only the last accepting state. Captures are now read on
demand, so all three paths accept these lexers and only pass on the winning pattern.

CPU nanoseconds per `next_token` with YJIT on Ruby 4.0.10, `b52d540` against this change: median and
range of five alternating processes at a load average near 20. The input has 8,000 words. The capture
rule, `(?<k>[a-z]+)=(?<v>[0-9]+)`, never wins.

| Other rule | Generated, before | Generated, after | Runtime, before | Runtime, after |
| --- | ---: | ---: | ---: | ---: |
| `^\#.*` | 4,324 (4,227–4,544) | 272 (265–293) | 2,641 (2,525–2,730) | 901 (880–952) |
| `;$` | 4,524 (4,264–4,681) | 308 (302–324) | 3,307 (3,137–3,587) | 987 (883–1,041) |
| `x(?!y)` | 7,049 (6,956–7,169) | 337 (333–364) | 3,981 (3,696–4,067) | 1,124 (1,069–1,210) |
| `x+/y` | 8,194 (7,983–8,293) | 339 (333–352) | 8,142 (7,873–8,347) | 1,435 (1,423–1,640) |
| `\bx\b` | 7,811 (7,760–8,233) | 914 (898–957) | 7,451 (7,276–8,245) | 1,964 (1,879–2,615) |

Generated lexers without captures did not change. A runtime lexer with `^#.*` and no captures, alone in
a process, went from 589 to 603 nanoseconds, because its scan now also stores the empty capture.
About 180 random lexers gave the same tokens and captures in nine modes.

## Fast loops for more features (2026-12-26)

The generator left out the generated `next_token` loop and the token batches if any rule used an EOF
action, a keyword table, a channel, `more`, `less`, `scan_until`, `push_input`, or `delegate`. The loop
already returned to the general path where one of these changes the scan, so the generator now keeps it.
Batches also accept lexers with EOF actions and look up keywords themselves.
`match: :shortest` states still need the general path.

CPU nanoseconds per token with YJIT on Ruby 4.0.10, `cdb64ae` against this change: median and range of
five alternating processes at a load average near 35. The input has 8,000 words. The lexer has a word
rule, a rule that skips spaces, and one rule or table with the feature, which the input does not use.

| Feature | `tokens`, before | `tokens`, after | `next_token`, before | `next_token`, after |
| --- | ---: | ---: | ---: | ---: |
| None | 136 (130–165) | 142 (138–153) | 289 (288–313) | 301 (297–309) |
| EOF action | 815 (781–981) | 118 (113–125) | 858 (795–940) | 383 (361–425) |
| Keyword table | 1,074 (1,022–1,248) | 133 (131–160) | 1,021 (1,006–1,298) | 353 (345–361) |
| Channel | 870 (772–940) | 543 (518–584) | 636 (619–662) | 454 (440–515) |
| `more` | 799 (788–889) | 147 (138–156) | 775 (726–842) | 295 (287–356) |
| `less` | 860 (791–905) | 146 (119–155) | 800 (762–828) | 299 (288–343) |
| `scan_until` | 817 (784–968) | 120 (112–132) | 841 (774–890) | 339 (337–423) |
| `push_input` | 818 (754–886) | 123 (111–128) | 810 (765–881) | 347 (330–368) |
| `delegate` | 913 (844–1,111) | 127 (123–132) | 862 (823–869) | 426 (366–484) |

About 830 random lexers with these features gave the same tokens, locations, states, and errors as the
runtime lexer and as `cdb64ae`. Among 25 scanners of open source projects imported from flex, 18 have an
EOF action, `more`, or `less`, and so left the fast loop before.

## Fast loop for `after_token:` and `reject!` (2026-12-26)

Only the winning rule of a state depends on the previous token, so the generated loop now has one
table of winners for each kind of previous token. Lexers that also have trailing context keep the
general path. `reject!` finds its candidates after the first match, so the loop needed no change.
Neither uses token batches, because both observe each action.

CPU nanoseconds per `next_token` on Ruby 4.0.10, `6a730c8` against this change: median and range of
five alternating processes at a load average near 25. Each lexer has a word rule, a rule that skips
spaces, and one more rule that the 8,000 words do not match.

| Other rule | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| No feature | 272 (269–285) | 275 (266–278) | 1,460 (1,426–1,507) | 1,461 (1,436–1,476) |
| `not_after_token:` | 497 (484–507) | 358 (353–374) | 2,196 (2,184–2,259) | 1,676 (1,645–1,685) |
| `reject!` | 832 (813–840) | 685 (675–701) | 2,641 (2,607–2,704) | 2,265 (2,203–2,319) |

About 530 random lexers with filters matched `6a730c8` and the runtime lexer. About 470 with `reject!`
matched the runtime lexer. Three of them differed from `6a730c8`, where a token had the channel of the
rejected rule.

## Fast loop for shortest-match states (2026-12-26)

A generated lexer with a `match: :shortest` state had no generated `next_token` loop, also for its other
states. The loop now stops at the first match if the current state is a shortest-match state. Lexers that
also have trailing context keep the general path, and shortest-match lexers do not use token batches.

CPU nanoseconds per `next_token` on Ruby 4.0.10, `523dc25` against this change: median and range of
five alternating processes at a load average near 24. The input has 9,000 tokens, of which two thirds are
words in the `BODY` state, whose action calls `less`.

| `BODY` state | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| Shortest match | 1,423 (1,404–1,568) | 426 (412–429) | 4,426 (4,305–4,647) | 1,614 (1,598–1,625) |
| Longest match | 418 (412–434) | 417 (417–429) | 1,638 (1,596–1,645) | 1,628 (1,596–1,663) |

About 760 random lexers with shortest-match states matched `523dc25` and the runtime lexer.

## Fast loop under indentation (2026-12-26)

Indentation wraps `next_token` and reads what the action hooks record, so the generated loop can run
inside it without a change. The wrapper itself used `loop`, whose block cost about 60 ns per token with
YJIT; it now uses `while`. Indentation lexers do not use token batches.

CPU nanoseconds per `next_token` on Ruby 4.0.10, `6f372bb` against this change: median and range of
five alternating processes at a load average between 13 and 24. The input has 1,500 lines of four words
at up to four levels.

| Lexer | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| With `%indentation` | 455 (448–474) | 318 (312–342) | 1,800 (1,776–1,891) | 1,360 (1,352–1,421) |
| Same rules without it | 234 (232–243) | 234 (232–235) | 1,237 (1,231–1,247) | 1,245 (1,236–1,271) |

About 1,100 random indentation lexers matched `6f372bb` and the runtime lexer.

## Token batches for lexers with channels (2026-12-26)

`tokens` left its batch at every rule on another channel, and did not start one, because the channel
module overrides two of the methods that a batch checks. `tokens` returns only the default channel, so
a batch can drop the other tokens like skipped text if their actions only emit. Struct tokens carry them
as trivia, so there `next_token` still handles each one. `Channels#next_token` also used `loop`; it now
uses `while`.

CPU nanoseconds per returned token on Ruby 4.0.10, `1fccf66` against this change: median and range of
five alternating processes at a load average near 20. The input has 1,500 lines of four words and a
comment on another channel.

| Lexer and method | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| Generated, `tokens` | 620 (597–636) | 132 (127–139) | 2,167 (2,113–2,216) | 663 (587–684) |
| Generated, `next_token` | 495 (486–511) | 389 (387–399) | 2,117 (2,106–2,138) | 2,034 (1,978–2,048) |
| Runtime, `tokens` | 880 (863–902) | 199 (193–215) | 3,146 (3,141–3,175) | 875 (852–897) |
| Runtime, `next_token` | 708 (685–720) | 590 (566–598) | 3,126 (3,097–3,162) | 3,050 (2,979–3,064) |

About 690 random lexers matched `1fccf66` and the runtime lexer. Locations, trivia, and parallel tokens
also matched for array, struct, and yield tokens.

## Case-insensitive firstmatch rules (2026-12-29)

`firstmatch` had no ordered instructions for a rule with `/i`, because Ruby can match one character as
several there, such as `ß` as `ss`. Such a rule kept the whole lexer from the generated tables, and on a
stream it read the rest of the input when it did not match. The parser now tells which rules can take
part in such a match. The others get instructions and tables like a rule without `/i`.

CPU nanoseconds per token on Ruby 4.0.10, `ce9feb5` against this change, at a load average near 30:
median and range of five alternating processes without JIT, and of three with YJIT. The input is 26 KB of
SQL, and the generated lexer has 12 keywords with `/i`.

| Input | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| String | 1,130 (1,020–1,360) | 130 (120–130) | 3,080 (2,780–3,350) | 470 (440–580) |
| Stream | 8,370 (7,960–9,150) | 9,430 (8,810–10,520) | 11,080 (9,570–11,920) | 12,160 (11,370–14,640) |

A stream is slower because the instructions decide byte by byte when to stop reading. About 1,200 random
rules gave the same tokens as Ruby for a String and for a stream in chunks of one byte, in runtime and
generated lexers.

## Tables for rules that match a ligature (2026-12-29)

A rule such as `/first/i` still kept a generated `firstmatch` lexer from its tables, because Ruby also
matches `ﬁrﬆ` for it. Only the 104 characters with a multi-character case fold can match that way. The
lexer now looks for them once in each input and uses the tables if there are none.

CPU nanoseconds per token on Ruby 4.0.10, `a187bb8` against this change, at a load average near 25: median
and range of five processes. The input is 26 KB of SQL, and the lexer has five keywords with `/i`, among
them `first` and `distinct`. The other two inputs end each line with `é` or `ß`.

| Input | YJIT, before | YJIT, after | No JIT, before | No JIT, after |
| --- | ---: | ---: | ---: | ---: |
| ASCII | 880 (860–900) | 130 (120–140) | 2,830 (2,720–2,990) | 470 (460–520) |
| With `é` | 1,100 (1,080–1,110) | 170 (160–170) | 3,390 (3,140–3,760) | 520 (510–670) |
| With `ß` | 1,120 (1,090–1,190) | 950 (930–990) | 2,980 (2,770–3,190) | 2,740 (2,710–2,790) |

The last input still tries the rules in order. Streams with `retain_input: false` do not use the tables.

## Unicode classes in firstmatch lexers without tables (2026-12-29)

For a rule with `\p{...}` or `[[:...:]]`, `firstmatch` translates the regexp so that the classes use the
Unicode version of flexr. It matched that regexp against a copy of all remaining input for each token, so
the time grew with the square of the input. It now gives the translated regexp to the StringScanner that
the other rules use.

CPU microseconds per token on Ruby 4.0.10 without YJIT, `7e5df23` against this change: median of three
processes. The machine was busy, with a load average between 30 and 80. The rules are `/if|then/`,
`/\p{L}+/`, `/[0-9]+/`, `/\s+/` and `/./`, and the lexer is a class without generated code.

| Input | Before | After |
| --- | ---: | ---: |
| 4.4 KB | 10.8 | 1.6 |
| 18 KB | 20.1 | 1.5 |
| 70 KB | 60.8 | 1.5 |

## Errors in streams (2026-12-29)

`LexError#continuation` needs a search through the DFA. For a String it ran only when it was read, but for a
stream it ran for each error, because later reads can discard the bytes. Only the first part of the search
reads the input: it follows the matched prefix. The lexer now does that part at once and the rest on demand.

CPU milliseconds per error on Ruby 4.0.10 without YJIT, `0d89144` against this change, at a load average near
30: median and range of five alternating processes. The input is a pipe of 400 bytes with 50 unmatched `!`,
read with `retain_input: false`. The `on_error` handler returns `:skip` and does not read the error.

| Rule | Before | After |
| --- | ---: | ---: |
| `/\p{L}+/` | 230 (227–233) | 0.07 (0.05–0.09) |
| `/[a-z]+/` | 0.55 (0.51–0.58) | 0.03 (0.03–0.04) |

A handler that reads `continuation` still pays for the search.
