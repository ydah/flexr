# Parse escaped punctuation and regexp intervals

ASCII punctuation escaped with a backslash matches the punctuation
itself. The regexp parser also distinguishes braces in a valid interval
from literal braces. An interval such as `{,3}` has a lower bound of zero.

On Ruby 4.0.10, the change accepts 151 more regexps from the 8,360 measured
Rouge 5.1.0 rule entries. Every previously accepted entry is still
accepted. Each newly accepted regexp compiled to a DFA and agreed with
Ruby on sampled complete matches. The 97,751 probes covered ASCII bytes,
regexp source fragments, and representative DFA paths.

```sh
bundle exec rspec spec/regexp_literal_compatibility_spec.rb
```
