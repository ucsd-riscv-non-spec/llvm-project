# Survey of branch condition pipelining (`-riscv-ns-swp-survey`)

Record of the survey option added to `RISCVBranchConditionPipelining`: for every loop, and every conditional branch in it, it writes down **all** the reasons the pass would not pipeline it, not only the first one the pass stops at. It is a hidden debugging and measurement option, off by default. It only reads the IR, so the generated code is the same with or without it. Added on `non-spec` on top of `a1073bf94e6f`, 2026-12-20.

---

## 1. Why

- **The pass stops at the first check that fails.** Its remarks and `-debug-only` output give that one reason. Most loops fail several checks, so fixing the reported one often unlocks nothing.
- **Features that are off hide reasons.** For example, until 2026-12-21 speculative pipelining was opt-in, and none of the workspace's `ns-*` configurations passed `-riscv-ns-swp-speculative`. So every loop without a computable trip count stopped at "trip count is not computable", and the check on loads in its conditions was never reached.
- **What it was written for:** to measure which loops a predicated load would unlock (loops whose branch conditions load through a pointer being chased, `p = p->next`), and what else blocks the same loops. Section 6 has the result.

## 2. Using it

```
clang -O2 -g -mllvm -riscv-ns-swp-survey=/path/to/all.survey -c file.c
llc -O2 -riscv-ns-swp-survey=out.survey file.ll
```

- **The file is appended to, never truncated.** Delete it before a fresh build. Each function's records are written in one `write`, so the compiles of a parallel build can share one file.
- **Build with `-g`** (`-gline-tables-only` is enough) to get file, line and column, which is what a profile is matched on. Without debug info every location is `-	0	0`.
- **It works in release builds,** unlike `-debug-only` and `-stats`.
- **It runs wherever the pass runs:**
  - above `-O0`;
  - also with `-riscv-ns-disable-software-pipelining`, with GlobalISel and on `optnone` functions, where each loop's status says why the pass did nothing (`blocked:...`);
  - not for a function whose Non-Spec loop metadata is invalid: the pass returns before it plans anything.
- **The pass's own decisions don't change.** The survey runs after the pass has planned every loop of the function, and before it transforms any.
- If the file can't be opened, the compile stops with `cannot open the survey file: <reason>`.

## 3. The records

One record per line; fields separated by tabs.

