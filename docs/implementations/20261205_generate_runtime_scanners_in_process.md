# Generate every DFA scan loop from one kernel

The decision is in
[20261205_generate_runtime_scanners_in_process.md](../adr/20261205_generate_runtime_scanners_in_process.md).
This record lists what moved, how the modes are checked, and what was
measured.

## Scanners

`Flexr::Runtime::ScanKernel.scan_loop` is the only loop shape. Each scanner
supplies fragments for its slots. `transition` covers the direct, dense row,
on-demand row, `Automaton::DFA#transition`, and `Interpreter#transition`
layouts. `backup_suffix`, `token_limit`, `acceleration`, `first_acceptance`,
and `selection` are shared by the scanners that need them.

| Scanner | Kernel source | Used by |
| --- | --- | --- |
| Longest match over a frozen String | `loop_source`, `fixed_source` | `Interpreter#scan_fixed_source`, the frozen branch of generated `__flexr_generated_scan_simple` |
| Longest match over a buffer | `buffer_loop`, `conditions_source` | `Interpreter#scan_with_conditions` (expectations, guards, limits, mutable, IO, push, and relex input), generated `scan_one` and the buffer branch of `__flexr_generated_scan_simple` |
| Selection among one state's acceptances | `selection`, `consider_source` | `Interpreter#consider_acceptances`, generated `__flexr_generated_acceptance` |
| Trailing context | `trailer_source` | `Interpreter#trailing_length`, `ShortestMatch#shortest_trailing_length` |
| Shortest match | `shortest_source` | `ShortestMatch#scan_shortest` |
| Trailing context beside the body | `tagged_trailing_source` | `TaggedTrailing#scan_tagged_trailing` |
| Memoized backup | `backup_source` | `BackupScanning#__flexr_backup_suffix` |
| Action-free recognition | `recognizer_source` | `Recognizer#walk`, which `Recognizer#match` and the shortest-match recognizer policy call |
| Rule-order regexp selection | `firstmatch_source` | `Firstmatch#scan_firstmatch` in every mode with the `firstmatch` backend |

The hand-written versions of these methods were removed from
`runtime/interpreter.rb`, `runtime/recognizer.rb`, `runtime/shortest_match.rb`,
`runtime/tagged_trailing.rb`, `runtime/backup_memo.rb`, and
`runtime/firstmatch.rb`. Their former bodies are in
`spec/support/reference_scanners.rb`. `Codegen::Table#source` no longer builds
loops or the selection method line by line.

`Runtime::RelexScanner::TrackingInterpreter` and
`Testing::Coverage::RecordingInterpreter` subclass `Interpreter`, so they run
the kernel methods. `Runtime::Push` drives `next_token` in a Fiber. When a
pushed chunk runs out, the kernel's buffer loop calls
`Buffer#ensure_available?`, which yields the Fiber.

`Firstmatch#scan_firstmatch` is not a DFA walk. It tries the active rules in
index order and keeps each rule's longest regexp match. Runtime, generated,
standalone, push, and relex lexers with the `firstmatch` backend all call it.
The kernel builds the end of each candidate from the fragments that DFA
selection uses. `trailing_end` measures `followed_by:` context with
`trailing_length`, and `record` fills the reusable `Match`. `selection`,
`first_acceptance`, and the deferred tail of `loop_source` now call `record`
too, and their output did not change. `match_literal`, `streamed_match`, and
the UTF-8 stream helpers remain the only regexp I/O path in
`Runtime::Firstmatch`.

## Runtime specialization

`Runtime::SpecializedScanners` prepends `new` onto `Interpreter`'s singleton
class. When a runtime lexer creates its interpreter, the lexer class returns
an `Interpreter` subclass cached for its current compiled specification. On a
cache miss, `SpecializedScanners.interpreter` finds the layouts of the
compiled machines: `direct` when the DFA has direct tables, `lazy` for
`LazyDerivativeDFA`, and `rows` otherwise. It then calls
`ScanKernel.define(subclass, :interpreter, layouts:)`. A lazy-only subclass has
no layout tests in `scan_fixed_source`. An eager subclass omits the on-demand
branches of `scan_with_conditions`. The subclass gets the temporary name
`Flexr::Runtime::Interpreter(<lexer>: <layouts>)`.

