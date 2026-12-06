# Certify a generated lexer

A certificate records which specification produced a generated lexer and
which checks passed. A consumer can replay those checks before trusting a
committed or published artifact.

## Generate and certify

Run the commands from the root of a Git repository. Save this specification
as `calc.flexr.rb` and commit it.

```ruby
require "flexr"

class Calc < Flexr::Lexer
  rule(/[ \t\n]+/, skip: true)
  rule(/[0-9]+/, emit: :NUMBER)
  rule(/[a-z]+/, emit: :NAME)
  rule(/[-+*\/]/, emit: :OP)
end
```

```sh
git add calc.flexr.rb
git commit -m "Add calculator lexer"
```

Then change the number rule to accept a decimal part, generate the lexer, and
certify it against the committed version:

```ruby
rule(/[0-9]+(\.[0-9]+)?/, emit: :NUMBER)
```

```sh
flexr generate calc.flexr.rb -o calc.rb
flexr certify calc.flexr.rb --artifact calc.rb --baseline HEAD -o calc.cert.json
```

Both commands exit with status 0. Certification executes the specification's
actions on skeleton inputs, so certify only code you trust.

## Read the certificate

The certificate is JSON with these top-level fields:

```text
schema spec artifact spec_digest artifact_digest payload_digest flexr_version unicode_version capabilities coverage parity baseline
```

Print the checks that it records:

```sh
ruby -rjson -e 'cert = JSON.parse(File.read("calc.cert.json"))
puts cert["coverage"].to_json
puts cert["parity"].to_json
puts cert["baseline"]["states"].map { |s| s.slice("state", "status", "input") }.to_json'
```

```text
{"covered":14,"total":14,"uncovered":[]}
{"modes":["runtime","generated","standalone"],"compared":15,"matched":15,"mismatches":[]}
[{"state":"initial","status":"different","input":"0.0"}]
```

- `coverage` counts the DFA transitions that skeleton inputs exercise.
- `parity` compares those inputs in runtime, generated, and standalone mode.
- `baseline` stores the resolved commit SHA and the comparison with that
  commit. The comparison records the decimal edit as a difference.

Omit `--baseline` to certify without a comparison. Without `-o`, the
certificate is written to standard output.

## Verify before use

```sh
flexr certify --verify calc.cert.json
```

```text
Certificate verified.
```

Verification recomputes the digests, regenerates the artifact, and repeats
the comparisons. If any input changed, it exits with status 1. After a local
edit to `calc.rb`, it prints:

```text
error: artifact digest differs
```

An edited specification prints `error: specification digest differs`.

The certificate has no timestamp or signature. To publish it, sign its exact
bytes with your release key and verify that signature before replaying the
checks. See [Verify a generated artifact](../reference/cli.md#verify-a-generated-artifact)
for an OpenSSL example and the artifacts that can be certified.
