# Security model

Rule files contain Ruby actions and a Ruby class body. Ordinary generation
reads the rules and compiles the patterns without running those actions.
Loading the generated file executes its Ruby class body. Scanning input can
then run actions with all the permissions of the Ruby process.

Review the source before loading a generated lexer, running a Ruby DSL class,
or using commands that execute actions, such as `flexr certify`. If your
application accepts untrusted input, keep the lexer specification under your
control.

The runtime's `max_token_size`, `max_lookahead_size`, `max_buffer_size`,
`max_state_stack`, and optional `max_steps` limits provide resource guards for
input processing. A `cancellation` callback can stop concurrent work
cooperatively. Limits are checked while scanning, before an oversized token's
action runs. They are operational controls, not a security sandbox and do not
protect against arbitrary Ruby actions.

Use `retain_input: false` for long-lived streaming lexers that do not need the
complete input after consumption. This makes the buffer a sliding window;
`input` and `binary_input` no longer contain discarded prefixes.
