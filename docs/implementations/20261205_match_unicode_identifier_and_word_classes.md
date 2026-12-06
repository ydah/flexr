# Match Unicode identifier and word classes

`\p{XID_Start}` and `\p{XID_Continue}` use the derived properties
from the vendored UCD. `\p{Word}` and `[[:word:]]` use Alphabetic,
Mark, Decimal_Number, Connector_Punctuation, and Join_Control. Binary
POSIX word matching uses ASCII letters, digits, and underscore.

Ruby 4.0.10 matched these Unicode tables for every scalar value.
Binary POSIX word also matched Ruby for all 256 byte values.

On Ruby 4.0.10, these classes recover 32 of the 764 rejected Rouge 5.1.0
rule entries on the Unicode 17 branch. All 7,596 previously accepted entries
remain accepted. All 32 recovered regexps compiled and agreed with Ruby on
238,251 sampled complete matches.

```sh
bundle exec rspec spec/regexp_identifier_property_spec.rb spec/unicode_posix_spec.rb
bundle exec rake unicode:verify
```
