# Non-Spec optimization guide

What the Non-Spec compiler flags do, when to change them, and what to watch for. It covers `riscv-ns-*` options in `llvm/lib/Target/RISCV`, plus the two loop fission options that do not have that prefix, and the `-mtune=pbtb-o3` tuning (section 9). Originally written against `302081b0c246` (branch `call-target-hoisting`), 2026-11-12. Version promotion and branchless select coverage was added against `48bfcf153beb`, 2026-11-14, and `pbtb-o3` against `8f90da2b2365`, 2026-12-07. Brought up to date 2026-12-20 against `2a1a1c9579fd` plus the condition queue cap at 63:
- the B-register save fix and its pass (2.7, 4);
- jumps to the next block are dropped at expansion (5.1);
- the queue depth is 63 (3.1, 3.3);
- the sha caveat (1.4), the gem5 recipe (6.3) and a new section on known issues (10).

The pipelining survey, `-riscv-ns-swp-survey` (2.8), was added the same day, on top of `a1073bf94e6f`. On 2026-12-21, speculative pipelining (2.3) and shift recurrences (2.5) became on by default; their flags are now `-riscv-ns-disable-swp-speculative` and `-riscv-ns-disable-swp-shift-recurrences`. Toggles (2.6) followed the same day: `-riscv-ns-disable-swp-toggles`. On 2026-12-22, on top of `5515634b58f3`, condition push placement (5.9 to 5.11) was added, on by default: a conditional `pb`'s push moves away from its `pb`, and the scheduler computes the condition early in its block. Its flags turn it off with `=false` (`=0` for the lead).

The other files in `ns-docs/` hold the design and measurements behind the newer options. This guide links to them and does not repeat them. The original example outputs in sections 2–5 came from the `llc-dev` build at `302081b0c246` and have not been regenerated for the newer defaults.

---

## 1. Before you start

### 1.1 Quick reference

