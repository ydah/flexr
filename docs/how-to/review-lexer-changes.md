# Review lexer changes

Compare an edited specification with the version in a Git commit. Flexr
reports the shortest input where the versions select a different match or
action effect, so a reviewer can see the effect of a rule change.

## Commit a specification

Run these steps in a Git repository. Save the specification as
`calc.flexr.rb` and commit it.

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
flexr diff --base HEAD calc.flexr.rb
```

```text
state initial:
  no change
```

The command exits with status 0.

## Compare an edit

Change the number rule to accept a decimal part:

```ruby
rule(/[0-9]+(\.[0-9]+)?/, emit: :NUMBER)
```

```sh
flexr diff --base HEAD calc.flexr.rb
```

```text
state initial:
  "0.0" at byte 0
  left  :NUMBER("0") (1 byte, rule 1)
  right :NUMBER("0.0") (3 bytes, rule 1)
```

The command exits with status 1. `left` is the specification in the named
commit and `right` is the file in the working tree. `"0.0"` is the shortest
input whose first token differs: the committed lexer reads one byte as a
number, and the edited lexer reads three. Rules are numbered from zero in
declaration order.

## Paste the report into a review

```sh
flexr diff --base HEAD calc.flexr.rb --format markdown
```

````text
### Lexer behavior

    state initial:
      "0.0" at byte 0
      left  :NUMBER("0") (1 byte, rule 1)
      right :NUMBER("0.0") (3 bytes, rule 1)
      left rule at line 5
      right rule at line 5
````

The Markdown report adds the source line of each selected rule. Use
`--format json` when a script needs the witness, offsets, and effects.

## Compare with a branch

Pass any revision Git can resolve, such as `origin/main` or a commit SHA.
Fetch it first in a shallow CI checkout.

```sh
git fetch origin main
flexr diff --base origin/main calc.flexr.rb --format markdown
```

An unknown revision stops the command with status 2:

```text
error: cannot resolve Git revision "nosuchref"
```

Status 2 also means that Flexr could not establish equality. For example,
when a Ruby action decides the token at runtime, the report shows
`inconclusive (a winning rule has an opaque action)`. Rules that use `emit:`
and `skip:` give the comparison statically known actions. See
[Compare lexer specifications](../reference/cli.md#compare-lexer-specifications)
for the comparison rules and JSON fields.
