# Condition push placement (`-riscv-ns-hoist-paired-push`, `-riscv-ns-branch-cond-lead`, `-riscv-ns-hoist-push-after-target`)

Record of three changes to where a conditional `pb`'s condition push (`bmovc`) ends up, and to how early the instructions it reads are computed. On top of `non-spec` at `5515634b58f3`, 2026-12-22.

**Status (2026-12-22):** all three are **on by default**. Each one turns off with `=false` (`=0` for the lead). They move pushes much further from their `pb`s, but in gem5 they are neutral on cycles and do not reduce `pb` dispatch stall (section 5). They are the base for the next step, which has to move the condition's computation out of its block.

| Flag | Default | What it does |
|---|---|---|
| `-riscv-ns-hoist-paired-push` | true | A loop branch's paired push moves up within its own block (2.1). |
| `-riscv-ns-branch-cond-lead=N` | 8 | The pre-RA machine scheduler computes a conditional branch's operands early in the block (2.2). 0 turns it off. |
| `-riscv-ns-branch-cond-lead-weak-edges` | true | With the lead, the operands' producers also get weak edges, so the lead works under an out-of-order model such as `-mtune=pbtb-o3` (2.2). |
| `-riscv-ns-branch-cond-lead-skip-constants` | true | With the lead, operands whose computation reads nothing from outside the block (constants) get neither the lead nor weak edges (2.2). |
| `-riscv-ns-hoist-push-after-target` | true | Setup hoisting handles a branch's push after its target setup, so the push can follow its operand up, into earlier blocks too (2.3). |

---

## 1. Why

A `bmovc` resolves at execute. If it has not executed by the time its `pb` is fetched, the `pb` waits at dispatch. Measured on 28 MiBench small runs (the 2026-12-21 compiler, `xnspload`, dispatch queue depth 64, gem5 `--pb_profile`), outside pipelining queues and hardware loops:

- **The `bmovc` sat immediately before its `pb` in 99.7% of cases** (65,493 of 65,667 static conditional `pb`s; none had an instruction between them in the same block).
- These `pb`s were 48% of all `pb` commits and carried **81% of all `pb` dispatch stall** (520M of 646M cycles).
- 86% of that stall was the `bmovc` waiting for its operands. The producer sat right before the `bmovc` in half of it: the whole condition chain was computed at the end of the block.

Three things kept the push there:

1. **The paired-push rule.** When a loop branch's `bmovs` and `bmovt` leave the loop, its push (the "paired" push) was kept exactly in place (`hasPairedCondition`). A push moved onto a path inside the loop that skips the `pb` would leave surplus bits in the FIFO, which no per-iteration reset clears any more. That reason covers moves out of the block, but the rule also stopped moves within it.
2. **The order in which setup hoisting visits a branch's setups.** `scheduleBranchSetup` visited them as `bmovs`, `bmovc`, `bmovt`, but `RISCVExpandPseudo` emits `bmovs`, `bmovt`, `bmovc`. A `bmovc` reads and writes its B-register, so when the push was visited, its own `bmovt`, still right above it, stopped it. The `bmovt` only moved away afterwards. So **no ordinary branch's push was ever hoisted** (on 98 musl files, all 855 pushes sat right at their `pb`), whatever else was free above it. The code was never `bmovs`, `bmovc`, `bmovt`: the B-register dependence forbids that.
3. **Nothing tells the scheduler.** The push only exists after `RISCVExpandPseudo`, which runs after both machine schedulers. To the scheduler, a branch is an ordinary terminator that needs its operands when it issues, so it places the compare chain at the end of the block.

## 2. What changed

### 2.1 The paired push moves within its block (`-riscv-ns-hoist-paired-push`)

`RISCVBranchSetupHoisting.cpp`, `scheduleBranchSetup`. After the `bmovs` and `bmovt` of a branch with a paired condition have been placed, its push moves up **within its own block** as far as `scanBlockBackward` allows: it stops at the producer of an operand, a call, any other barrier, or another use of its B-register. The `pb` is never exempt. Inside the block no path can skip the `pb`, so the push still pairs with exactly one `pb`. The paired push still never leaves its block.

Statistics: `Number of paired condition pushes moved up within their block`, `Number of instructions the paired condition pushes moved above`.

### 2.2 The scheduler computes the condition early (`-riscv-ns-branch-cond-lead=N`)

`RISCVTargetMachine.cpp`, a `ScheduleDAGMutation` (`RISCVNSBranchConditionLead`) added in `createMachineScheduler` when the lead is not 0. When a scheduling region ends at a conditional branch, the data edges from the instructions computing the branch's operands to the region's exit get a latency of at least N cycles. The mutation moves no push itself. It moves the producers up, and the push (2.1 in loops, 2.3 elsewhere) then follows them.

