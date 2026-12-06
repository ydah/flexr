# Specialize direct scanning for stable input

A generated direct lexer with one state can use a smaller match loop for
retained, frozen ASCII strings without line feeds. Generation uses the
capability list and compiled DFA to check that each accepting state can
always pick its first rule. The specialized loop caches those rules and
the direct transition table for the lexer instance.

The normal runtime still handles actions, recovery, locations, and limits.
The scanner uses the general matcher for contextual rules, streaming
input, and runs with scan guards or error handlers. The specialized
matcher returns the same match record as the general matcher. Trace and
TokenTape can still intercept action execution.

Generated array and yield lexers can also collect tokens in the match loop
when the compiler can classify every action. The loop handles declarative
emission and skips, along with a few inline operations on matched text.
It processes bounded chunks so the JIT can reach the generated match
loop during an input. The lexer updates its final cursor and cached match
text on success.

Short inputs, custom scanner methods, tracing, reads after partial consumption, and
conditions that require general matching use the ordinary token loop.
Standalone artifacts use the specialized matcher with ordinary action calls.

```sh
bundle exec rspec spec/specialized_scanner_spec.rb spec/parity_contract_spec.rb
bundle exec rake modes:equivalence accel:equivalence golden:verify
```
