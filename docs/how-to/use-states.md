# Use states

States model lexical contexts such as strings, comments, or interpolation.
The initial state is inclusive; a named state is exclusive by default.

```ruby
class Lexer < Flexr::Lexer
  emits :TEXT, :STRING

  rule(/[^"<]+/) { emit :TEXT }
  rule(/"/) { push :string; more; skip }

  state :string do
    rule(/[^"\\]+/) { more; skip }
    rule(/\\./m) { more; skip }
    rule(/"/) { pop; emit :STRING }
  end
end
```

On `say "a\"b"`, `tokens` returns `[[:TEXT, "say "], [:STRING, "\"a\\\"b\""]]`.
Calling `more` keeps the text for the next match, so the whole literal becomes
one token.

`push(name)` saves the current state, `pop` restores it, and `begin_state(name)`
switches without changing the stack. `push_state`, `pop_state`, and `state=`
are aliases. An undefined state raises `FLEXR-E003`; exceeding
`max_state_stack` raises `StateStackOverflowError`.

Use `inclusive: true` when a state should also use rules declared for the
initial state:

```ruby
state :interpolation, inclusive: true do
  rule(/\}/) { pop; skip }
end
```

Without the rule for `\\.`, a backslash in a string raises `Flexr::LexError`.
`flexr check SPEC --warn all` finds such gaps in rule files and prints
`no rule in state :string starts with "\\"`.

## Declare states in a rule file

`%x` declares an exclusive state and `%s` an inclusive one. Put the state
before the pattern:

```text
%x comment
%shortest comment
%%
"/*"                   push :comment
<comment>(.|\n)*"*/"  pop
[a-z]+                 emit :WORD
[ \n]+                 skip
%%
class CommentLexer < Flexr::Lexer
end
```

`%shortest` ends each match in the state at the first possible place, so
the comment stops at the first `*/`. In Ruby, write
`state(:comment, match: :shortest)`. See the
[`state` reference](../reference/dsl.md).

## Apply a rule to all states

`all_states` applies a rule block to every state known at that point. Keep
state transitions in actions so the rule set remains easy to inspect with
`flexr explain`.