- **Generic tuning** has no scheduling model, so `GenericScheduler` treats it as in order, and latency is a hard interlock (`SchedBoundary::releaseNode`): the producers cannot go in the block's last N issue slots.
- **Under an out-of-order model** (`-mtune=pbtb-o3`: `MicroOpBufferSize = 384`), latency is only a late tie-breaker (`ReduceLatency`). It is never applied in a zone's first cycle, which is where the condition sits, and it ranks below register pressure and resources. So the latency alone changed nothing there: no object of 98 changed at lead 4, and 3 at lead 8. The mutation therefore also gives every producer a **weak edge** to every instruction of the region outside the condition's own chain (the producers and everything they depend on). A weak edge never holds an instruction back, but `GenericScheduler`'s `Weak` heuristic ranks above pressure, resources and latency in both kinds of model, so the other instructions go after the producers. `ScheduleDAGInstrs::addEdge` refuses any edge that would close a cycle. With `-riscv-ns-branch-cond-lead-weak-edges=false` the output is exactly that of the latency alone.
- **Constants are left out.** A producer whose chain reads nothing from outside the region (no load, no register live into the block; `x0` and undefined operands don't count) gets neither the latency nor the weak edges. A constant depends on nothing, so computing it early gains nothing, and pulling it to the front only reorders the block for nothing (in musl's `frexpl` it put the mask `0x7fff` ahead of the exponent test it masks). With `-riscv-ns-branch-cond-lead-skip-constants=false` the output is exactly the version without this rule.

Under generic tuning, leads of 8 and 16 gave the same objects on the test files: blocks are shorter than that.

### 2.3 The push is hoisted after its target setup (`-riscv-ns-hoist-push-after-target`)

`RISCVBranchSetupHoisting.cpp`, `scheduleBranchSetup`. The setups are visited in the order `bmovs`, `bmovt`, `bmovc`, the order the expansion emits them. By the time the push is visited its `bmovt` has moved away, so the push goes through the pass's general hoisting like any setup: up its block to the producer of an operand, and from there up the dominator tree into earlier blocks, with every existing check (a hazard on any path from the hoist point to its block, calls, barriers, loops it would leave, the frequency limit of `-riscv-ns-hoist-max-freq-ratio`). With `=false` the order is the old one.

### 2.4 What does not change

- **The order in the code stays `bmovs`, `bmovt`, `bmovc`.** A push reads and writes its B-register, so no push ever passes its own `bmovs` or `bmovt`, on any path. Checked on every MiBench binary under both tunings: no push sits above its own `bmovs`/`bmovt` in straight-line code.
- **A push never passes its own `pb`.**
- **A paired push never leaves its block** (2.1), and queue setups from pipelining never move.
- **A push hoisted above a branch can run on a path that skips its `pb`.** Its bit then stays in the B-register until the next `bmovs` of that register clears it. B-registers are assigned after hoisting, and the push writes its register, so the allocator never gives that register to another branch while the push's value is live. The `pb`'s own setups are reset by its `bmovs` before the push runs again: for a branch inside a loop, the `bmovs` stays in the loop unless the push is paired, and a paired push stays in its block.

## 3. Seeing what they did

- `-stats` (assertion builds): the two paired-push counters of 2.1. Pushes hoisted by 2.3 count in `Number of BMOV instructions able to be hoisted`, like every setup.
- `-debug-only=machine-scheduler`: with the lead, the picks show `WEAK` under `pbtb-o3`.
- `-debug-only=riscv-branch-setup-hoisting`: where each push stopped and why.
- `llvm/test/CodeGen/RISCV/ns-condition-push-placement.ll` shows each option against the default on four small functions.

## 4. Checks

