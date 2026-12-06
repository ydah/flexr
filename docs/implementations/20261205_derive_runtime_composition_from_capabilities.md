# Derive lexer capabilities

The generator and CLI use the same capability inventory. Prism records
source locations for lexer options and action calls. Compiled rules provide
capture, priority, and channel information. The regexp parser distinguishes
contextual assertions from escaped literals and character-class contents.

The generated file records capability names in a header comment. Artifact
schema 3 also records them in the payload, and the runtime checks them when
it loads the artifact. See
[Artifact schema 3 and runtime ABI 3](20261205_artifact_schema_3.md). The
runtime attaches its modules when the lexer uses the corresponding feature.

`spec/capabilities_spec.rb` checks each example and the regexp tokenizer.
The tests also cover source evidence, backend selection, and assertions
inside regexp patterns.