Runtime compilation does not build direct tables, so runtime lexers use the
`lazy` layout, or `rows` after `compile!`. Calls to `new` on generated
lexers, on subclasses such as `RelexScanner::TrackingInterpreter`, and outside
the main Ractor return the general class. Parallel workers therefore keep the
general methods. The new file is not embedded in standalone lexers.

## Generated and standalone output

`golden:verify` and `generated:verify` pass without updating a fixture, so
generated lexers are byte-identical to the previous generator. The kernel
reproduces the existing text, including the two forms of the direct
transition.

`Generator#embedded_scanners` appends the kernel source for each embedded
owner. It reopens each owner by its full name, as in
`class Flexr::Runtime::Interpreter`, so the method bodies keep their
indentation. Loaded artifacts have eager tables. Their fixed-source scanner
uses only the backend's layout, and their conditioned scanner omits the
on-demand table branches. The standalone core measured by
`spec/generator_safety_spec.rb` is 120,225 bytes with LF sources. It was
120,228 bytes before this change, and the limit is 120,480 bytes. The
incremental sources did not change. Standalone `firstmatch` lexers embed the
kernel's `scan_firstmatch` in the same way. `runtime/firstmatch.rb` is outside
the measured core.

## Runtime actions

`Runtime::ActionMethods.bind` runs when a runtime class freezes its
specification. It skips classes installed through `__flexr_set_compiled!`,
which covers generated, projected, and shareable lexers. For each bindable
`Proc` action, it defines `__flexr_action_<index>` with `define_method` in a
new module. The module gets a temporary name that starts with
`Flexr::Runtime::ActionMethods(`. `Runtime::Boundary.standard_lexer?` treats
that name as part of the runtime, so incremental reuse stays available.
`Runtime#execute` calls `__flexr_action(rule)`. The module's dispatcher selects
the method with `case rule.index`, and its `else` branch runs
`instance_exec`.

`ActionMethods.bindable?` checks `Proc#parameters` and walks
`RubyVM::InstructionSequence.of(proc).to_a`, including nested blocks. It
rejects these instructions: `throw`, which `return` and `break` compile to
when they leave a block, `definemethod`, `definesmethod`, `invokesuper`,
`invokesuperforward`, and `invokeblock`. It also rejects calls to
`__method__`, `__callee__`, `binding`, `eval`, and dynamic dispatch by method name. On a Ruby without `RubyVM::InstructionSequence`,
no action is bound.

`ActionMethods.plain_instance_exec?` decides whether a class binds at all. The
owner of `instance_method(:instance_exec)` must be `BasicObject`. Every
ancestor below `Object` must be a class whose singleton class includes
`Flexr::DSL`, or a module named under `Flexr::` that does not define
`instance_exec`. Otherwise the dispatcher has no `when` branches and always
calls `instance_exec`.

After binding, `ActionMethods::Binding` adds `method_added`,
`method_undefined`, `include`, and `prepend` to lexer classes. They also run
for an instance's singleton class, because its singleton class inherits from
the lexer's. If `instance_exec` is added or undefined, or a module that is not
a plain flexr module arrives, the hook prepends `ActionMethods::Exec` onto the
bound module of the class and of every subclass. `Exec#__flexr_action` calls
`instance_exec(&rule.action)`. When the change is on a singleton class,
`Exec` is prepended onto that singleton class only. Each bound module
includes `ActionMethods::Instance`, which handles `singleton_method_added`,
`singleton_method_undefined`, and `extend` the same way. Its `initialize`
checks the owner of `instance_exec` once per lexer instance. Prepending `Exec`
again is a no-op, and nothing restores the bound dispatcher. `Flexr::Trace`
prepends its `instance_exec` hook to the lexer's singleton class, so traced
lexers run actions through `instance_exec`.

## Verification

`spec/scan_kernel_spec.rb` checks the following:

- Each scanner method listed above comes from `scan_kernel.rb`, and the
  runtime files no longer contain a byte loop.
- The generated fixed loop, both buffer loops, and the selection method
  equal the kernel's output for the table, direct, and packed formats.
- The kernel source contains no string literals and compiles.
- Each example and the regexp tokenizer use the table and direct backends.
  Their skeleton inputs and specification source give the same tokens and
  errors with the reference scanners as with runtime and generated lexers.
  Inputs are mutable, frozen, and step-guarded.
