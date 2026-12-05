# JavaScript target

The [ECMAScript lexer module decision](../adr/20261205_generate_ecmascript_lexer_modules.md)
defines the distribution format. The
[portable specification decision](../adr/20261205_define_portable_specification_subset.md)
defines the token contract.

## Runtime

The generator writes packed byte transition tables and preserves ordered
acceptances, start contexts, and end predicates. The scanner ranks body and
trailing matches with the same priority and declaration order as Ruby.
Shortest-match states select the first eligible body length.

The module lowers supported string operations to value operations. An
uppercase expression uses a scalar mapping recorded when the module is
generated. Float conversion and byte slicing act on the matched input.
A symbol, large integer, or invalid UTF-8 byte slice has a distinct
JavaScript representation.

The scanner reuses DFA continuations and lookahead results by state and byte
offset. The cache is disabled when counting steps or checking a cancellation
signal. Input with explicit size limits uses cached continuations when the
remaining input fits within both limits.

## Conformance

```sh
bundle exec rake js:conformance
flexr skeleton examples/json/lexer.flexr.rb --verify --targets ruby,js
```

The harness compares token kinds, byte ranges, decoded text, values, channels,
leading trivia, errors, and final lexical states. It runs skeleton inputs,
two corpus files per example, and 500 seeded mutations per example in the
`raise`, `token`, and `panic` modes.

Ruby 4.0.10 and Node.js 26.13.1 matched all runs on the four example specs.

| Specification | Matching runs |
|---|---:|
| JSON | 2,001 |
| TOML | 2,808 |
| GraphQL | 2,235 |
| SQL | 11,547 |

## Scan measurements

Node.js 26.13.1 scanned the fixed inputs in `benchmark/run.rb` on an Apple
M4 Pro. Each case ran three warmups and seven measured scans. The scan
includes lexer construction and token collection. The full token stream
for each input matched the generated Ruby lexer.

| Input | Bytes | Tokens | Median (ms) | Range (ms) |
|---|---:|---:|---:|---:|
| JSON | 140,000 | 50,000 | 21.21 | 18.04–28.81 |
| TOML | 160,000 | 30,000 | 13.49 | 12.39–16.50 |
| GraphQL | 320,000 | 120,000 | 34.19 | 29.14–40.29 |
| SQL | 390,000 | 90,000 | 31.92 | 29.70–43.59 |

A separate Node CPU profile of GraphQL attributed the most samples in the
generated module to DFA scanning, token construction, and acceptance
selection. For a DFA with rules `/a+b/` and `/a/`, repeated `a` inputs of
25,000, 50,000, and 100,000 bytes took median times of 7.75, 15.83, and
32.15 ms. Every input emitted one token per byte.
