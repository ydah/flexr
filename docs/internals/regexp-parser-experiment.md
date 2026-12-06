# regexp_parser scanner experiment

The [experimental Flexr scanner](../../benchmark/regexp_parser_scanner.rb)
uses lexical states for nested sets and scoped spacing. It tracks capture
counts for numeric escape classification and conditional depths for branch
separators. The comparator reads the property alias data from the released
`regexp_parser` gem. Flexr still handles token boundaries, normalization of
alias spelling, negation, and token emission.

The comparator targets `Regexp::Scanner.scan` from
[`regexp_parser` 2.13.4](https://rubygems.org/gems/regexp_parser/versions/2.13.4).
It compares each token's type, name, text, encoding, and half-open character
offsets.

## Reproduce

Download the [v2.13.4 tag](https://github.com/ammar/regexp_parser/tree/v2.13.4)
for its specs. The released gem supplies the Ragel-generated scanner.

```sh
curl -fL https://codeload.github.com/ammar/regexp_parser/tar.gz/refs/tags/v2.13.4 -o /tmp/regexp_parser-v2.13.4.tar.gz
shasum -a 256 /tmp/regexp_parser-v2.13.4.tar.gz
tar -xzf /tmp/regexp_parser-v2.13.4.tar.gz -C /tmp
gem install 'regexp_parser:2.13.4' 'leto:2.4.0' 'regexp_property_values:1.5.2' 'rspec:3.13.2' 'warning:1.6.0'
ruby -Ilib benchmark/regexp_parser_parity.rb /tmp/regexp_parser-2.13.4 spec/scanner
ruby -Ilib benchmark/regexp_parser_parity.rb /tmp/regexp_parser-2.13.4
```

The archive SHA-256 is
`90f1a11bede6126b21d052ff16c89548a006fa9a2f50b124a7035f26d419d12b`.

RSpec runs the upstream examples with the released scanner. An observer
records main-Ractor requests, including requests from the upstream lexer
and parser specs. The comparator replays requests keyed by source bytes,
encoding, Regexp flags, and the `options:` argument.

## Results

Ruby 4.0.10, `regexp_parser` 2.13.4.

| Upstream suite | Passing RSpec examples | Unique requests | Exact before | Exact now | Token differences | Upstream errors |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `spec/scanner` | 821 | 552 | 239 | 460 | 0 | 92 |
| `spec` | 2,116 | 1,617 | 520 | 1,525 | 0 | 92 |

Every previously exact request remains exact. The prototype also rejects
all requests for which the released scanner raises. Error classes and
messages, callbacks, reentrant calls, and other Ractors remain outside
the comparison.

## Scanner timing

The full batch contains 1,525 successful requests and 23,446 tokens. The
shared subset contains the 520 requests that the prototype at `33b2604`
handled. Each cell reports the median on Apple Silicon macOS across five
alternating groups with three warm scans per group. Every timed run returned the same tokens.

| Ruby 4.0.10 engine | Released scanner, full batch | Flexr, full batch | Previous Flexr, shared subset | Current Flexr, shared subset |
| --- | ---: | ---: | ---: | ---: |
| Interpreter | 29.1 ms | 759.8 ms | 374.2 ms | 497.5 ms |
| YJIT | 4.6 ms | 354.0 ms | 229.7 ms | 301.2 ms |
| ZJIT | 16.9 ms | 542.9 ms | 367.9 ms | 455.6 ms |

The current prototype recognizes more inputs and takes longer on the
shared subset. On the interpreter, the released scanner allocates
38 objects per request across the full batch. Flexr allocates 318.
The corresponding process CPU medians are 23.7 ms and 709.2 ms.
The experiment establishes token coverage for the pinned requests.
