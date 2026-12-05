# Non-blocking CCU (improvement phase)

The authors' coherence unit (`ace_ccu_top` + one `ccu_fsm`) handles one shareable
transaction at a time: both cores' coherent requests go through a round-robin
`ace_mux` into a single state machine, so a core waits whenever the other core's
miss, snoop or write-back is in progress, even for an unrelated cache line.

This folder replaces it with one coherence engine per core.

| File | What it is |
|---|---|
| `ccu_fsm_nb.sv` | The authors' `ccu_fsm` with the protocol unchanged. Adds a start gate (`block_i`) and reports the line it is serving (`busy_o`, `busy_line_o`, `req_valid_o`, `req_line_o`, `start_o`). Every change is marked `NB:`. |
| `ace_ccu_top_nb.sv` | Drop-in replacement for `ace_ccu_top.sv` (same module name and ports, same `ace_ccu_top_intf`). |

## How it works

* Engine *i* takes core *i*'s shareable requests directly (no `ace_mux`). The core
  index is prepended to the AXI ID exactly as the mux did, and spill registers with
  the same `LatencyMode` bits take the place of the mux's output registers.
* Engine *i* snoops only the other core. The original FSM already never snoops the
  initiator, so with two cores each core's snoop port has exactly one driver.
* Both engines get their own port on the memory `axi_mux` (4 ports instead of 3; the
  ID width is the same because `$clog2(4) == $clog2(3)`). The memory `user` field
  (core index for the atomics adapter) is set from the ID, as in the original.
* **Conflict rule:** an engine may not start while the other engine is busy on the
  same 16-byte cache line. If both want the same line in the same cycle, a
  round-robin bit picks one. Different lines run fully in parallel.
* With one MSHR per CVA6 data cache, a core never has more than one coherent miss
  outstanding, so one engine per core is the maximum useful concurrency for 2 cores.

## Why it is safe

* Coherence is per line, and same-line transactions stay serialised in arrival
  order, as before.
* The CVA6 cache's snoop controller is a separate unit from its miss handler, and
  the miss handler does not hold the cache arrays while it waits for memory. So a
  core can answer a snoop while its own miss is outstanding. That was already
  required by the original design, because a core with a queued request could be
  snooped. Two engines therefore cannot deadlock on each other.

## Control experiment

Define `CCU_NB_SERIALIZE` (`make verilator-bench-nbser`) to block whenever the other
engine is busy, whatever the line. This gives the same datapath with one
transaction at a time. Comparing the two isolates the gain from concurrency from
any change in pipeline latency.

## Build and run

```
make filelists                 # also writes culsans_{verilator,xsim,fpga}_nb file lists
make verilator-nb regress-nb   # integration tests
make verilator-bench-nb        # benchmarks (all DRAM coherent)
SIM=build/verilator_bench_nb/Vtb_culsans OUT_RUNS=build/bench_runs_nb PROCS=2 scripts/run_bench.sh 4
```

Limitation: `NoSlvPorts` must be 2. More cores would need an arbiter on each core's
snoop port, because several engines could snoop it.