- Five feature lexers cover start and end anchors, `followed_by:`, lookahead,
  lookbehind, `\b`, priority, memoized backup, named and tagged captures,
  captures with trailing context, shortest-match states, `firstmatch`, and
  multibyte UTF-8. Each feature lexer runs with fixed and random inputs in
  runtime and generated table and direct lexers. Inputs are mutable, frozen,
  step-guarded, and limited to 3-byte tokens. Each run must report the same
  `steps` count as the reference scanners. `next_token(expect:)` runs with
  every emitted type and with one type. Push input arrives in 1-byte and
  3-byte chunks, which split UTF-8 scalars and trailing context. Each
  run also includes an incremental document and a relexed append. The same
  lexers run as standalone table and direct files in a separate Ruby process.
- `Recognizer#match` agrees with the reference `walk` at every offset of every
  lexical state.
- Runtime actions keep their closures, block parameters, `__method__`,
  `LocalJumpError` from `return`, and nested `break`. They still run through
  prepended `execute` hooks and `Flexr::Trace`. A subclass does not dispatch
  through its parent's rule indexes.
- An `instance_exec` override records the same blocks in the same order as the
  2.3 runtime. The override may come from the class, an included module, a
  prepended module, an ancestor class, or a singleton method. It may also come
  from `extend`, a singleton `prepend` or `include`, or `class << lexer`. It
  may be installed before binding, after binding, or between two tokens of a
  running lexer. It may also be added later to a module that the class already
  includes. `undef_method(:instance_exec)` raises `NoMethodError` as before. A
  `TracePoint` on `c_call` shows that lexers without overrides still make no
  `instance_exec` call. Their `execute` hooks, incremental reuse with
  `pure_actions: true`, and per-instance state are unchanged.
- Each runtime lexer class gets its own specialized `Interpreter` subclass. Its
  scanner methods come from `scan_kernel.rb` for the `lazy` layout, and for
  `rows` after `compile!`. Generated lexers and `Interpreter` subclasses keep
  the general class.
- `Firstmatch#scan_firstmatch` comes from the kernel. It matches the reference
  copy in runtime, generated, push, and standalone lexers.

On Ruby 3.4.13 (arm64-darwin), the full suite ran 1,208 examples. The 12
failures also fail at the base commit in this environment: Rouge export,
tooling, verification replay, benchmark profiling, and one octal parity case.
The parser-state specs are pending because Lrama is not installed for either
local Ruby. On Ruby 4.0.10, the Ractor, parallel, recognizer, shortest-match,
tagged-capture, push, incremental, parser-context, and kernel specs passed
(148 examples, 11 pending for Lrama). `golden:verify`, `generated:verify`,
`direct:verify`, `modes:equivalence`, `accel:equivalence`, `dogfood:verify`,
and `docs:verify` passed.

The `instance_exec`, specialization, and `firstmatch` changes were then
verified on Ruby 4.0.10 (arm64-darwin) with the development gems, including
Lrama 0.8.0. The full suite ran 1,218 examples with no failures and no pending
examples. Before these changes, the same environment ran 1,208 examples with
no failures. The seven verification tasks above, `steep check`, and
`rbs -I sig validate` passed. RuboCop reported no offenses in `lib`, `spec`,
`benchmark`, `examples`, `exe`, and `Rakefile`.

## Performance

The base commit and this tree ran `benchmark/run.rb` in alternating order.
Each sample was a fresh process with `--iterations 3`. The results below are
the median of five rounds for JSON and SQL, with frozen and mutable inputs.
The machine was Ruby 3.4.13 on arm64-darwin with a load average of 6 to 8 from
other work. This is not the reference machine in `docs/perf-log.md`, so these
numbers do not support a speed claim.