| Kind | Fields |
|---|---|
| `F` | source file (the module's), function, the function's B-register estimate (`estimateBranchRegisters`, the number `-riscv-ns-swp-max-function-branches` is compared with) |
| `L` | source file, function, loop (its header's name), file, line, column (the loop's start location), tags |
| `B` | source file, function, loop, file, line, column (the branch's location), tags |

- An `F` record is written only for a function with loops.
- Loops come in preorder, so an outer loop comes before its inner loops. A loop's `B` records follow its `L` record.
- Tags are sorted and separated by commas, or `-` if there are none.
- For inlined code, the function is the one being compiled, and the location is the innermost inlined one, the line in the source the code came from.

Example, `count_key` from the lit test (a list walk, `c += p->key == k`):

```
F	survey.c	count_key	7
L	survey.c	count_key	loop	-	0	0	depth=1,no-tc,size=12,status=rejected
B	survey.c	count_key	loop	-	0	0	ld-chase,rec-chase,recld-chase,slice=3
B	survey.c	count_key	loop	-	0	0	latch,ld-chase,rec-chase,recld-chase,slice=2
```

## 4. What is evaluated

- **Every check, independently,** as if speculative pipelining, shift recurrences and toggles were all on, even where they are disabled, with the distances and size limits of the command line.
- **The pass's own helpers decide:** `findInductionVar`, `isClonableIntoCondition`, `findSafeDistance` and `estimateBranchRegisters`. So the survey agrees with the pass on what is an induction variable, what can be cloned and which stores clobber a load.
- **`fn-branch-budget` is per loop:** the function's estimate plus what this loop would add, compared with the limit. The pass itself also counts the loops of the function that it has already pipelined.
- **Loads only block loops without a trip count.** In a loop with a trip count, every iteration up to it runs, so its loads are safe to compute ahead. They are still tagged.

### 4.1 Loop tags

| Tag | Meaning |
|---|---|
| `status=<s>` | what the pass did in this compile: `pipelined`, `pipelined-inplace`, `rejected` (a check failed while planning), `fn-branch-budget`, `blocked:<reason>` (optnone, GlobalISel, disabled by flag or metadata, optsize, already transformed), `invalid-options` |
| `depth=N` | the loop's depth |
| `not-innermost`, `not-simplified`, `latch-not-exiting` | the loop is not analyzed further. Each conditional branch in its own blocks, not its subloops', gets a `B` record tagged `unanalyzed`, or `unanalyzed,latch` for its latch |
| `early-exits=N` | exits other than the latch's, not counting exits into `unreachable` (`unreachable-exits`) |
| `early-exits-same-dest` | all of them go to the latch's exit block |
| `latch-not-cond-br`, `preheader-not-br`, `irreducible` | the loop's shape |
| `call:<callee>`, `call:indirect` | a call, or an intrinsic that can't be duplicated or is convergent |
| `intrinsic:<name>` | an intrinsic that reads or writes memory or has side effects |
| `alloca`, `lifetime`, `switch`, `token`, `eh-or-address-taken`, `terminator:<op>` | other contents the pass doesn't accept |
| `volatile-load`, `volatile-store`, `side-effect:<op>` | |
| `uses-queue` | the loop already uses condition queues |
| `size=N`, `loop-too-large` | IR instructions in the loop, and over `-riscv-ns-swp-max-loop-size` |
| `stores=N` | stores in the loop |
| `tc`, `tc-not-expandable`, `no-tc` | the trip count: computable, computable but not expandable in the preheader, or not computable |
| `short-trip` | the constant maximum trip count is at most the distance |
| `fn-branch-budget` | the function would exceed `-riscv-ns-swp-max-function-branches` |

### 4.2 Recurrences

Each header phi that is not an induction variable is classified by how its next value is computed. Shifts and toggles count as induction variables here.

| Tag | The next value |
|---|---|
| `rec-pure` | has no loads (`x &= x - 1`) |
| `rec-chase` | loads from an address computed from the phi itself (`p = p->next`) |
| `rec-load` | loads, but not through the phi |
| `rec-blocked` | uses something that can't be cloned into a condition |
| `rec-multi-entry` | the phi has more than two incoming values |
| `rec-conditional` | depends on the path taken through the iteration |
| `rec-coupled` | reads another header phi that is not an induction variable |
| `rec-unsafe-op` | uses an instruction that is not safe to execute speculatively |

A branch whose condition reads the phi carries its tags.

### 4.3 Branch tags

| Tag | Meaning |
|---|---|
| `latch`, `latch-counted` | the latch's branch, without or with a trip count |
| `exiting` | another branch that leaves the loop |
| `not-every-iteration` | its block doesn't dominate the latch |
| `pipelined` | the pass pipelined it in this compile |
| `merge-phi` | the condition reads a phi of a block other than the header |
| `iv-shift`, `iv-toggle` | the condition reads a shift recurrence or a toggle |
| `rec-*` | the condition reads a recurrence (4.2) |
| `nonclonable:call`, `nonclonable:<op>` | the condition uses something that can't be cloned |
| `unsafe-op:<op>` | the condition uses an instruction that is not safe to execute speculatively |
| `slice=N`, `slice-too-large` | instructions computing the condition, and over `-riscv-ns-swp-max-slice-size` |
| `cond-invariant`, `cond-is-iv` | the condition is itself loop-invariant, or itself an induction variable |
| `ld-<class>` | one per load the condition reads (4.4) |
| `recld-<class>` | one per load in the update of a recurrence the condition reads |
| `store-clobber`, `distance-reduced` | `findSafeDistance` at the distance (`-riscv-ns-swp-distance` with a trip count, `-riscv-ns-swp-speculative-distance` without; 16 and 4 by default): no safe distance, or a shorter one |

### 4.4 Load classes

The first that applies:

| Class | The load's address |
|---|---|
| `invariant` | is loop-invariant |
| `inbounds` | stays inside one object of known size for every value it can take, even in iterations that never run. The object is a global, a fixed-size `alloca` or a `dereferenceable` argument, and the offset has no add-recurrence and a signed range that fits. Example: `table[(unsigned char)c]` |
| `chase` | is computed from a `rec-chase` phi |
| `affine` | is an add-recurrence of this loop (`a[i]`) |
| `indirect` | is computed from another load |
| `recurrence` | is computed from another header phi that is not an induction variable |
| `other` | anything else |

## 5. How it was checked

- **Output unchanged:** the 779 MiBench sources, compiled with and without the flag, give byte-identical objects. musl and compiler-rt were also built with it.
- **The lit test `ns-branch-condition-pipelining-survey.ll`:**
  - the records of a pipelined loop, a list walk, a pure recurrence, a loop with a call and a nested loop;
  - debug locations;
  - a second compile appending to the same file;
  - the budget tag and status;
  - a status with pipelining disabled;
  - the assembly is identical with and without the flag.
- **`CodeGen/RISCV` and `MC/RISCV`:** 1,714 of 2,778 tests fail, the same ones by name as at `a1073bf94e6f` (the fork's known failures of upstream tests).
- **Spot checks on MiBench:**
  - dijkstra's queue walk (`dijkstra_large.c` line 68) is a `no-tc` loop whose latch is `ld-chase`, `rec-chase` and `recld-chase`;
  - its two copies inlined into `dijkstra()` are also `fn-branch-budget`.

## 6. What it found on MiBench

MiBench, musl and compiler-rt, built at `-O2 -g` with the workspace's pb flags:

- **Loops:** 8,353 loops; 6,178 of them innermost, in loop-simplify form and exiting at their latch. Those have 9,027 candidate branches; the outer loops' own blocks have 9,070 more.
- **Pipelined:** the default build pipelines 22 of the candidate branches.
- **No trip count:** 6,452 of the candidates are in loops without one.
- **Blockers** (gray: a branch counts under every one that applies):
  - `fn-branch-budget` 7,256;
  - `no-tc` 6,452;
  - early exits 4,453;
  - not every iteration 2,769;
  - `store-clobber` 2,766;
  - `nonclonable:call` 1,877.
- **No class of load is ever a branch's only blocker.** Fixing classes cumulatively unlocks:
  - turning on speculative, shift recurrences and toggles: 49 branches;
  - also fixing the budget: 213;
  - also allowing invariant and in-bounds loads: still 213;
  - also allowing chase loads: 695;
  - also allowing affine loads in scans: 961.
- **In gem5:** 27 small MiBench runs, measured as cycles that `pb`s wait at dispatch for their condition. Chase loads are the largest single unlock, about 95M of 474M stall cycles, almost all in dijkstra and lout. They only unlock together with speculative pipelining (on by default since 2026-12-21) and a better budget.
- **The budget estimate is the main removable blocker.** It counts every branch, return and call in the whole function, and refuses above 32. The median function estimates 23.

The aggregation (grouping tags by what would remove them, and joining gem5 profiles on file, line and column) is outside this repository.

## 7. Limits

- **Distances:** it evaluates at the command line's distances only.
- **Per loop:** `fn-branch-budget` is evaluated for each loop alone (section 4).
- **Other passes:** IR fission and decide/act run first. Loops they transformed show `blocked:loop already transformed`, and their new loops are surveyed as they are.
- **Binaries:** profile the binaries built with the same flags as the survey, `-g` included. In the MiBench build, `-g` changed the generated code of 10 of 779 objects.
