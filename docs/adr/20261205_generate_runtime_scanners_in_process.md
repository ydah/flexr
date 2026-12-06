# ADR: Emit every DFA scan loop from one kernel source in runtime, generated, and standalone lexers

- Status: Proposed
- Decision date: 2026-12-05
- Related: [20260809_leftmost_longest.md](20260809_leftmost_longest.md#decision), [20260809_accel_not_scanner.md](20260809_accel_not_scanner.md#decision), [20261123_linear_longest_match.md](20261123_linear_longest_match.md#decision), [20261122_action_free_recognition.md](20261122_action_free_recognition.md#decision), [20260809_what_pure_ruby_means.md](20260809_what_pure_ruby_means.md#decision)

## Context

In flexr 2.3.0 each scan path had its own hand-written loop over input bytes.
`Flexr::Runtime::Interpreter` had `scan_fixed_source`, `scan_with_conditions`,
`consider_acceptances`, and `trailing_length`. `Runtime::ShortestMatch#scan`,
`Runtime::TaggedTrailing#scan_tagged_trailing`, `Flexr::Recognizer#walk`, and
`Runtime::BackupScanning#__flexr_backup_suffix` had separate loops.
`Codegen::Table#source` wrote three more loops and an acceptance method into
generated lexers. `Runtime::RelexScanner` and `Runtime::Push` scan through the
interpreter, so they used its loops.

These loops share the longest-match contract: total length including
`followed_by:`, then `priority:`, then definition order. They also share the
token and lookahead size limits, step guards, backup memo, and the treatment
of streamed and pushed input. A change to one rule required parallel edits in
every loop. Each edit had to be verified in runtime, generated, standalone,
push, and incremental modes.

Generated artifacts are checked byte for byte by `golden:verify` and
`generated:verify`. Standalone lexers embed runtime sources and have a byte
budget in `spec/generator_safety_spec.rb`. The generated source must not embed
user strings, because artifacts are reviewed as trusted code.

## Decision

`Flexr::Runtime::ScanKernel` is the only source of DFA scan loops.
`ScanKernel.scan_loop` defines the loop order: acceleration, byte fetch, step
guard, transition, per-byte bookkeeping, advance, then acceptance. Shared
fragments supply the transition for each table layout, backup through memoized
suffixes, the token size check, region acceleration, and selection among the
acceptances of a state.

- Generated lexers contain the loops and the selection method that
  `Codegen::Table#source` emits from the kernel. The generated scan code is
  byte-identical to the hand-built code it replaces.
- At load time, the runtime defines the scanner methods of `Interpreter`,
  `Recognizer`, `ShortestMatch`, `TaggedTrailing`, `BackupScanning`, and
  `Firstmatch` from the kernel source with `class_eval`. Push input and
  incremental relexing use these methods.
- The first time a runtime lexer class scans with a compiled specification, it
  builds its own `Interpreter` subclass. The subclass's fixed-source and
  conditioned scanners are generated for the table layouts of that
  specification's machines only. `compile!` replaces lazy tables with eager
  ones, so the class builds its scanner again for the new specification.
  Generated lexers, `Interpreter` subclasses, and lexers outside the main
  Ractor keep the general methods.
- `firstmatch` tries Ruby regexps in rule order instead of walking a DFA. The
  kernel emits its selection, `Firstmatch#scan_firstmatch`, from the trailing
  context, token size, and match fragments that DFA selection uses. Regexp
  matching and streamed input stay in one copy in `Runtime::Firstmatch`.
- Standalone lexers do not embed the kernel. `Generator#embedded_scanners`
  writes the kernel source for each embedded owner and selects only the
  backend's table layout for fixed-source scanning.
- The source contains only fixed local names, method names, and integers.
  Selection reads rule data from the compiled payload, which `ruby_literal`
  serializes the same way on every supported Ruby.

Runtime lexers bind block actions to methods with `define_method` and dispatch
them by rule index, the call form of generated lexers. A block is bound only if
binding cannot be observed. It takes no parameters. Its instruction sequence
has no `throw`, method definition, `super`, or `yield`. Blocks that inspect their
method or binding, call `eval`, or dispatch by method name keep their Proc context.
Other blocks still run with `instance_exec`. All actions still run through
`execute`, so prepended hooks and `Flexr::Trace` see every call. The methods
live in a module that each class includes, so the class defines no methods of
its own. Incremental reuse treats methods defined on the class as user hooks.

An override of `instance_exec` must still see every action call. A class binds
actions only if `BasicObject#instance_exec` answers for it, and if every
ancestor below `Object` is a lexer class or a flexr module without
`instance_exec`. Hooks on lexer classes then watch for changes. These are
`method_added` and `method_undefined` for `instance_exec`, and `include` and
`prepend` of modules from outside flexr. When one fires, the class and its
subclasses dispatch every action through `instance_exec` for good. Lexer
instances watch `singleton_method_added`, `singleton_method_undefined`,
`extend`, and modules added to their singleton class, and switch only
themselves. A new instance also checks its class's `instance_exec` owner.
The scan path makes no check per action. Once a class or instance falls back,
it gives exactly the 2.3 calls.

The hand-written loops remain in `spec/support/reference_scanners.rb` as the
test oracle. They are not loaded by the library.

## Out of scope

- Runtime specialization selects table layouts only. Specializing for other
  capabilities is undecided. These include backup memos, acceleration,
  captures, and trailing context. Lazy tables discover memo states during
  scanning, and runtime lexers start with lazy tables.
- Generated lexers keep the general `Interpreter` methods for their fallback
  paths, so artifacts stay byte-identical.
- An `instance_exec` that `Object`, `Kernel`, `BasicObject`, or a flexr module
  gains while a bound lexer instance exists is not observed until the next
  instance of that class. Neither is a lexer class that overrides
  `method_added`, `include`, or `prepend` without calling `super`.
- Diagnostic walkers such as `Flexr::Trace`, `Runtime::ErrorContinuation`, and
  the skeleton generator explain or explore the DFA. They do not select tokens.

## Alternatives considered

Keep the hand-written loops and add cross-mode tests. Parity tests detect
divergence after the fact, but every change still touches each copy.

Call one Ruby method per byte from all modes. A shared method avoids
duplication. But it adds a call and argument passing to the innermost loop,
and generated lexers would depend on a runtime method that standalone output
must also embed.

Bind every block action with `define_method`. Arity, `return`, and `break`
would then follow method rules. A block that takes `|value|` would raise
`ArgumentError`. A `return` that raises `LocalJumpError` today would return
normally.

Check the owner of `instance_exec` before every bound action. That check
observes every override, but it allocates a `Method` per call. In a
micro-benchmark on Ruby 4.0.10, a checked method call cost 166 ns without YJIT
against 149 ns for `instance_exec`, and 88 ns with YJIT against 107 ns. An
unchecked method call cost 96 ns and 52 ns. The per-call check removes the
gain that binding exists for.

Share one specialized `Interpreter` subclass per table layout. That bounds the
number of `class_eval` calls to three per process. But every lexer would share
scanner methods again, and runtime lexers start with lazy tables, so nearly
all of them would share one class.

## Consequences

A change to scanning is made once in `ScanKernel` and reaches every mode. The
kernel's parameters are strings of Ruby source, so a mistake can produce
invalid source. `spec/scan_kernel_spec.rb` compiles each generated method. It
also compares every mode with the reference scanners on example skeleton
inputs and on feature lexers.

Runtime classes include one module of bound actions, which appears in
`ancestors`. Hooks on `execute` and overrides of `instance_exec` still see
every action. A lexer that includes a module from outside flexr keeps
`instance_exec` for all actions, because that module could later gain an
override that no hook observes.

Each runtime lexer class that scans adds one `Interpreter` subclass and its
scanner methods. The first scan pays for that `class_eval`. The implementation
record lists the measured cost. Runtime specialization makes no throughput
claim.