| Workload | Input | Engine | Mode | Before (tokens/s) | After (tokens/s) | After/before |
| --- | --- | --- | --- | ---: | ---: | ---: |
| JSON | frozen | interpreter | runtime | 566,243 | 555,516 | 1.012x |
| JSON | frozen | interpreter | generated | 747,936 | 707,090 | 0.976x |
| JSON | frozen | YJIT | runtime | 2,459,581 | 2,597,628 | 1.051x |
| JSON | frozen | YJIT | generated | 2,554,322 | 2,197,384 | 0.865x |
| JSON | mutable | interpreter | runtime | 561,787 | 553,687 | 1.008x |
| JSON | mutable | interpreter | generated | 720,593 | 697,062 | 0.975x |
| JSON | mutable | YJIT | runtime | 2,398,388 | 2,694,595 | 1.103x |
| JSON | mutable | YJIT | generated | 2,371,616 | 2,196,483 | 0.863x |
| SQL | frozen | interpreter | runtime | 384,162 | 391,431 | 1.021x |
| SQL | frozen | interpreter | generated | 496,843 | 480,172 | 1.020x |
| SQL | frozen | YJIT | runtime | 1,694,086 | 1,895,322 | 1.082x |
| SQL | frozen | YJIT | generated | 1,642,446 | 1,527,901 | 0.930x |
| SQL | mutable | interpreter | runtime | 386,548 | 384,271 | 1.001x |
| SQL | mutable | interpreter | generated | 473,809 | 491,236 | 1.022x |
| SQL | mutable | YJIT | runtime | 1,772,061 | 1,806,165 | 1.037x |
| SQL | mutable | YJIT | generated | 1,651,881 | 1,562,835 | 0.908x |

The ratio column is the median of the per-round ratios. Single-round ratios
ranged from 0.81x to 3.7x, so differences of a few percent are within the
noise of this machine.

The YJIT generated cells fell although the generated source did not change.
The second measurement ran one mode per fresh process, with YJIT and frozen
input. Each result is the median of five alternating rounds.

| Workload | Mode | Before (tokens/s) | After (tokens/s) | After/before |
| --- | --- | ---: | ---: | ---: |
| JSON | runtime | 2,708,119 | 2,931,462 | 1.082x |
| JSON | generated | 3,066,607 | 2,975,482 | 0.970x |
| SQL | runtime | 1,883,436 | 2,025,309 | 1.075x |
| SQL | generated | 1,931,482 | 1,972,271 | 1.021x |

The JSON generated rounds ranged from 0.92x to 1.01x.

An earlier measurement of this change found that runtime mode with YJIT was
about 15% slower when actions were not bound. `LazyDerivativeDFA` stores a
known dead transition as `false` and an unexplored one as `nil`. The kernel's
on-demand fragment called `dfa.transition` for both, which added a method call
at the end of each token. The fragment now calls it only for `nil`, as the
hand-written loop did. A micro-benchmark of `scan_fixed_source` alone over the
JSON token starts then measured 47 to 48 ms for the kernel and 46 to 50 ms for
the hand-written loop with YJIT.

`benchmark/run.rb` measures runtime mode before generated mode in one
process, and both modes call the shared `Flexr::Runtime` methods. With YJIT
and 10 iterations on frozen JSON, the generated phase moved opposite to the
runtime phase before it. Two runs of the base commit measured 2.60 million
runtime and 2.49 million generated tokens per second, then 2.45 million and
2.65 million. Before the on-demand fragment was fixed, this tree with the
hand-written fixed-source scanner swapped in measured 2.80 million and 2.28
million. The cause inside YJIT was not identified.

`bench:regression` runs without YJIT and compares JSON with the hand-written
lexer. In the first table's runs, the medians were 0.222 to 0.235 for runtime
and 0.282 to 0.302 for generated. Before this change they were 0.238 to 0.239
and 0.313 to 0.314. All are above the 0.18 floor.

These measurements support no speed claim. A claim needs the reference
machine and the protocol in `docs/perf-log.md`.

### Specialization, conservative binding, and `firstmatch`

These runs compare the tree before the follow-up (base) with the tree after it
(new). The machine was Ruby 4.0.10 on arm64-darwin with a load average of 6 to
10 from other work. Each cell is the median of five alternating rounds, and
each sample ran in a fresh process. This is not the reference machine.

A probe measured cold costs inside one process. It timed `require "flexr"`,
then loading the JSON example and scanning one short input. It then timed 50
new runtime lexer classes with block actions, each scanning once, and 5,000
`new("[1]").tokens` calls on a warm class.

