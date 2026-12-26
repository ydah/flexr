# flex import validation

`flexr import` was checked on 2026-12-26 with 25 public flex scanners, from
PostgreSQL, Bison, flex, jq, libpcap, the Linux kernel, Graphviz, Verilator,
Icarus Verilog, OpenSCAD, Souffle, bpftrace, and Thrift.

flex 2.6.4 writes its DFA as tables in the generated C. The check walks these
tables together with the DFA of the imported rule file, in every start state,
at the beginning of a line and elsewhere. It compares the rule that each
reachable pair of states accepts, so it covers inputs of every length.

The scanners first showed that 6 of the 25 files were imported with wrong
states or missing rules. After the fixes, all 25 accept the same rules. The
largest, Verilator, has 898 rules, 26 states, and 75,554 pairs.

Limits: the check covers the bytes 1 to 127, because flex matches bytes and
Flexr matches UTF-8 characters. Trailing context is compared as one pattern.
Actions are not compared.

See the [migration guide](../how-to/migrate-from-flex.md) for the accepted
forms.