| Flag | Default | Section |
|---|---|---|
| `-riscv-ns-disable-version-promote` | version promotion on | [7](#7-version-promotion) |
| `-riscv-ns-version-promote-max-loop-size=N` | 256 | [7](#7-version-promotion) |
| `-riscv-ns-version-promote-max-range=N` | 16777216 bytes (16 MiB) | [7](#7-version-promotion) |
| `-riscv-ns-version-promote-max-checks=N` | 8 | [7](#7-version-promotion) |
| `-riscv-ns-branchless-select` | true | [8](#8-branchless-integer-selects) |
| `-riscv-ns-disable-software-pipelining` | pipelining on | 2.1 |
| `-riscv-ns-swp-distance=N` | 16 (max 62) | 2.2 |
| `-riscv-ns-disable-swp-speculative` | speculative pipelining on | 2.3 |
| `-riscv-ns-swp-speculative-distance=N` | 4 (max 62) | 2.4 |
| `-riscv-ns-disable-swp-shift-recurrences` | shift recurrences on | 2.5 |
| `-riscv-ns-disable-swp-toggles` | toggles on | 2.6 |
| `-riscv-ns-swp-max-slice-size=N` | 16 | 2.7 |
| `-riscv-ns-swp-max-loop-size=N` | 256 | 2.7 |
| `-riscv-ns-swp-max-prologue-size=N` | 512 | 2.7 |
| `-riscv-ns-swp-max-function-branches=N` | 32 | 2.7 |
| `-riscv-ns-swp-survey=<file>` | off (analysis only) | 2.8 |
| `-riscv-ns-disable-pred-loads` | predicated loads in pipelining on, with `xnspload` | 2.9 |
| `-riscv-ns-swp-pred-load-distance=N` | 1 | 2.9 |
| `-riscv-ns-disable-ir-loop-fission` | IR fission on | 3.1 |
| `-disable-loop-fission-decomposed-branch` | machine fission on | 3.2 |
| `-loop-fission-queue-depth=N` | 63 (max 63) | 3.3 |
| `-riscv-ns-disable-hardware-loops` | hardware loops on | 4 |
| `-riscv-ns-disable-split-exit-jumps` | splitting on | 5.1 |
| `-riscv-ns-disable-branch-setup-hoisting` | hoisting on | 5.2 |
| `-riscv-ns-disable-cross-bb-hoisting` | cross-block hoisting on | 5.3 |
| `-riscv-ns-hoist-max-freq-ratio=N` | 2 (0 = no limit) | 5.4 |
| `-riscv-ns-disable-hoist-freq-from-best` | new rule on | 5.5 |
| `-riscv-ns-disable-call-target-hoisting` | call-target hoisting on | 5.6 |
| `-riscv-ns-hoist-call-target-max-freq-ratio=N` | 1 (0 = no limit) | 5.7 |
| `-riscv-ns-disable-branch-reg-hints` | hints on | 5.8 |
| `-riscv-ns-hoist-paired-push` | true | 5.9 |
| `-riscv-ns-hoist-push-after-target` | true | 5.10 |
| `-riscv-ns-branch-cond-lead=N` | 8 (0 = off) | 5.11 |
| `-riscv-ns-branch-cond-lead-weak-edges` | true | 5.11 |
| `-riscv-ns-branch-cond-lead-skip-constants` | true | 5.11 |
| `-mtune=pbtb-o3` (a Clang option, not `-mllvm`) | generic tuning | [9](#9-tuning-for-the-gem5-core) |

Everything is on by default except the survey (`-riscv-ns-swp-survey`), which only writes a report. The three feature disables of 2.3, 2.5 and 2.6 only set the default: a loop's annotation can still turn the feature on for that loop ([loop annotations](loop-annotations.md)). The pass disables are compile-wide kill switches.

### 1.2 Passing the flags

- All of them are hidden `cl::opt`s, so `llc --help-hidden` lists them.
- With `llc`, pass them directly. With `clang`, pass each one through `-mllvm`:
  `clang -O2 -mllvm -riscv-ns-disable-swp-toggles -mllvm -riscv-ns-swp-speculative-distance=3 ...`
- **Version promotion runs during IR optimization.** Set its controls in Clang
  or `opt`; ordinary `llc` does not run that pipeline, and cannot undo promotion
  already present in its input. `riscv-ns-version-promote` is an `opt` pass name,
  while `-riscv-ns-disable-version-promote` is its disable option.
- A flag supplies defaults for the whole compile. Clang also accepts
  [`#pragma clang loop riscv_ns_*` hints](loop-annotations.md), lowered to
  per-loop IR metadata, for independent pass controls,
  distances, feature gates, size limits, fission depth and force. Explicit
  pass-disable flags remain compile-wide kill switches. Version promotion and
  branchless select have no pass-specific loop annotations.
- **At `-O0`,** version promotion, IR loop fission, decide/act splitting and branch condition pipelining are not added to the pipeline. Hardware loops, machine fission, exit-jump splitting and hoisting still run. Branchless select has no optimization-level gate of its own.
- **With GlobalISel** (`-global-isel`), IR loop fission and branch condition pipelining do nothing. Only SelectionDAG selects the queue intrinsics. The branchless select fallback is also specific to SelectionDAG.

### 1.3 The passes, in pipeline order

| | Pass or lowering (`-debug-only` name for passes) | File | Its flags |
|---|---|---|---|
| Optimizer IR | Version promotion (`riscv-ns-version-promote`), at the vectorizer-start extension point | `RISCVNSVersionPromote.cpp` | [7](#7-version-promotion) |
| IR | Non-Spec metadata validation (`riscv-ns-loop-metadata`) | `RISCVNSLoopOptions.cpp` | [Per-loop metadata](loop-annotations.md) |
| IR | IR loop fission (`riscv-ir-loop-fission`) | `RISCVIRLoopFission.cpp` | 3.1 |
| IR | Decide/act splitting (`riscv-decide-act`) | `RISCVLoopDecideAct.cpp` | [Decide/act](decide-act.md) |
| IR | Branch condition pipelining (`riscv-branch-condition-pipelining`) | `RISCVBranchConditionPipelining.cpp` | 2.x |
| IR | Generic `HardwareLoops`, which asks `RISCVTTIImpl::isHardwareLoopProfitable` | `RISCVTargetTransformInfo.cpp` | 4 |
| SelectionDAG | Branchless integer select fallback in `lowerSELECT` (not a separate pass) | `RISCVISelLowering.cpp` | [8](#8-branchless-integer-selects) |
| Before RA | Machine loop fission (`riscv-loop-fission-decomposed-branch`) | `RISCVLoopFission.cpp` | 3.2, 3.3 |
| Before RA | The condition lead, a DAG mutation in the machine scheduler (`machine-scheduler`) | `RISCVTargetMachine.cpp` | 5.11 |
| After RA | Pseudo expansion (`riscv-expand-pseudo`) | `RISCVExpandPseudoInsts.cpp` | 5.1 |
| After RA | Branch setup hoisting and B-register hints (`riscv-branch-setup-hoisting`), then the B-register allocator | `RISCVBranchSetupHoisting.cpp` | 5.2 to 5.8 |
| After the B-register allocator | Unused callee-saved B-register saves removed (`riscv-prune-branch-reg-saves`) | `RISCVPruneBranchRegSaves.cpp` | none (2.7, 4) |

The order matters:

- **Version promotion can expose later opportunities.** Hoisting a loop-bound
  load can make the fast loop counted, and cleanup after promotion can turn
  conditional register updates into selects for branchless lowering.
- **An earlier pass takes loops away from a later one.** Pipelining skips a loop that IR fission split, because the split loop contains queue intrinsics. Machine fission skips loops that IR fission marked (`riscv.loop-fissioned`) and rejects a pipelined kernel. It can still split the drain loop that pipelining leaves behind (3.2).
- **Machine fission only works on hardware loops,** so it does nothing with `-riscv-ns-disable-hardware-loops`.

### 1.4 Seeing what a flag did

| Tool | What it shows |
|---|---|
| `-pass-remarks=riscv-ns-version-promote` / `-pass-remarks-missed=riscv-ns-version-promote` | Promoted location and overlap-test counts, or memory-range/check failures. Use with `opt`, or Clang's `-Rpass` / `-Rpass-missed`. Early eligibility skips are not all diagnosed. |
| `-pass-remarks=riscv-branch-condition-pipelining` | Each pipelined loop and its distance. Without `-g`, the location prints as `<unknown>:0:0`. |
| `-pass-remarks-missed=riscv-branch-condition-pipelining` | Branch-budget rejections and reasons annotated requests were blocked. |
| `-pass-remarks-analysis=riscv-branch-condition-pipelining` | Annotated settings, their origin, force and distance reductions. |
| `-riscv-ns-swp-survey=<file>` | Every reason each loop and each branch in it is not pipelined, not just the first, as if speculative pipelining, shift recurrences and toggles were on (2.8). Works in release builds. |
| `-debug-only=<name>` | Why each loop or setup was taken or skipped. The names are in 1.3. Needs an assertion build such as `llc-dev`. |
| `-stats` | The counters below. Also needs an assertion build. |
| `-stop-after=<name>` | The IR or MIR right after one pass. |

| Pass | What `-stats` prints |
|---|---|
| version promotion | `Number of loops versioned on a memory overlap check`, `Number of loops promoted without a runtime check`, `Number of memory locations kept in registers`, `Number of loop-invariant loads hoisted`, `Number of versioned loops whose check could not be built (the original loop always runs)` |
| pipelining | `Number of loops whose conditions were pipelined`, `Number of branches given a condition queue`, `Number of loops without a trip count whose conditions were pipelined`, `Number of loops with a trip count whose toggle conditions were pipelined in place` |
| machine fission | `Number of loops split into compute/consume pairs` |
| pseudo expansion | `Number of jumps after a conditional PB moved to their own block`, `Number of jumps to the next block removed instead of expanded`, `Number of hardware loops with more than one entry` |
| hoisting | `Number of BMOV instructions able to be hoisted`, `Number of paired condition pushes moved up within their block`, `Number of instructions the paired condition pushes moved above`, `Number of BMOVS hoisted less far to keep enough B-registers free`, `Number of branches given a preferred B-register`, `Number of hoist points rejected for running too often compared with a point the setup was already hoisted to` |
| save pruning | `Number of callee-saved B-registers saved but never assigned` |

IR fission has no counter. With `-debug-only`, it prints `fission: transformed <function> trip count <n>`.

Branchless select has no dedicated remarks or counters. Compare assembly with
`-riscv-ns-branchless-select=false`; the flag controls the integer fallback,
so existing combines and native conditional instructions can still avoid branches.

**Static instruction counts are misleading here.** Most of these flags move instructions rather than add or remove them. For example, with `-riscv-ns-disable-branch-setup-hoisting`, `clamp_below` (below) still has 28 instructions, but two setups go back into the loop body. Compare committed instructions and cycles in gem5. Before you credit a flag with a change in cycles, rule out two things (`call-target-hoisting.md` 7.6 to 7.8, `setup-placement.md` 6):

- gem5's fetch buffer is 16 bytes. Moving a hot loop by a few bytes changed cycles by up to 27% with the same committed instructions. Compare `simInsts` and `fetch.cacheLines` first.
- Before gem5 `d10b1e27dc` (2026-12-13), `sha`'s cycles varied with code layout through gem5's store-set predictor, so they couldn't be used. The table it used was direct-mapped, untagged and indexed by `PC >> 2`, so moving code changed which loads aliased which stores. Since that commit, the table is 4,096 entries, 4-way, with 8-bit tags, indexed from PC bit 1, and the squash and release bugs are fixed. sha's cycles no longer depend on layout. Results from before it, for any program, are not comparable with results after it.

### 1.5 The examples

Each kernel was compiled with `clang --target=riscv64-unknown-linux-gnu -O2 -fno-unroll-loops -S -emit-llvm`, then with `llc -mtriple=riscv64 -mattr=+m -O2` plus the flag being discussed. The listings below are trimmed to the relevant lines. The kernel used most often:

```c
// A counted loop whose branch reads a load.
void clamp_below(const int *restrict a, int *restrict out, long n, int t) {
  for (long i = 0; i < n; i++)
    if (a[i] < t)
      out[i] = t;
}
```

---

## 2. Branch condition pipelining

A `pb` takes its condition from a FIFO in its B-register. Each `bmovc_*` appends a bit, and each `pb` consumes one. When the condition is computed just before the branch, the front end reaches the `pb` before the bit exists. This pass computes the condition D iterations ahead, so the bit is normally already queued.

- **A loop with a trip count** gets a guard (`tc <= D` runs the original loop only), then a prologue that queues the first D conditions, then a kernel that runs `tc - D` iterations and pushes the condition of iteration `i + D` while it pops iteration `i`. The original loop then runs the last D iterations ("drain"). Both the kernel and the drain become hardware loops.
- **A loop without a trip count** (2.3), **or one whose conditions read only toggles** (2.6), is rewritten in place. There is no guard, kernel copy or drain. Conditions left in the queue when the loop exits are discarded by the reset the next time the loop is entered.

The header comment of `RISCVBranchConditionPipelining.cpp` has the full design. A loop qualifies only if all of these hold:

- It is innermost, in loop-simplify form, and exits only at its latch.
- Each pipelined branch runs exactly once per iteration, so its block dominates the latch.
- The condition is computed from loop invariants, induction variables, simple loads and side-effect-free instructions.
- The loop contains no call except to pure intrinsics, no `alloca`, no EH pad, no address-taken block and no lifetime marker.
- No store in the loop can write what the condition loads during the D iterations it is computed ahead. Otherwise that branch's distance is shortened, or the branch is dropped.
- It has a computable trip count, unless 2.3 or 2.6 applies.

The queue's setups (`bmovs`/`bmovt`) stay where the pipeliner puts them: the hoisting pass never moves a queue's setups.

`clamp_below` at the defaults:

```
Loop for.body:
  pipelining   br i1 %cmp1, label %if.then, label %for.inc 16 iterations ahead
```

```asm
	li	a4, 16
	bmovc_bgeu	b1, a4, a2        # guard: tc <= 16 goes to the original loop
	pb	b1
.LBB0_2:                          # %swp.ph
	bmovs	b5, .Lns_q_0              # the queue, reset on every entry
	bmovt	b5, .LBB0_3
	lw	a4, 0(a0)                     # prologue: the conditions of iterations 0 to 15
	bmovc_bge	b5, a4, a3
	...                               # 14 more load/push pairs
	lw	a4, 60(a0)
	bmovc_bge	b5, a4, a3
	...
.LBB0_4:                          # %for.body.swp, the kernel
	lw	a4, 0(a5)                     # a5 = &a[i + 16]
	bmovc_bge	b5, a4, a3            # pushes iteration i + 16
	pb	b5                            # pops iteration i
```

- In this kernel, each iteration has the same number of instructions as the original loop: the push takes the place of the `bmovc` that came before the `pb`.
- The cost is the guard, the 32-instruction prologue on every entry, and the drain. The function grows from 28 to 94 instructions.

### 2.1 `-riscv-ns-disable-software-pipelining`

- **Default:** off, so pipelining runs (above `-O0`).
- **With the flag,** the pass does nothing. Every loop branch computes its condition right before its `pb`, and none of the other `-riscv-ns-swp-*` flags has any effect.
- **Use it** as the A/B baseline, to rule the pass out when chasing a crash or miscompile in a pipelined loop, or for code size (`clamp_below`: 94 down to 28 instructions).
- **Side effect:** loops that pipelining would have rewritten become available to machine fission (3.2).

### 2.2 `-riscv-ns-swp-distance=N`

- **Default:** 16. Values above 62 are cut to 62, because the FIFO holds 63 conditions, the distance plus the one pushed just before the pop.
- **Counted loops use this distance.** Loops pipelined in place use 2.4;
  counted toggle analysis can also cap that distance by the counted distance.
  A value of zero disables every SWP path on loops that inherit it. A positive
  local `llvm.loop.riscv.ns.swp.distance` can override that zero.
- **A larger N** gives the condition more time to arrive, but:
  - the prologue computes N conditions on every entry to the loop (32 instructions for `clamp_below` at 16);
  - an entry with `tc <= N` runs only the original loop and pays for the guard;
  - a loop whose maximum trip count is known to be at most N is not pipelined (`never runs more than N iterations`).
- **A smaller N** suits short loops that are entered often. More of them qualify, and each entry costs less.
- **The distance can end up shorter than N:** `-riscv-ns-swp-max-prologue-size` (2.7) and the store check above can each shorten it per branch.
- **Measured:** no sweep of this option for counted loops is recorded in `ns-docs`. 16 has not been tuned. The only sweep (2.4) was for loops without a trip count.
- **Example:** `-riscv-ns-swp-distance=4` on `clamp_below` prints `4 iterations ahead`. `=100` prints `62 iterations ahead`.

### 2.3 `-riscv-ns-disable-swp-speculative`

- **Default:** speculative pipelining is on. It was opt-in, as `-riscv-ns-swp-speculative`, until 2026-12-21.
- **The flag** turns it off for the compile. Like the loop annotation `riscv_ns_swp_speculative`, it only sets a default: an annotation on a loop wins.
- **When it is on,** a loop without a computable trip count (typically a `while`) is also pipelined, provided every instruction of its conditions is safe to run for an iteration that never happens. That rules out loads and any division that could trap. The cloned instructions drop flags such as `nsw`.
- The loop is rewritten in place (section 2). Its latch condition, which in a `while` is the loop's own test, can be pipelined too.
- Its distance comes from 2.4.
- **Example:**

  ```c
  long first_square(long a, long n) {
    long i = 0;
    while (i * i + a * i < n)
      i++;
    return i;
  }
  ```

  ```
  default:                 trip count is not computable, pipelining speculatively
                           pipelining   br i1 %cmp, ... 4 iterations ahead
  -riscv-ns-disable-swp-speculative:
                           trip count is not computable
  ```

- **Measured** (`swp-speculative.md` 5c):
  - On 192 generated while-loops, 36% fewer cycles than with the flag off and within 8% of vanilla, for 1.6% more instructions. All outputs matched vanilla.
  - In MiBench, only fft's `NumberOfBitsNeeded` changes on its own. It showed no speedup, because it runs rarely and only for a few iterations.
  - **When it was made the default** (2026-12-21), with 2.5, in the workspace build (musl `f2fac71`, gem5 `d10b1e27dc`): see 2.5.
- **It does not help** a loop whose condition loads, such as `while (*p)`: loads are always rejected.
- For loops that shift a value each iteration, combine it with 2.5.

### 2.4 `-riscv-ns-swp-speculative-distance=N`

- **Default:** 4. Values above 62 are cut to 62.
- **This is the distance for every loop pipelined in place:** loops without a trip count (2.3) and toggle loops (2.6). It also sets the toggle loops' distance when speculative pipelining is off.
- **Why 4:** every entry computes up to N conditions for iterations that may never run, and these loops often run only a few dozen iterations.
- **Measured** (`swp-shift-recurrences.md` 7.3, 9). On bitcount small, with 2.3 and 2.5 on and the fixed gem5:

  | N | 1 | 2 | 3 | 4 | 8 | 16 |
  |---|---|---|---|---|---|---|
  | Cycles, × vanilla | 1.80 | 1.85 | **1.75** | 1.77 | 1.85 | 1.92 |
  | Mispredicts | 87,848 | 87,761 | 12,745 | 12,713 | 38,043 | 27,970 |

- **Avoid 1 and 2:** about 75,000 extra mispredicts, one per call, remain at those distances, and their cause has not been traced.

### 2.5 `-riscv-ns-disable-swp-shift-recurrences`

- **Default:** shift recurrences are on. They were opt-in, as `-riscv-ns-swp-shift-recurrences`, until 2026-12-21. The flag sets the default, as in 2.3.
- **When they are on,** `x = x >> c` or `x = x << c` (`lshr`, `ashr` or `shl` by a constant) counts as an induction variable: in iteration j, x is `x0` shifted by `j × c`.
- **Most of these loops have no trip count** (`while (x) { ...; x >>= 1; }`), so they also need 2.3. In a counted loop, a shift uses 2.2's distance.
- **Example,** bitcount's `bit_shifter`:

  ```c
  for (i = n = 0; x && (i < (sizeof(long) * 8)); ++i, x >>= 1)
    n += (int)(x & 1L);
  ```

  | Flags | Debug output |
  |---|---|
  | none (both on) | `pipelining br i1 %1, ... 4 iterations ahead` |
  | `-riscv-ns-disable-swp-shift-recurrences` | `cannot compute ahead: br i1 %1, ...` |
  | `-riscv-ns-disable-swp-speculative` | `trip count is not computable` |

- **Measured** on bitcount small, with both flags at default distances (`swp-shift-recurrences.md` 6.2, 9.4): cycles fall from 2.15× to 1.77× vanilla, and stall cycles behind a `pb` from 12.40M to 4.38M. Instructions rise from 43.66M to 50.57M.
- **Not handled:** `x &= x - 1` (bitcount's `bit_count`) has no closed form and still stalls.
- **Measured when 2.3 and 2.5 were made the default** (2026-12-21; small inputs, gem5 `d10b1e27dc`, against both off):
  - **Code:** only 7 MiBench programs change: bitcount, cjpeg, fft, gs, lame, madplay and pgp. Nothing in musl or compiler-rt that MiBench links changes.
  - **Cycles:** jpeg encode −1.3%, fft −1.0%, pgp encrypt −0.7%, lame −0.6%, mad −0.2%, bitcount +0.4%. Ghostscript, the only other program that changes, was not measured (its run had not finished).
  - **Outputs:** all six measured runs match vanilla.
  - **bitcount barely gains now:** `bit_shifter` is inlined into `main`, where the function branch budget (2.7) stops its loop from being pipelined. Only `ntbl_bitcnt` changes: its pb stall falls from 0.56M to 0.15M cycles, but its in-place prologue costs about as much (instructions +3.4%).

### 2.6 `-riscv-ns-disable-swp-toggles`

- **Default:** toggles are on. They were opt-in, as `-riscv-ns-swp-toggles`, until 2026-12-21. The flag sets the default, as in 2.3.
- **When they are on,** a value flipped every iteration (`x = !x`, or `x ^= m` with `m` invariant) counts as an induction variable.
- **How the loop is rewritten:**
  - If every pipelined condition of the loop reads only toggles, with no loads, the loop is pipelined in place even when it has a trip count, at 2.4's distance. Its latch stays an ordinary counted exit.
  - Otherwise, the toggle is just another induction variable in a counted loop, at 2.2's distance.
- **Example,** ADPCM's `bufferstep` pattern:

  ```c
  for (int i = 0; i < n; i++) {
    ...
    if (step) { ... } else { ... }
    step = !step;
  }
  ```

  ```
  default:  pipelining   br i1 %step.09, ... 16 iterations ahead
            every condition reads only toggles, pipelining in place 4 iterations ahead
  -riscv-ns-disable-swp-toggles:
            cannot compute ahead:   br i1 %step.09, label %if.else, label %if.then
  ```

- **Evidence** (`swp-toggles.md` 6 to 9):
  - Only ADPCM's code changes among the 27 MiBench workloads that build.
  - Its loops match a hand-edited version that the gap analysis measured at about 11% (encode) and 17% (decode) fewer cycles.
  - **Measured when it was made the default** (2026-12-21; small inputs, gem5 `d10b1e27dc`, against toggles off): only ADPCM's code changes in MiBench, musl and compiler-rt. Decode: −3.7% cycles, pb stall 2.06M to 0.01M cycles. Encode: cycles unchanged, although its pb stall falls from 1.72M to 0.01M; its other branches set its pace. Outputs match vanilla.
  - **Why it is safe as a default:** it only adds loops the pass rejected before. A toggle at distance D is the toggle itself or one `xor`, so each entry of an in-place loop costs a queue reset and D pushes, with no loads. The one way it can cost cycles is through the function branch budget (2.7): a toggle loop pipelined first can leave too little budget for a hotter loop later in the same function. That happens nowhere in MiBench.

### 2.7 Size limits

| Flag | Default | What it limits | When it is hit | Debug output |
|---|---|---|---|---|
| `-riscv-ns-swp-max-slice-size` | 16 | IR instructions in the loop that compute one branch's condition | That branch is not pipelined | `cannot compute ahead: <br>` |
| `-riscv-ns-swp-max-loop-size` | 256 | IR instructions in the loop, for every loop, including those pipelined in place | The loop is not pipelined | `loop is too large to duplicate` |
| `-riscv-ns-swp-max-prologue-size` | 512 | The loop's prologue, in IR instructions. Each branch costs `distance × (slice + 1)`, and branches are served in block order | Later branches get a shorter distance | `pipelining ... K iterations ahead`, with K below the distance |
| `-riscv-ns-swp-max-function-branches` | 32 | An estimate of the B-registers the function needs: one per branch, return and call, plus the branches each pipelined loop adds | The loop is not pipelined | missed remark `not pipelining branch conditions: the function could run out of branch registers` |

Examples on `clamp_below`: `max-slice-size=1` gives `cannot compute ahead`, `max-loop-size=4` gives `loop is too large to duplicate`, `max-prologue-size=10` gives `2 iterations ahead`, and `max-function-branches=8` gives the missed remark.

**Be careful raising `-riscv-ns-swp-max-function-branches`.** There are 32 B-registers. The B-register allocator runs after frame finalization and cannot spill or copy one B-register into another. When a function uses more B-registers than can be assigned, the hoisting pass places the most frequently run branches first and moves the later branches' `bmovs` less far. Watch `Number of BMOVS hoisted less far to keep enough B-registers free` in `-stats`.

If the allocator still runs out, the compile stops with an error that names the function (from `riscv-prune-branch-reg-saves`). It no longer crashes in the printer or in operand lowering.

### 2.8 `-riscv-ns-swp-survey=<file>`

- **Default:** off. The option is analysis only: the pass's decisions and the generated code are the same with or without it (checked on all 779 MiBench objects).
- **What it does:** appends to `<file>` one record per function with loops, one per loop and one per conditional branch in a loop. Each loop and branch record lists **every** reason it would not be pipelined, not just the first one the pass stops at. They are evaluated as if speculative pipelining, shift recurrences and toggles were all on, even where disabled. Each loop record also says what the pass did in this compile (`status=`).
- **Use it** to find out what really blocks a loop, or to count blockers across a program. For example, with `-riscv-ns-disable-swp-speculative`, remarks report "trip count is not computable" for a list walk. The survey also shows `ld-chase` and `rec-chase` for its condition, and `fn-branch-budget` if the function is too large.
- **Pass `-g`** (`-gline-tables-only` is enough) so the records carry file, line and column for matching profiles. Delete the file before a new build, since it is only ever appended to. Parallel compiles can share it.
- [swp-survey.md](swp-survey.md) has the record format, every tag, how it was checked, and what it found on MiBench.

`count_key` (`for (; p; p = p->next) c += p->key == k;`, from `ns-branch-condition-pipelining-survey.ll`):

```
F	survey.c	count_key	7
L	survey.c	count_key	loop	-	0	0	depth=1,no-tc,size=12,status=rejected
B	survey.c	count_key	loop	-	0	0	ld-chase,rec-chase,recld-chase,slice=3
B	survey.c	count_key	loop	-	0	0	latch,ld-chase,rec-chase,recld-chase,slice=2
```

---

### 2.9 `-riscv-ns-disable-pred-loads`

- **Default:** on, but only where the subtarget has `xnspload` (the predicated loads, [predicated-loads.md](predicated-loads.md)). Without the feature, or with the flag, the pass behaves exactly as before. This was checked on every MiBench, musl and compiler-rt object.
- **What it does:** in loops without a trip count (2.3), two things are now computed ahead:
  - chases, `p = p->next`, by a run-ahead copy of the pointer;
  - the loads of conditions, as predicated loads that are on only if their iteration runs.
- **Two predicates:**
  - **`ld.nz`,** on the pointer each load goes through, for loops that run exactly while the chased pointer is non-null (dijkstra's walk). It costs no extra instruction.
  - **A validity bit,** the and of the latch's continue conditions, for other chase loops (lout's `Child()`, circular lists, key searches).
- **Not affected:** loops that load but chase nothing (scans) are rejected as before.
- **Distance:** `-riscv-ns-swp-pred-load-distance=N` sets how far ahead the branches that need predicated loads are computed (default 1, at most the speculative distance of 2.3); the loop's other branches keep theirs. A chase is serial however far ahead its copy runs, so a larger D only lengthens each entry's prologue.
- **Details:** [predicated-loads.md](predicated-loads.md) §7 has the rules, why each predicate is safe, the rejections and the tests.
- **Remarks:** `-pass-remarks-analysis=riscv-branch-condition-pipelining` reports `computing ahead with predicated loads ...` with the predicate. Missed remarks name each rejection (`its condition cannot be computed ahead with predicated loads: ...`).
- **No annotation yet:** unlike 2.3, 2.5 and 2.6, it has no loop annotation; the flag is compile-wide.
- **Evidence** (2026-12-21; small inputs, gem5 `1ed42ea424`, against the same compiler with `-riscv-ns-disable-pred-loads` and the same function branch budget):
  - **dijkstra: −17.2% (small) and −19.3% (large) cycles,** but only with `-riscv-ns-swp-max-function-branches` raised. Its walks are inlined into `dijkstra()`, which the budget (2.7) blocks. With the default budget, no predicated load runs in dijkstra.
  - **typeset: −0.1%.** Its loops are lout's `Child()` walks (the validity bit), about 1.4 iterations per entry, so there is little to gain.
  - **The distance:** in a sweep (`-riscv-ns-swp-speculative-distance`, which sets it for every loop pipelined in place), dijkstra gains the same at D = 1, 2 and 4 (−17.1%, −16.2%, −16.6%), while typeset loses more the larger D is (+0.0%, +0.7%, +2.6%). D = 4, the speculative distance, was the first default tried.
  - **Other chase loops** (measured at D = 4): ghostscript −0.7% and sphinx −0.9%; ispell, lame, jpeg, pgp and tiffmedian are within ±0.8%.
  - **Outputs:** all match vanilla.
  - **Address audits pass** (at D = 4): every address a predicated load reads while on is also read by the program.

## 3. Loop fission

Two passes split a loop with a data-dependent branch into two loops:

- a **compute loop** that only pushes each iteration's condition into a queue;
- a **consume loop** that runs the body and pops one condition per iteration.

Unlike pipelining, all the conditions are computed before the body runs, so the queue has to hold the whole trip, or a tile of it.

### 3.1 `-riscv-ns-disable-ir-loop-fission`

- **Default:** off, so IR fission runs (above `-O0`).
- **It takes a loop when all of these hold:**
  - It is innermost, its preheader ends in an unconditional branch to the header, and it has a single exit, from the latch.
  - Its trip count is a constant from 1 to 63, the condition queue's capacity (`RISCVNS::MaxQueueDepth`). The 63 is fixed in the code, not a flag.
  - Apart from the latch, it has exactly one conditional branch, in the header, testing an integer `icmp` no wider than XLEN.
  - The branch's true side is a single block that only jumps to the join and whose values are not used outside it.
  - The condition depends only on simple loads and side-effect-free instructions.
  - Every store in the loop is in that block, there is at least one, and alias analysis proves that no load in the loop aliases any store.
- **Only the first such loop** in each function is split.
- **Example:**

  ```c
  #define N 32
  void fission32(int *restrict a, int *restrict out, int t) {
    for (int i = 0; i < N; i++)
      if (a[i] < t)
        out[i] = a[i] * 3;
  }
  ```

  ```asm
  .LBB0_1:                    # %for.body.fission, the compute loop
  	lw	a4, 0(a3)
  	bmovc_bge	b5, a4, a2      # push
  	addi	a3, a3, 4
  	pb	b0                      # hardware loop, 32 iterations
  ...
  .LBB0_4:                    # %for.body, the consume loop
  	pb	b5                      # pop
  ```

- **With the flag,** the same loop is pipelined 16 ahead instead.
- **Where the two differ:** pipelining rejects a loop whose maximum trip count is at most its distance (2.2), so a constant loop of 16 iterations or fewer is left to fission.
- **Measured:** nothing recorded in `ns-docs`. Compare builds with and without the flag.

### 3.2 `-disable-loop-fission-decomposed-branch`

Note there is no `riscv-ns-` prefix.

- **Default:** off, so machine fission runs, at every optimization level.
- **It takes a loop when all of these hold:**
  - It is an innermost hardware loop, and its trip count is a constant loaded with a single `li` (`ADDI x0, imm`), so from 1 to 2047. A larger constant needs a `lui`, and the loop is rejected with `trip count is not a positive constant`.
  - It has exactly one data branch and a single exit, from the latch.
  - The branch's condition has no dependence that blocks the split.
  - It is not a loop IR fission marked, and the function is not `_start` or `_exit`.
- **Tiling:** a trip count above the queue depth (3.3) is split into tiles. The first tile takes `trip % depth` iterations, or the full depth if that is 0, and every later tile takes `depth`.
- **At the defaults, it mostly sees what pipelining leaves behind.** With 200 iterations of the 3.1 loop:
  - at the defaults, pipelining takes the loop. Machine fission skips the marked
    kernel, but can split the drain loop, whose trip count is the constant 16;
  - with `-riscv-ns-disable-software-pipelining`, it splits the whole loop into a tile of 11 and three of 63.
- **It does nothing with `-riscv-ns-disable-hardware-loops`.**

### 3.3 `-loop-fission-queue-depth=N`

- **Default:** 63, the capacity of a branch register's condition queue
  (`RISCVNS::MaxQueueDepth`). Values above 63 are cut to 63, and 0 disables machine fission
  on loops that inherit it. A positive local depth overrides that zero.
- **This flag is the tile size of 3.2 only.** Without metadata, IR fission's
  limit is 63. Per-loop `llvm.loop.riscv.ns.fission.queue_depth` overrides the
  whole-loop cutoff in IR fission and the maximum tile size in machine fission.
- **Lower it** to model a smaller queue in hardware. Each extra tile reruns the tile's setup. For example, `=16` turns the 200-iteration loop into one tile of 8 and twelve of 16.

---

## 4. `-riscv-ns-disable-hardware-loops`

- **Default:** off, so hardware loops are on.
- **What the default does:** `isHardwareLoopProfitable` returns true for every loop the generic `HardwareLoops` pass can convert. Profitability is not checked yet; see the `TODO` there. A converted loop gets `bmovc_loop bN, count-1` in its preheader and a single `pb bN` at its latch, and no compare.
- **With the flag,** loops keep their compare. On `clamp_below` with pipelining off:

  | | Preheader | Latch, every iteration |
  |---|---|---|
  | hardware loop | `bmovc_loop b2, -1(a2)` | `addi`, `addi`, `pb b2` |
  | with the flag | `slli`, `add` (the end pointer) | `addi`, `addi`, `bmovc_beq b2, a0, a2`, `pb b2` |

- **Cost in a loop with a call:** the loop's B-register has to survive the call, so it is a callee-saved one (B24 to B31), which the prologue saves with `bpush` and the epilogue restores with `bpop`. In `relax` (5.1), that is `bpush b24, 0(sp)` with a 48-byte slot.
- **How many are saved** (since `f8bdb436cf9d`, 2026-12-12):
  - The frame is laid out before the B-registers are allocated, and hoisting can later bring loop setups together. So the prologue saves an upper bound: one callee-saved B-register for each hardware loop or queue whose loop contains a call, up to the 8 free ones.
  - After the B-register allocator, `RISCVPruneBranchRegSaves` deletes the `bpush`/`bpop` of each saved register the allocator did not use. The 48-byte slot stays, since the frame is already laid out.
  - Hoisting does not use the spare registers, so its decisions are the same as before.
  - Cost: stack only, for example 240 bytes in bitcount's `main`. A frame that grows past 2 KiB needs one more instruction to adjust `sp`.
  - Before this fix, two such loops whose setups hoisting moved into the same block crashed the compiler ("Unhandled encodeInstruction length", or "lowerOperand: unknown operand type"): susan, djpeg, lame and ghostscript sources.
- **More than 8 nested counted loops around a call** still stop the compile ("only 8 callee-saved branch registers"; section 10).
- **Loops with two entries:** block placement can tail-duplicate a hardware loop's header into both its preheader and its latch. Since `3e025fdf086c`, pseudo expansion pairs such a loop with its setup (counter `Number of hardware loops with more than one entry`); before, it stopped with "has no PseudoLoopSetup of its own".
- **Interplay:** the kernel and drain loops from pipelining become hardware loops, and machine fission (3.2) needs hardware loops.

---

## 5. Branch setup placement

Every `pb` needs a `bmovs` (the source: the `pb`'s own address) and a `bmovt` (the target), and a conditional one also needs a `bmovc`. `RISCVExpandPseudo` puts these setups right before their `pb`. `RISCVBranchSetupHoisting` then moves them up the dominator tree, so the target is known early and loop-invariant setups leave their loops. After that, it gives each branch a preferred B-register, and the B-register allocator runs.

These rules always apply and no flag changes them:

- A setup stops at a call, inline asm, an indirect branch, or anything it depends on.
- A setup is never left in a loop it was not in, but it can pass through one to a block before it.
- A queue's setups from pipelining never move.
- A setup never passes an earlier setup of its own branch, so the code keeps `bmovs`, `bmovt`, `bmovc` in this order. A `bmovc` never passes its own `pb`, and a loop branch's paired `bmovc` never leaves its block (5.9).
- When a function uses more B-registers than can be assigned, each `bmovs` moves only as far as keeps the number live at once within that. The most frequently run branches are placed first.

The examples in this section use `-riscv-ns-disable-software-pipelining` to keep them short. `relax` and `straight` contain calls, so pipelining would leave them alone anyway.

### 5.1 `-riscv-ns-disable-split-exit-jumps`

- **Default:** off, so splitting is on. This one is in `RISCVExpandPseudo`.
- **What the default does:** when a block ends in a conditional `pb` followed by a jump, the jump and its setup move into a new block after the conditional, so the setup runs only when the jump does.
- **With the flag,** the setup stays in the conditional's block, and the hoisting pass moves it above the conditional `pb`. It then runs every time that block runs. In a loop's last block, if the loop has a call that keeps the setup in the loop, that means every iteration.
- **Example:**

  ```c
  void enqueue(int);
  void relax(int *dist, const int *w, int n, int d) {
    for (int i = 0; i < n; i++) {
      int nd = d + w[i];
      if (nd < dist[i]) { dist[i] = nd; enqueue(i); }
    }
  }
  ```

  ```asm
  .LBB0_2:                    # %if.end, the latch
  	addiw	s1, s1, 1
  	addi	s0, s0, 4
  	addi	s3, s3, 4
  	pb	b24                     # hardware loop
  # %bb.6:                    # the exit jump, in its own block
  	bmovs	b3, .Lns_j_1            # with the flag, these two move up into
  	bmovt	b3, .LBB0_5             # the latch and run every iteration
  	pb	b3
  ```

- **Measured** (`setup-placement.md` 6): committed instructions fell in dijkstra (-5.18%), stringsearch (-3.32%), qsort (-2.92%) and bitcount (-2.08%). Cycles moved by about 1% or less.
- **Don't use it with `-verify-machineinstrs`.** The verifier fails with `Non-terminator instruction after the first terminator`, because between pseudo expansion and hoisting the setup sits after the conditional `pb`. That was also the behavior before splitting was added.

**Jumps to the next block (always on, no flag; `8619bbd2f20d`, 2026-12-13).**
- Block placement can't delete the jump after a hardware loop, because `analyzeBranch` refuses `PseudoLoopEnd` + `PseudoBR`. So after placing the jump's target right behind it, the jump stayed: a `bmovs`, a `bmovt` and a `pb` that do nothing.
- `RISCVExpandPseudo` now erases a `PseudoBR` that ends its block and targets the next block, instead of expanding it. No later pass reorders blocks.
- In MiBench this removes 1,737 jumps, 1,701 of them right after a hardware loop's `pb`: 5,211 instructions, 0.5% of the code.
- The counter is `Number of jumps to the next block removed instead of expanded`.
- **Left:** about half of the hardware loops still end in a jump to a block that is not next. Removing those needs `analyzeBranch` to understand loop ends. In gem5 they are under 0.6% of committed `pb`s in most programs, and at most 2.4% (fft).

### 5.2 `-riscv-ns-disable-branch-setup-hoisting`

- **Default:** off, so hoisting runs.
- **With the flag,** no setup moves. Each one runs right before its `pb`, every time the `pb` runs, so the setups of a loop's branches run on every iteration. The register hints (5.8) still apply unless you turn them off too.
- **Example,** `clamp_below`: by default, the `bmovs`/`bmovt` of all seven branches are at the function entry. With the flag, each stays by its `pb`, so the setups of the loop body's branch run on every iteration.
- **Use it** as an A/B baseline, or to rule hoisting out when chasing a bug.

### 5.3 `-riscv-ns-disable-cross-bb-hoisting`

- **Default:** off.
- **With the flag,** setups move only within their own block, up to the first hazard. In `clamp_below`, the body branch's `bmovs` moves above the load but stays in the loop.
- **Use it** to measure how much of hoisting's effect comes from leaving the block.

### 5.4 `-riscv-ns-hoist-max-freq-ratio=N`

- **Default:** 2. 0 means no limit.
- **The rule:** as a setup walks up the dominator tree, any dominator that runs more than N times as often as the coolest point already reached is passed over. The walk does not stop there, so a cooler block further up can still take the setup.
- **Why:** a setup placed above a rarely taken test runs whether or not the rare path is taken.
- **Example:**

  ```c
  void work(long);
  long rare(long *a, long n, int mode) {
    if (__builtin_expect_with_probability(mode == 3, 1, 0.0625))
      for (long i = 0; i < n; i++)
        if (a[i] > 0)
          a[i] = 0;
    work(0);
    return n;
  }
  ```

  At the default, the loop's 12 setups stay in the block before the loop, which runs on 1 call in 16. With `=0`, all 12 move to the function entry and run on every call.

- **Lower it** (1) and setups never move into a hotter block. **Raise it** (or use 0) and setups arrive earlier, but more of them run for branches that are never reached.
- Call targets have their own limit (5.7).
- **Measured:** no sweep is recorded.

### 5.5 `-riscv-ns-disable-hoist-freq-from-best`

- **Default:** off, so the new rule is on.
- **The default rule** compares each candidate with the coolest point reached so far. **With the flag,** it uses the old rule and compares with the setup's own block. Inside a loop body, that block's frequency includes the trip count, so the old rule lets a rarely entered loop's setups climb to the function entry.
- **Example,** `rare` above: with the flag, the setups of the loop body's branch (`b7`, `b8`) move from the block before the loop to the function entry.
- **Measured** (`setup-placement.md` 12): committed instructions fell or stayed flat in every program, for example stringsearch -1.43%, basicmath -0.41% and patricia -0.33%. Cycles stayed within noise.
- **Use it** for A/B only. Its counter is `Number of hoist points rejected for running too often ...`.

### 5.6 `-riscv-ns-disable-call-target-hoisting`

- **Default:** off, so call-target hoisting is on.
- **What the default does:** for a direct call, tail call or long jump, the target is `auipc rX, %call_plt(f)` followed by `bmovtr b, rX` (the register form of `bmovt`, printed as `bmovtr` since `2a1a1c9579fd`), and the two move as one. They have to, because the `auipc`'s `R_RISCV_CALL_PLT` relocation also patches the instruction after it.
- **With the flag,** the pair stays right before the call.
- **Where a pair stops:**
  - at an instruction that reads or writes `rX`, which keeps it below `sd ra` and below an earlier call;
  - at a terminator, if `rX` is live into a successor;
  - at a `frame-setup` instruction;
  - at a call, as for every setup.
- **Example:** in `int straight(int x, int y) { ...; return g(c); }`, the pair moves to the top of the function. In `relax`, it moves above the store and the argument move in its own block. It then stops below the call's own `bmovs`, which a hazard keeps in that block (`[Stop] Hazard on a CFG path` in the debug output). Raising the limit in 5.7 changes nothing there.
- **Measured** at the default limit, over 37 MiBench workloads (`call-target-hoisting.md` 7.4, 7.11): committed instructions unchanged and cycles -0.04% in total. Predictions made with no target known fell by 85%, but that did not turn into fewer cycles.

### 5.7 `-riscv-ns-hoist-call-target-max-freq-ratio=N`

- **Default:** 1. 0 means no limit.
- **This is 5.4's limit for call-target pairs.** At 1, a pair never moves into a block that runs more often than the coolest point it has reached.
- **2 was the first version, and it was a regression overall:** +1.46% geomean cycles, not counting sha (`call-target-hoisting.md` 7.4 to 7.6, 7.10).
  - dijkstra ran 5.4% to 5.9% more instructions and 3.4% more cycles, because `enqueue`'s pair was hoisted above the test that guards the call.
  - susan smoothing took 27% more cycles, because an 8-byte code shift pushed a hot loop across a fetch-buffer boundary.
  - qsort large ran 2.38% faster.
- **Per program:** `-mllvm -riscv-ns-hoist-call-target-max-freq-ratio=2` gets qsort large's 2.38% back. Using it everywhere brings the regressions back too.

### 5.8 `-riscv-ns-disable-branch-reg-hints`

- **Default:** off, so hints are on.
- **What the default does:**
  - Each branch's B-register gets a preferred physical register. The i-th branch in layout order prefers the i-th caller-saved B-register.
  - The hints are colored so that together they form a valid assignment, and the allocator follows them.
  - The callee-saved B-registers are left for values that live across calls.
- **Why:** fetch predicts a `pb` from the B-register whose source address matches it. If two branches share a register, each `bmovs` of one wipes the other's prediction, which happens on every iteration when both run in a loop.
- **With the flag,** the allocator takes the lowest free register.
  - With hoisting on, setups live long, so branches rarely share anyway.
  - With hoisting off, `clamp_below`'s seven branches get `b0 b1 b0 b0 b1 b1 b0` without hints, and `b0` to `b6` with them.
- Its counter is `Number of branches given a preferred B-register`.

### 5.9 to 5.11: where the condition push goes

A `bmovc` resolves at execute, so its `pb` waits at dispatch unless the push has executed by the time the `pb` is fetched. Until 2026-12-22, almost every conditional `pb`'s `bmovc` sat immediately before it (99.7% outside queues and hardware loops), with the instructions computing the condition just above. These three options move the push, and the condition, earlier. Design, checks and measurements: [condition-push-placement.md](condition-push-placement.md). The example is `ns-condition-push-placement.ll`'s `digits`:

```c
long digits(const unsigned char *s) {
  long n = 0;
  unsigned d;
  while ((d = *s - '0') < 10) { n = 10 * n + d; s++; }
  return n;
}
```

```asm
# default                        # all three off
.LBB0_2:                         .LBB0_2:
    lbu        a4, 0(a1)             slli       a4, a0, 1
    sext.w     a5, a2                slli       a0, a0, 3
    addi       a2, a4, -48           lbu        a5, 0(a1)
    bmovc_bltu b1, a2, a3            add        a0, a0, a4
    slli       a4, a0, 1             sext.w     a2, a2
    slli       a0, a0, 3             add        a0, a0, a2
    add        a0, a0, a4            addi       a2, a5, -48
    add        a0, a0, a5            addi       a1, a1, 1
    addi       a1, a1, 1             bmovc_bltu b1, a2, a3
.Lns_bltu_1:                     .Lns_bltu_1:
    pb         b1                    pb         b1
```

- **Measured** (23 MiBench small runs in gem5, every build with `-falign-functions=16 -falign-loops=16`): all three together 0.9995 of the cycles under generic tuning and 0.9956 under `-mtune=pbtb-o3`; total `pb` dispatch stall unchanged. A push 1–3 instructions earlier in its block gives no real lead. Real effects: susan-edges −7.2% under `pbtb-o3`; fft-forward +2.0% under generic tuning, from mispredicts that follow code addresses, not the schedule ([condition-push-placement.md](condition-push-placement.md) 5).
- **Without the 16-byte alignment, don't judge them on single runs:** moving code by a few bytes changed single runs by −19% to +11% for the same three options (1.4).

### 5.9 `-riscv-ns-hoist-paired-push`

- **Default:** true.
- **What the default does:** when a loop branch's `bmovs` and `bmovt` leave the loop, its push (the paired push) used to stay exactly in place. It now moves up within its own block, to the producer of an operand or the first other hazard. Inside the block no path skips the `pb`, so the push still pairs with exactly one `pb`. It never leaves the block: on a path inside the loop that skips the `pb`, it would leave surplus bits that no per-iteration reset clears.
- **With `=false`,** the paired push stays right before its `pb`: in `digits`, the load and the compare still come first (5.11), but the `bmovc` stays last.
- **Measured:** alone, 0.9992 (generic) and 1.0003 (`pbtb-o3`). It moves 11.6K pushes in MiBench, most by 1–2 instructions.
- Counters: `Number of paired condition pushes moved up within their block`, `Number of instructions the paired condition pushes moved above`.

### 5.10 `-riscv-ns-hoist-push-after-target`

- **Default:** true.
- **What the default does:** setup hoisting handles a branch's setups in the order the expansion emits them, `bmovs`, `bmovt`, `bmovc`. By the time the push is hoisted, its `bmovt` has moved away, so the push follows its operand up like any other setup, and into earlier blocks when its operand is computed there (with every check of 5.2 to 5.4).
- **With `=false`,** the order is the old `bmovs`, `bmovc`, `bmovt`: the push meets its own `bmovt`, still right above it, and stops. No ordinary branch's push moved at all.
- **Example,** `ns-condition-push-placement.ll`'s `later`: `c = a * b; ...; if (a > 0) ...; if (c > 0) ...`. By default the second branch's push is hoisted into the entry block, right after the `mul`, above the first branch's `pb`. With `=false` it stays in its own block, right before its `pb`.
- **Measured:** alone, 0.9993 (generic) and 0.9997 (`pbtb-o3`). With 5.9 and 5.11, about 34K MiBench pushes end up away from their `pb` (without them, only the 1.1K of pipelining queues), 4.7K of them in an earlier block.

### 5.11 `-riscv-ns-branch-cond-lead=N`

- **Default:** 8. 0 turns it off.
- **What the default does:** when a pre-RA scheduling region ends at a conditional branch, the edges from the instructions computing the branch's operands get a latency of at least N cycles, so the condition's chain is scheduled early in the block. The push does not exist yet; 5.9 and 5.10 move it up after the chain. In `digits`, the load and the compare come first in the default column.
- **`-riscv-ns-branch-cond-lead-weak-edges`** (default true): under an out-of-order model such as `-mtune=pbtb-o3`, the scheduler uses latency only as a late tie-breaker, never in the block's last issue cycle, so the latency alone does nothing there. The producers therefore also get weak edges to the region's other instructions, which the scheduler honors before pressure, resources and latency in both kinds of model. With `=false` the latency is all that is left.
- **`-riscv-ns-branch-cond-lead-skip-constants`** (default true): an operand whose computation reads nothing from outside the region (`li`, `lui`+`addi`) gets neither the latency nor the weak edges; computing a constant early gains nothing. With `=false` the constant's chain goes to the top of the block too.
- **Measured:** alone, 1.0010 (generic) and 0.9957 (`pbtb-o3`); it reschedules about 3,300–3,600 MiBench functions. Leads of 8 and 16 gave the same code on the test files under generic tuning.
- **Use 0** for an A/B comparison of the schedule, or to rule the scheduler out (6.4).

---

## 6. Recipes

### 6.1 A loop still waits on its `pb`

Run with `-pass-remarks=riscv-branch-condition-pipelining -debug-only=riscv-branch-condition-pipelining` and look up the message:

| Message | What to try |
|---|---|
| `trip count is not computable` | Speculative pipelining (2.3) is off for this loop, by `-riscv-ns-disable-swp-speculative` or its annotation. It only works if the condition does not load. |
| `cannot compute ahead`, with a constant shift of the tested value | Shift recurrences (2.5) are off for this loop, by `-riscv-ns-disable-swp-shift-recurrences` or its annotation. |
| `cannot compute ahead`, with a value flipped every iteration | Toggles (2.6) are off for this loop, by `-riscv-ns-disable-swp-toggles` or its annotation. |
| `cannot compute ahead`, otherwise | The condition uses something that cannot be cloned, or it is longer than `-riscv-ns-swp-max-slice-size`. |
| `a store could clobber what the condition of ... reads` | If the loaded address is loop-invariant, inspect [version promotion](version-promote.md) in the earlier IR optimization pipeline. Otherwise, prove the pointers don't alias (`restrict`) where valid, or accept that the loop writes what it reads. |
| `loop is too large to duplicate` | `-riscv-ns-swp-max-loop-size` |
| `never runs more than N iterations` | A smaller `-riscv-ns-swp-distance`. A constant trip count of 63 or fewer may already be handled by IR fission. |
| `loop body cannot be pipelined` | A call, `alloca`, EH pad, or similar, and no flag helps. Or IR fission already split the loop: check `-debug-only=riscv-ir-loop-fission`. |
| `not an innermost loop exiting at its latch` | No flag helps. |
| missed remark about branch registers | `-riscv-ns-swp-max-function-branches` (see the warning in 2.7) |

The message is only the first reason the pass found. To see every reason for the loop at once, use the survey (2.8).

If the stalled `pb` only selects a value, compare the optimized IR and assembly
with [branchless select](branchless-select.md) enabled and explicitly disabled.
The default mask fallback removes selection branches only when an integer
select reaches SelectionDAG lowering.

### 6.2 Measuring the pipelining extensions

Speculative pipelining (2.3), shift recurrences (2.5) and toggles (2.6) were opt-in until 2026-12-21 and are now on by default. To measure them, compare with

```
-mllvm -riscv-ns-disable-swp-speculative -mllvm -riscv-ns-disable-swp-shift-recurrences -mllvm -riscv-ns-disable-swp-toggles
```

or with one of them, as 2.5 and 2.6 did when the defaults changed.

### 6.3 A/B testing a flag in gem5

In the non-spec workspace (its README has the details):
- Add a configuration to `config/toolchains.toml` that copies an `ns-*` one and adds the flag to its `flags` (`"-mllvm", "-riscv-ns-..."`). Don't keep a second compiler build for it.
- `mibench build <config> [program...]` compiles every source again on each build, so a rebuilt compiler is always picked up. The old verification repo's stale-binary problem (`call-target-hoisting.md` 8) does not apply.
- `mibench run <config> <run>` simulates; `mibench check` compares outputs with another configuration. `check` doesn't yet mask elapsed times and paths (bitcount, sphinx, pgp), so read what it reports.
- gem5's settings come from the gem5 repository (`pbtb/configs/pbtb`).
- Compare committed instructions first, then cycles (1.4).

### 6.4 Narrowing down a miscompile

Turn the passes off one at a time, roughly from the most to the least intrusive:

1. `-riscv-ns-disable-version-promote` (re-optimize the IR with Clang or `opt`)
2. `-riscv-ns-disable-software-pipelining`
3. `-riscv-ns-disable-ir-loop-fission`
4. `-disable-loop-fission-decomposed-branch`
5. `-riscv-ns-branchless-select=false`
6. `-riscv-ns-disable-branch-setup-hoisting` (or, to keep the other setups hoisted, `-riscv-ns-hoist-push-after-target=false -riscv-ns-hoist-paired-push=false`)
7. `-riscv-ns-disable-hardware-loops`
8. `-riscv-ns-branch-cond-lead=0`

Add `-verify-machineinstrs`, except with `-riscv-ns-disable-split-exit-jumps` (5.1). The verifier can also fail for reasons unrelated to these passes (`swp-speculative.md` 6).

---

## 7. Version promotion

- **Default:** enabled in optimized RISC-V IR pipelines; disable with
  `-riscv-ns-disable-version-promote`.
- **What it does:** keeps invariant integer memory locations in registers when
  a branch/select condition or min/max reads them. A runtime range-overlap check
  separates potentially aliasing accesses; failure takes the original loop.
  If alias analysis already proves separation, conditional updates can be
  promoted in place. Written locations are stored back only if their final
  value differs from the initial value.
- **Limits:** `-riscv-ns-version-promote-max-loop-size=256` IR instructions,
  `-riscv-ns-version-promote-max-range=16777216` for data-indexed offset spans,
  and `-riscv-ns-version-promote-max-checks=8` grouped overlap tests.
- **Cost:** entry checks, loop duplication when needed and conditional
  writeback. Short loops and overlapping ranges may not recover this cost.
- **Use the disable flag** during IR optimization for an A/B comparison or
  when investigating an incorrectly hoisted load or delayed store.

See [version-promote.md](version-promote.md) for eligibility, exact limit
semantics, pipeline placement, remarks, tests and the recorded tiffmedian result.

## 8. Branchless integer selects

- **Default:** `-riscv-ns-branchless-select=true`; explicitly use `=false` for
  the disabled baseline. Older measurements used an opt-in default.
- **What it does:** SelectionDAG's scalar integer fallback blends frozen arms
  as `F ^ ((T ^ F) & -C)`, with a normalized 0/1 condition, avoiding the
  selection `pb` and its setup. Min/max and saturation are covered when their
  expansions reach this fallback.
- **Scope:** RV32/RV64 scalar integer results. Earlier combines and native
  conditional lowering retain priority; floating-point/vector results and
  GlobalISel have other paths. This is not a standalone IR pass.
- **Cost:** integer arithmetic and data dependencies in place of the selection
  branch. Compare generated assembly and target cycles with the explicit opt-out.

See [branchless-select.md](branchless-select.md) for examples, poison/undef
handling, tests and the recorded GSM result.

## 9. Tuning for the gem5 core

- **Default:** generic tuning, with no scheduling model. `-mtune=pbtb-o3`
  selects the tuning for the gem5 O3 core of `riscv_o3_core.py`; in a workspace
  configuration, put it in `flags`.
- **What it does:** a scheduling model measured on that core (4 instructions a
  cycle from fetch, 5-cycle loads, its units and latencies, an 8-cycle
  mispredict), 16-byte function and loop alignment for its fetch blocks, and
  64-byte cache lines. The Non-Spec passes run after scheduling and do not
  change. The condition lead (5.11) acts inside the scheduler; under this
  model it works through its weak edges.
- **Effect:** -4.6% on stringsearch, -0.7% on dijkstra and +0.25% on
  basicmath, all from the loop alignment: the model alone is neutral on
  cycles. The alignment also makes cycle counts nearly independent of where
  the code lands.

See [pbtb-o3.md](pbtb-o3.md) for the measurements, the A/B results and
[`pbtb-o3-microbench.py`](pbtb-o3-microbench.py), which re-measures the core.

## 10. Known issues and limits

Found while checking every MiBench source and reading each pass (2026-12-11 to 2026-12-13). With the fixes above, all 779 MiBench sources compile with `-verify-machineinstrs`, and no compiled object contains an ordinary branch.

**Reproduced, not fixed** (none of them occurs in MiBench at `-O3`):

| What | When | Where |
|---|---|---|
| Every compare-and-swap and sub-word atomic asserts (`tieOperands`): atomic expansion adds `b0` as a use, not a def. Its LR/SC loops would also be ordinary branches. | any `cmpxchg` or sub-word atomic in IR (musl uses inline assembly instead) | `RISCVExpandAtomicPseudoInsts.cpp` |
| The machine outliner builds `PseudoCALLReg $x5`, and expansion asserts `Ra == X1` | `-Oz` | outliner hooks in `RISCVInstrInfo.cpp`, `expandCall` |
| More than 8 nested counted loops around a call: fatal error "only 8 callee-saved branch registers" | 9 or more nested hardware loops whose innermost contains a call | `RISCVFrameLowering::determineCalleeSaves` |

**Latent** (the code allows it, but nothing in MiBench reaches it):

| What | Where |
|---|---|
| Branch reach is never checked: `isBranchOffsetInRange` is always true. A conditional `pb` farther than ±1 MiB from its setup is an assembler error, and a far `PseudoBR` reaches `llvm_unreachable` in `insertIndirectBranch`. | `RISCVInstrInfo.cpp` |
| A block whose only terminator is `PseudoLoopEnd` makes `analyzeBranch` read operands it doesn't have (an assertion in `parseCondBranch`). Today a loop end is always followed by a `PseudoBR`, so it doesn't happen. | `RISCVInstrInfo::analyzeBranch` |
| `PseudoBRIND` drops its immediate offset when expanded. | `RISCVExpandPseudoInsts.cpp` |
| Ordinary base-ISA branches are still built by stack-clash probing (`emitDynamicProbedAlloc`, `emitStackProbeInline`), RV32's `emitReadCounterWidePseudo`, `optimizeCondBranch` (a real `BEQ`) and a vendor-extension select. | `RISCVISelLowering.cpp`, `RISCVFrameLowering.cpp`, `RISCVInstrInfo.cpp` |
| `RISCVRedundantCopyElimination` matches only real `BEQ`/`BNE`, so it never fires. | `RISCVRedundantCopyElimination.cpp` |

**Fixed** (for reference):

| What | Commit |
|---|---|
| A B-register `COPY` reached the printer, or a B-register spill reached operand lowering, when hoisting brought two call-crossing loops together (susan, djpeg, lame, ghostscript) | `f8bdb436cf9d` (4) |
| `llvm.floor`/`ceil`/`trunc`/`round` without Zfa built a plain `BEQ`, and block placement then crashed in `reverseBranchCondition` | `0afa4c76882c` |
| Hardware loops with two entries after tail duplication | `3e025fdf086c` (4) |
| Jumps to the next block left after hardware loops | `8619bbd2f20d` (5.1) |
| Fission filled queues 64 deep, but a branch register holds 63 (wrong output in cjpeg; a gem5 panic in lame and cjpeg) | the queue cap (3.3) |
| lld: a call farther than ±1 MiB, or one that stops shrinking, reached `llvm_unreachable` in `relaxCall`, so ghostscript did not link. The `auipc`+`bmovt` pair is now left unrelaxed. | `57ddccece1cb` (Mitchell) |
| Disassembled pb code did not assemble back: a call's `auipc` printed as a bare symbol, and the register and label forms of `bmovs`/`bmovt` shared one mnemonic. Calls now print `%call_plt(f)`, and the register forms are `bmovsr`/`bmovtr`. | `2a1a1c9579fd` (Mitchell) |

**Not a compiler bug, but it shows in binaries:** musl's `a_cas_p` and `__clone` are hand-written assembly with ordinary branches, and `a_cas` uses `b30`/`b31` without saving them.