- **Every option off reproduces the previous compiler.** On 98 musl files (`src/string`, `src/stdlib`, `vfprintf`, `vfscanf`, compiled with a MiBench build's exact commands), `-riscv-ns-hoist-paired-push=false -riscv-ns-hoist-push-after-target=false -riscv-ns-branch-cond-lead=0` gives objects byte-identical to `5515634b58f3`'s, under generic tuning and `pbtb-o3`.
- **Each option alone** (the other two off) gives objects byte-identical to the same option added by flag to a compiler that had it off by default.
- **The default build** gives objects byte-identical to all three given by flag.
- **Tests:** `ns-condition-push-placement.ll` is new. Five existing tests change where a push sits (`ns-branch-condition-pipelining-toggle-asm.ll`, `ns-cond-queue.ll`, `ns-hwloop-call.ll`, `ns-hwloop-jump-to-next.ll`, `ns-pred-load.ll`); what each tests is unchanged. Across all 2,253 tests of `llvm/test/CodeGen/RISCV`, no test changes status: the same upstream tests fail as before.
- **Instruction counts barely move** (register allocation after the reschedule): 4 fewer of 13,544 on the test files under generic tuning, 18 fewer of 13,591 under `pbtb-o3`; on the whole MiBench suite, 0.05% more under generic tuning and 0.06% fewer under `pbtb-o3`.

**Static effect.** Conditional pushes that are not right before their `pb`, with the mean number of instructions between, and how many are in an earlier block than their `pb`:

| 98 musl files (855 pushes) | Generic | `pbtb-o3` |
|---|---|---|
| none of the three | 0 | 0 |
| paired push | 164, mean 0.41 | 143, mean 0.32 |
| paired push + lead | 164, mean 0.48 | 161, mean 0.47 |
| paired push + after target | 339, mean 1.41, 35 in an earlier block | 291, mean 1.28, 36 |
| **all three** | **342, mean 1.58, 37** | **313, mean 1.53, 36** |

| Whole MiBench, 33 programs (98,1xx pushes) | Generic | `pbtb-o3` |
|---|---|---|
| none of the three | 1,069 (all software-pipelined queues), mean 0.85 | 1,066, mean 0.87 |
| paired push | 12,628, mean 1.14 | 10,212, mean 1.11 |
| paired push + lead | 12,824, mean 1.19 | 12,604, mean 1.21 |
| **all three** | **35,107, mean 2.83, 5,389 in an earlier block** | **31,500, mean 2.83, 5,342** |

On the suite, the lead reschedules 3,563 of 11,637 functions under generic tuning and 3,283 under `pbtb-o3`; it moves 196 more pushes under generic tuning and 2,392 under `pbtb-o3` (with the latency alone, before the weak edges, it moved 1 there).

## 5. Measured in gem5

The project's gem5 O3 core (`riscv_o3_core.py`), the 23 shortest MiBench small runs, store sets cleared every 1M instructions. **Every build here used `-falign-functions=16 -falign-loops=16`**: without it, moving code by a few bytes against the 16-byte fetch block swung single runs from −19% to +11% for the same kind of change; with it the spread of all three options is −0.9% to +0.6% (sd 0.29%). Cycles, geomean over the 23 runs, each against the same build without the option:

| | Generic | `pbtb-o3` |
|---|---:|---:|
| paired push | 0.9992 | 1.0003 |
| lead (with weak edges, constants skipped) | 1.0010 | 0.9957 |
| after target | 0.9993 | 0.9997 |
| **all three** | **0.9995** | **0.9956** |
| total `pb` dispatch stall, without → with all three | 163.4M → 163.3M | 163.7M → 163.5M |
| mispredicts, without → with all three | 1,408K → 1,445K | 1,419K → 1,441K |

Every output was correct.

- **They do not reduce `pb` stall.** A push 1–3 instructions earlier in a short block still reaches dispatch at about the same time as its `pb`: no real lead. Most of the stall is a condition whose producer is itself late, and in-block scheduling cannot move that producer out of its block.
- **susan-edges, `pbtb-o3`: −7.2%** (instructions −1.1%, `pb` stall −9.4%), from the lead's schedule of its hot loop. Under generic tuning, where the latency already acted, −0.35%.
- **fft-forward, generic: +2.0%,** from mispredicts in musl's floating-point `printf` path (157.6K → 187.1K). Constant skipping (2.2) removed `fmt_fp`'s share (+20K before it). The rest does not come from a schedule: `frexpl`'s second `pb`, taken on all 8,192 calls and never waiting at dispatch, mispredicts on every call with the lead and 3 times without it, although its code with the lead is identical to its code without it. Only its address differs. That points at a structure indexed by PC in gem5's front end (PBTB, BTB or the direction predictor) colliding with another `pb`. Which one is open; 16-byte alignment does not protect against it.

## 6. What is left

- **A real lead needs the condition's computation to leave its block:** speculation across blocks (free for ALU instructions, possible for loads with predicated loads), pipelining (the existing pass), or resolving setups at dispatch in hardware.
- **The front-end collision behind fft's mispredicts** (section 5).
- **Setups between the push and its `pb` count as distance but give no time:** in a block's first instructions, the setups of other branches can sit between a push and its `pb`; they are decoded, not executed.

## 7. Files

| File | What |
|---|---|
| `llvm/lib/Target/RISCV/RISCVBranchSetupHoisting.cpp` | `-riscv-ns-hoist-paired-push`, `-riscv-ns-hoist-push-after-target`; the visiting order and the paired push's in-block move in `scheduleBranchSetup` |
| `llvm/lib/Target/RISCV/RISCVTargetMachine.cpp` | `-riscv-ns-branch-cond-lead` and its two refinements; `RISCVNSBranchConditionLead`, `isConstantChain`, added in `createMachineScheduler` |
| `llvm/test/CodeGen/RISCV/ns-condition-push-placement.ll` | each option against the default |

The measurements and binary checks behind sections 1, 4 and 5 are in the project's `bmovc-placement.md` (outside this repository, in the riscv-pbtb `docs/infra`).