| Engine | Measure | Base | New | New/base |
| --- | --- | ---: | ---: | ---: |
| interpreter | `require "flexr"` (ms) | 23.08 | 23.99 | 1.015x |
| interpreter | first JSON lexer and scan (ms) | 6.19 | 7.35 | 1.062x |
| interpreter | 50 new lexer classes (ms) | 14.75 | 25.88 | 1.693x |
| interpreter | one instance and tiny scan (µs) | 8.82 | 9.07 | 1.031x |
| YJIT | `require "flexr"` (ms) | 23.36 | 24.20 | 1.023x |
| YJIT | first JSON lexer and scan (ms) | 38.38 | 39.63 | 1.047x |
| YJIT | 50 new lexer classes (ms) | 73.84 | 146.55 | 2.031x |
| YJIT | one instance and tiny scan (µs) | 5.55 | 5.86 | 1.105x |

The cost is per lexer class. Each runtime lexer class that scans pays for one
`class_eval` of its scanner source, about 0.2 ms without YJIT. With YJIT it
pays about 1.5 ms, because YJIT also compiles that class's own copy of the
scanner methods. Load time did not change measurably. Each new instance pays
for its `instance_exec` owner check, about 0.3 µs. An application that
defines many runtime lexer classes and scans each one briefly pays the most.
Generated lexers pay nothing here.

`benchmark/run.rb` measures runtime mode and then generated mode in one
process. In that setting, runtime mode ranged from 0.991x to 1.045x. Generated
JSON without YJIT measured 0.951x to 0.977x, and generated JSON with YJIT
measured 1.085x to 1.109x, although generated code did not change. The second
measurement ran one mode per fresh process with three iterations.

| Workload | Input | Engine | Mode | Base (tokens/s) | New (tokens/s) | New/base | Round range |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| JSON | frozen | interpreter | runtime | 652,429 | 661,618 | 1.038x | 0.99-1.06 |
| JSON | frozen | interpreter | generated | 815,976 | 832,030 | 1.007x | 0.99-1.06 |
| JSON | frozen | YJIT | runtime | 2,761,516 | 2,724,004 | 1.001x | 0.91-1.03 |
| JSON | frozen | YJIT | generated | 3,141,098 | 3,170,175 | 1.024x | 0.94-1.45 |
| JSON | mutable | interpreter | runtime | 660,011 | 678,537 | 1.042x | 1.02-1.15 |
| JSON | mutable | interpreter | generated | 814,297 | 821,927 | 1.017x | 0.98-1.04 |
| JSON | mutable | YJIT | runtime | 2,730,152 | 2,647,510 | 1.010x | 0.93-1.03 |
| JSON | mutable | YJIT | generated | 3,129,368 | 3,276,468 | 1.049x | 1.01-1.08 |
| SQL | frozen | interpreter | runtime | 448,869 | 471,790 | 1.036x | 0.87-1.06 |
| SQL | frozen | interpreter | generated | 536,591 | 561,999 | 1.030x | 0.99-1.06 |
| SQL | frozen | YJIT | runtime | 1,909,490 | 1,886,595 | 1.039x | 0.67-1.09 |
| SQL | frozen | YJIT | generated | 2,152,784 | 2,057,096 | 0.982x | 0.92-1.20 |
| SQL | mutable | interpreter | runtime | 443,040 | 465,183 | 1.050x | 1.01-1.50 |
| SQL | mutable | interpreter | generated | 452,293 | 549,425 | 0.999x | 0.93-1.61 |
| SQL | mutable | YJIT | runtime | 1,884,672 | 1,968,906 | 1.065x | 1.01-1.33 |
| SQL | mutable | YJIT | generated | 2,052,545 | 2,111,404 | 1.003x | 0.80-1.08 |

In fresh processes, generated mode ranged from 0.982x to 1.049x. The generated
dip in the combined runs therefore comes from sharing a process with the
runtime phase. Its cause inside the VM was not identified. Runtime mode without
YJIT was 1.036x to 1.050x in every cell, which is consistent with losing the
per-token layout tests. Runtime mode with YJIT ranged from 1.001x to 1.065x,
with single rounds from 0.67x to 1.33x. These ratios are within the noise of
this machine and support no speed claim. The binding changes add no work per
action to lexers without overrides. Their measured cost is the per-instance
check above. Only JSON and SQL were measured, not the five workloads of the
regression gate. The `firstmatch` backend was not benchmarked. Its scanner
performs the same calls as the hand-written method it replaces.
