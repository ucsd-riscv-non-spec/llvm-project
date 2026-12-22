# Predicated loads (`Xnspload`)

A load that does nothing when its predicate register is zero. It lets branch condition pipelining compute the conditions of later iterations ahead of time even when they depend on a load, such as a pointer chase `p = p->next`, which today stops pipelining. Only the pb toolchains (the workspace's `ns-*` configurations) get it; the vanilla and nsb baselines never do.

**Status (2026-12-21):**
- **Done:**
  - the assembler, disassembler and printer (the MC layer, section 2);
  - an IR intrinsic, `llvm.riscv.ns.pred.load`, and its instruction selection (section 6);
  - its use in branch condition pipelining: chases (`p = p->next`) and the loads of conditions computed ahead in loops without a trip count, predicated with `.nz` or with a validity bit (section 7).
- **Not yet:** loops that scan memory (`while (*s) s++`), multi-exit searches, and the if-conversion of conditional loads.

gem5 implements them (O3 CPU) since `1ed42ea424` on `jv-pbtb`.

---

## 1. The instructions

```
l{b,h,w,d,bu,hu,wu}.p  rd, off(rs1), rs2
  if x[rs2] != 0:  rd = the base load l{b,h,w,d,bu,hu,wu} rd, off(rs1)
  else:            rd = 0, with no memory access, no translation and no fault
```

- **The predicate is the whole register `rs2`,** not one bit.
- **When it is nonzero,** the instruction is exactly the base load with the same `funct3`: the same extension, faults, misalignment behaviour and memory ordering.
- **When it is zero,** nothing happens apart from `rd = 0`. In particular, a load from a NULL or unmapped address does not fault.
- **The `.nz` form** is `l*.nz rd, off(rs1)` = `l*.p rd, off(rs1), rs1`: load only through a non-null base. A chase that runs ahead past the end of a list (`ld.nz p, 16(p)`) keeps reading 0 and stops by itself.
- **`ld.p` and `lwu.p` are RV64 only,** as `ld` and `lwu` are. The spec does not define RV32. LLVM, like gem5's decoder, accepts the five narrower widths there too, as the base ISA does.

The full specification (semantics, corner cases, rationale) is the project's `predicated-load-isa.md`. It is outside this repository, in the riscv-pbtb `docs/infra`.

### 1.1 Encoding

Major opcode `0x6B` (`inst[6:0] = 1101011`), which the base ISA reserves and which nothing else in non-spec uses. R-type:

```
  31        25 24    20 19    15 14  12 11    7 6       0
 +------------+--------+--------+------+-------+---------+
 |   uimm7    |  rs2   |  rs1   |funct3|  rd   | 1101011 |
 +------------+--------+--------+------+-------+---------+
   off / size   pred     base    width
```

| `funct3` | 000 | 001 | 010 | 011 | 100 | 101 | 110 | 111 |
|---|---|---|---|---|---|---|---|---|
| | `lb.p` | `lh.p` | `lw.p` | `ld.p` | `lbu.p` | `lhu.p` | `lwu.p` | reserved |

- **The offset is unsigned and scaled by the access size:** `off = uimm7 × size`.

  | Width | Offsets (bytes) |
  |---|---|
  | `lb.p`, `lbu.p` | 0–127 |
  | `lh.p`, `lhu.p` | 0–254, even |
  | `lw.p`, `lwu.p` | 0–508, multiples of 4 |
  | `ld.p` | 0–1016, multiples of 8 |

- **Two encodings are reserved** (illegal instruction in gem5; the disassembler rejects them):
  - `rs2 = x0`, a load that would never run;
  - `funct3 = 111`, kept for a predicated store.

## 2. Assembly

```
ld.p   a2, 16(s1), a0     # 0x04a4b66b
ld.nz  a2, 16(a2)         # 0x04c6366b, the same as ld.p a2, 16(a2), a2
```

- **The offset is written in bytes,** like a base load's; the assembler divides it by the size.
- **The assembler rejects:**
  - `rs2 = x0`, so `l*.nz rd, off(zero)` too ("register must be a GPR excluding zero (x0)"). `rs1 = x0` is fine in the full form;
  - an offset that is negative, too large, not a multiple of the size, or not a constant;
  - a missing offset (`ld.p a0, (a1), a2`).
- **The printer writes `.nz` whenever `rs2 = rs1`,** including when `rd` is `zero`. `-M no-aliases` prints the full form.
- **`.insn` can name the opcode:** `.insn r NSPLOAD, funct3, uimm7, rd, rs1, rs2`. It takes the raw fields (the scaled offset), and it is the only way to write the reserved encodings.

## 3. Enabling it

The feature is `xnspload`. Without it, the assembler rejects the mnemonics and the disassembler prints `<unknown>` for the words.

```
llvm-mc   -triple=riscv64 -mattr=+xnspload ...
llc       -mattr=+xnspload ...
llvm-objdump --mattr=+xnspload -d ...
clang     -march=rv64gc_xnspload ...
```

- **Object files** record it in their `.riscv.attributes` arch string (`..._xnspload1p0`).
- **The `ns-*` configurations will enable it,** for the libraries too, once the compiler generates it. Until then nothing changes for them.

## 4. Where it is in LLVM

| File | What |
|---|---|
| `RISCVFeatures.td` | `FeatureVendorXnspload` / `HasVendorXnspload`, in a "[Non-Spec] Extension(s)" section after the other vendors |
| `RISCVInstrFormats.td` | `OPC_NSPLOAD` (`0b1101011`) |
| `RISCVInstrInfoXnspload.td` (new) | the offset operands `uimm8_lsb0`, `uimm9_lsb00` and `uimm10_lsb000` (byte offsets use `uimm7`); the class `NSPredLoad`; the 7 instructions `LB_P` … `LWU_P`; the 7 `.nz` aliases. Included from `RISCVInstrInfo.td` after the vendor extensions |
| `MCTargetDesc/RISCVBaseInfo.h`, `RISCVInstrInfo.cpp` | the new operand types and their `verifyInstruction` checks |
| `AsmParser/RISCVAsmParser.cpp` | the operand predicates and their error messages |
| `Disassembler/RISCVDisassembler.cpp` | the `Xnspload` decoder table, tried only when the feature is on |

Notes for whoever changes them:
- **The operands are in the order they are written:** `(outs GPR:$rd), (ins GPRMem:$rs1, <offset>:$imm, GPRNoX0:$rs2)`.
- **`rs2` is `GPRNoX0`.** That makes both the assembler and the disassembler reject the reserved `rs2 = x0`.
- **Each instruction declares its own `imm` field** of the operand's width. `Inst{31-25}` takes its top 7 bits, so TableGen's generated decoder rebuilds the byte offset by itself.
- **The `.nz` aliases repeat `$rs1` in the result.** AsmWriterEmitter turns the repeat into a tied-register condition, so the printer uses the alias only when `rs2 = rs1`; no C++ hook is needed. The repeated operand is `GPRNoX0` in both places, so `ld.nz` with base `zero` is rejected.
- **Scheduling:** the base loads' `WriteLDB/H/W/D` and `ReadMemBase`. Every scheduling model already defines them, so none changed. The predicate read has no `ReadAdvance` of its own.
- **`IsSignExtendingOpW`** is set on the same widths as for the base loads (`lb.p`, `lh.p`, `lw.p`, `lbu.p`, `lhu.p`). A predicated-off load writes 0, which is sign-extended too.

## 5. Tests (MC)

| Test | Checks |
|---|---|
| `llvm/test/MC/RISCV/xnspload-valid.s` | 124 instructions: their encodings, printing with and without aliases, and the round trip through an object file and `llvm-objdump`. Their 103 distinct words are exactly the ones gem5 ran in its tests with the expected results, so the encodings are checked against the hardware model too. |
| `llvm/test/MC/RISCV/xnspload-invalid.s` | the assembler's errors: `rs2 = x0`, every kind of bad offset for every width, a symbol or missing offset, operand counts |
| `llvm/test/MC/RISCV/xnspload-feature.s` | without the feature, everything is rejected; on RV32, `ld.p`, `lwu.p` and their `.nz` forms are rejected, and the other widths are accepted |
| `llvm/test/MC/Disassembler/RISCV/xnspload.txt` | the decoder: every width, `rs2 = x0` for every width, `funct3 = 111`, the largest offsets, `rs1 = x0`, `rd = x0`, the alias; on RV64, RV32 and without the feature |
| `llvm/test/CodeGen/RISCV/attributes.ll`, the extension lists (`RISCVISAInfoTest.cpp`, `print-supported-extensions-riscv.c`, `features-info.ll`) | the feature is known by name and recorded in the arch attribute |

How the MC layer was checked (2026-12-21, on `d40979f6d6bf`):
- **Lit:** `CodeGen/RISCV` + `MC/RISCV` fail the same 1,714 tests by name as before; all of them predate this change. `MC/Disassembler/RISCV`, `clang/test/Driver` and `clang/test/Preprocessor` pass, except `colored.txt`. That test also predates the change: a `vadd.vv` word decodes as `bmovc_beq`, because non-spec reuses OP-V.
- **Mutations:** six deliberate breakages, each rebuilt and run against the four MC tests:
  - an unscaled `lh.p` offset, `x0` allowed as the predicate, no `ld.nz` alias, `ld.p` allowed on RV32, `ld.p` offsets in multiples of 4: each makes at least one test fail;
  - the decoder table without its feature gate changes nothing observable, because each instruction's predicate is checked as well.
- **Against gem5:** the gem5 tests of the instruction, which wrote it with `.insn`, were rebuilt with the mnemonics instead. Every section of all four programs is byte-identical to the `.insn` build.
- **Only the arch attribute changes:** building the same programs with `-march=rv64gc_xnspload` changes nothing but `.riscv.attributes`, since nothing generates the instructions yet.

**When editing `RISCVInstrInfoXnspload.td` in an existing build directory, re-run CMake once** (`ninja rebuild_cache`). LLVM lists each target's `.td` inputs from a glob taken at configure time. Until CMake runs again, edits to a new `.td` file do not trigger TableGen; a fresh configure picks it up.

## 6. The intrinsic

```
T @llvm.riscv.ns.pred.load.<T>.<iN>(ptr p, iN pred)
```

- **What it does:** if `pred != 0`, the same as `load T, ptr p`. Otherwise it returns 0 without accessing memory.
- **`T`** is `i8`, `i16`, `i32`, an XLen integer or `ptr`.
- **`iN`** is at most XLen bits wide. A narrower predicate is zero-extended, since the instruction tests the whole register.
- **Alignment:** an `align` attribute on `p` gives the load's alignment; otherwise it is `T`'s ABI alignment.
- **Attributes:** it reads only memory through `p` (`IntrReadMem`, `IntrArgMemOnly`), and it is deliberately **not** `speculatable`: with the predicate set it can fault like the load it replaces. So the IR optimizers treat it like a load:
  - they CSE identical calls when no store intervenes;
  - they keep a store it may read;
  - LICM hoists it only where it would have run anyway, never out of a conditional block.

  `ns-pred-load-opt.ll` checks each of these.
- **Errors** (`LLVM ERROR`, exit code 1, no crash): without `xnspload`, for another result type (or `i64` on RV32), or for a predicate wider than XLen. There is no fallback: an ordinary load in its place could fault where the predicated one may not.

### 6.1 How it is selected

| Step | Where |
|---|---|
| A memory operand: the load of `T` from `p`, with the alignment above. Alias analysis and scheduling see a load | `RISCVTargetLowering::getTgtMemIntrinsic` |
| The DAG combine `lowerNSPredLoadIntrinsic`, before type legalization, turns the call into `RISCVISD::NS_PRED_LOAD` (sign-extending) or `NS_PRED_LOADU` (zero-extending). Each has an XLen result, the memory type of `T`, and a truncate back to `T` | `RISCVISelLowering.cpp`, next to the `ns.cond` lowering |
| Known bits (`NS_PRED_LOADU`: zero above the memory type) and sign bits (`NS_PRED_LOAD`). Users' `sext`/`zext`/compares then need no extra instructions, as with base loads | `computeKnownBitsForTargetNode`, `ComputeNumSignBitsForTargetNode` |
| The patterns: a constant offset that fits the width's field is folded in; any other address is computed into the base register | `RISCVInstrInfoXnspload.td`, "Selection" |

The combine also makes two choices:
- **The extension:**
  - a full-width result has none (`ld.p`, or `lw.p` on RV32);
  - otherwise it is what LLVM picks for a base load whose extension doesn't matter (`lbu` for bytes, `lh`/`lw` otherwise);
  - unless every user of the value is a `zext` (`lhu.p`, `lwu.p`) or every user a `sext` (`lb.p`);
  - an equality comparison (`icmp eq`/`ne`) counts as neither, because type legalization extends both of its operands
    the same way. So a byte that pipelining's validity bit tests for zero and its push sign-extends is `lb.p`, with no
    `slli`/`srai` after it.
- **Constant predicates:** a constant 0 becomes the value 0, with no load. Any other constant becomes an ordinary load.
  `combineNSPredLoad` does the same for a node whose predicate becomes constant only later, such as a chase step from
  a pointer that another predicated load has just folded to NULL.

**The `.nz` form needs nothing special.** When the predicate is the base pointer itself (`ptrtoint p`, which is a no-op in the DAG), the base and the predicate are one virtual register, and the instruction prints as `ld.nz`.

**Machine passes:**
- **Offset folding:** the passes that fold offsets or `%lo` into loads (`RISCVMergeBaseOffset`, `RISCVFoldMemOffset`, `canFoldIntoAddrMode`, `RISCVMakeCompressible`) list the base opcodes explicitly, so they leave these instructions alone, as they must: the offset field is unsigned and scaled.
- **Memory operands:** `getMemOperandWithOffsetWidth` declines them (it expects 3 operands), which is conservative.
- **GlobalISel** is not supported; RISC-V uses SelectionDAG by default, also at `-O0`.

### 6.2 Tests (IR)

| Test | Checks |
|---|---|
| `CodeGen/RISCV/ns-pred-load.ll` | RV64:<br>• every width and extension at offset 0, the largest offset, one size past it, misaligned and negative;<br>• `ptr` results and the `.nz` chase step;<br>• the default extensions under compares, and mixed users;<br>• `i1` and `i32` predicates; constant predicates, also ones that become constant late;<br>• global and stack bases; store ordering;<br>• a run-ahead list walk (two `ld.nz` in the preheader, one per iteration) |
| `CodeGen/RISCV/ns-pred-load-rv32.ll` | RV32: `lw.p`/`lw.nz` at full width; `lhu.p`, `lb.p` |
| `CodeGen/RISCV/ns-pred-load-isel.ll` | the memory operand (size; alignment from `align`), the `gprnox0` predicate, one register for the `.nz` form; at `-O2` and `-O0` |
| `CodeGen/RISCV/ns-pred-load-errors.ll` | the three errors |
| `CodeGen/RISCV/ns-pred-load-opt.ll` | LICM, EarlyCSE and DSE, as above |

How the IR layer was checked (2026-12-21):
- **Lit:** `CodeGen/RISCV` + `MC/RISCV` fail the same 1,714 tests by name as before.
- **Nothing changes without the intrinsic:** MiBench, musl and compiler-rt were built with and without `xnspload`. Every object and archive member is byte-identical to the build before this change. With the feature on, only `.riscv.attributes` differs. In the executables, only data addresses move, from `__TIME__` strings.
- **Mutations:** ten deliberate breakages, each caught by the tests above:
  - the extension always signed; no known zero bits; no sign bits;
  - a constant 0 becoming a real load; no late constant fold;
  - a narrow predicate any-extended; `align` ignored;
  - `ld.p` offsets in multiples of 4; the `lwu.p` pattern on the wrong width;
  - the intrinsic `speculatable`.
- **On gem5:** a test program whose predicated loads come from this selection (every width and extension, on and off with faulting bases, chase steps past a list's end, a run-ahead walk) gives the C reference's result in all 464 checks. gem5 committed exactly the predicted number of predicated loads (688) and of loads that were off (187).

## 7. Use in branch condition pipelining

`RISCVBranchConditionPipelining` (see its file comment, and [swp-speculative.md](swp-speculative.md) for loops without a trip count) uses predicated loads when the subtarget has `xnspload`, unless `-riscv-ns-disable-pred-loads` is given. With the flag, or without the feature, the pass behaves exactly as before.

### 7.1 What is new

Before, a loop without a trip count was pipelined (in place, speculatively) only if every instruction of its conditions was safe to execute for any iteration, and no load is. Two things now change that:

- **A chase is a new kind of recurrence:** a header phi whose next value is a load through itself at a constant offset (`p = p->next`), `InductionVar::ChaseLoad`.
  - It is computed ahead by a **run-ahead copy**: a new header phi holding the chase's value D iterations ahead.
  - The preheader takes D steps, and each iteration one more, like the `tail_pD` kernels of the gem5 tests. D is 1 by default (7.2).
  - When a condition loads the chase's next pointer itself (dijkstra's `while (q->qNext)`), that load is the step, so nothing is loaded twice.
  - **At D = 1 the program's own step goes too.** In iteration J it would load what the run-ahead copy loaded in
    iteration J − 1 (or the preheader): the same address, which no store of the loop changes in between
    (`findSafeDistance`), with a load that was on, since iteration J runs. So the program's chase takes the run-ahead
    copy's value, and its load is deleted; at most a register copy remains. At a larger D the value would have to be
    carried through D − 1 more phis, each a copy, so the load stays there.
- **A load in a condition computed ahead becomes `llvm.riscv.ns.pred.load`.** It is on only if its iteration really runs, and then it reads exactly what that iteration reads.
  - Loops whose conditions load memory but chase nothing (scans) are still rejected, as before. Their loads are independent today, and a predicate would chain them; they need their own design.

### 7.2 The two predicates (`planPredicatedLoads`)

| Kind | When | Each load is predicated on | Cost per step |
|---|---|---|---|
| `.nz` (`NonNull`) | The loop runs exactly while a chase is non-null: its latch, its only exit, continues iff the chase load gave a non-null pointer (`while (q->next) q = q->next`). | The pointer it loads through: the chase itself, or the result of another load of the same condition. | None: `ld.nz` |
| Validity bit (`Valid`) | Any other loop with a chase whose latch condition can itself be computed ahead (lout's circular `l != entry`, `Child()`'s `type(y) == LINK`, key searches). | `v(J)`, with `v(0) = 1` and `v(J+1) = v(J) & (the latch continues in iteration J)`. It is carried by a second run-ahead phi and updated from the latch's condition computed ahead. It is an XLen integer, 0 or 1, so that it is a predicate as it is: an `i1` carried around the loop would be zero-extended (`andi`) at every load. | `and` (+ `snez`) on the chain |

Why each is safe:
- **`.nz`:**
  - An off load returns 0, so once a pointer of the run-ahead copy is null, everything loaded through it stays null.
  - So a non-null pointer in iteration J means every step before it was on and read the program's own values. Its iteration then runs, because the loop continues while the chase is non-null, and the loads of a condition run in every iteration.
- **Validity bit:** `v(J)` is exactly "iteration J runs", by induction from `v(0) = 1`, since the latch is the loop's only exit.
- **Iteration 0's loads** are predicated on the constant 1. Selection then emits ordinary loads, because iteration 0 always runs.

Rejected, each with a missed remark (`PredLoadsUnsafe`):
- loads but no chase (scans);
- no non-null exit and a latch whose condition cannot be computed ahead;
- a second chase in a `.nz` loop;
- a load through another pointer in a `.nz` loop;
- a load type the intrinsic does not return (float).

A store that may write what the conditions or the run-ahead steps read stops the branch, as for any load (`findSafeDistance` now also checks the chase loads).

**Distance.** Every branch that needs the chase or the bit gets the same distance, `-riscv-ns-swp-pred-load-distance` (default **1**, at most the speculative distance). The loop's other branches keep theirs (4 by default). Why 1:
- A run-ahead copy is as serial as the chase itself: each step loads through the one before. Running it further ahead hides nothing more. dijkstra's walk gains the same at D = 1, 2 and 4 (and the gem5 test walk at D = 1 to 16).
- Each entry pays for D steps before the loop. Loops that run about one iteration per entry, such as lout's `Child()` walks, gain nothing from them and lose more the larger D is: typeset +0.0%, +0.7% and +2.6% at D = 1, 2 and 4 (with the function branch budget raised, against the same compiler without predicated loads).

### 7.3 Example

dijkstra's `while (qLast->qNext) qLast = qLast->qNext;` at the default D = 1 (MiBench `dijkstra`, `enqueue` and its two copies inlined in `dijkstra()`; M2's hand-written `tail_p1`):

```
        ld.nz     a3, 16(a2)          # preheader: 1 step, 1 condition
        bmovc_bne b3, a3, zero
loop:   mv        a4, a2              # q, kept for after the loop
        mv        a2, a3              # the program's step: the run-ahead copy's value
        ld.nz     a3, 16(a3)          # the run-ahead copy, 2 nodes ahead
        bmovc_bne b3, a3, zero        # condition of iteration k + 1
        pb        b3                  # condition of iteration k
```

The second `mv` was an `ld a2, 16(a2)` (the program's own step) before the step was taken from the run-ahead copy. At
D = 4 the preheader has 4 `ld.nz` + `bmovc_bne` pairs, the run-ahead copy loads 5 nodes ahead, and the program's own
step stays a load.

### 7.4 Tests

| Test | Checks |
|---|---|
| `CodeGen/RISCV/ns-branch-condition-pipelining-chase.ll` | `.nz`: the walk (IR and assembly, at D = 2, where the program's own step stays a load, and at the default 1, where it takes the run-ahead copy's value), two branches sharing one run-ahead copy, a loop whose counter branch keeps the speculative distance while its walk gets 1; rejected: a scan, a store that may clobber the chase, a store that may write only the next pointers, a float load, a load through a global; nothing changes without the feature or with the flag |
| `CodeGen/RISCV/ns-branch-condition-pipelining-validity.ll` | the validity bit as an XLen integer (at D = 2; and at the default 1, a key search in IR and assembly, whose chase and step load are gone, and `Child()` in assembly: `lb.p`, no `andi`, no `slli`/`srai`, no step load): a circular list (exit on true), a key search (continue on true), lout's `Child()`, a chase step that no condition loads, a loop that continues while the next pointer is null; rejected: a latch that cannot be computed ahead, a latch loading a float, a store that may write only the next pointers |

| `CodeGen/RISCV/ns-pred-load.ll` (the end) | the extension choice with an equality user: a byte tested for zero and sign-extended is `lb.p`; with a signed comparison instead it stays `lbu.p`; a halfword tested for equality and zero-extended is `lhu.p` |

### 7.5 How it was checked (2026-12-21)

- **Lit:** `CodeGen/RISCV` + `MC/RISCV` fail the same 1,714 tests by name as before.
- **Mutations:** 13 deliberate breakages, each caught by the two tests above:
  - the `.nz` predicate on the address instead of the base; the exit direction ignored;
  - the validity bit's continue condition not inverted; a load without its bit;
  - `.nz` roots unchecked; scans allowed; chase loads not memory-checked;
  - each run-ahead step on the next iteration's bit; the flag or the feature ignored; `v(0) = 0`;
  - the distance option ignored.
- **Nothing changes with the flag:** with `-riscv-ns-disable-pred-loads`, every MiBench, musl and compiler-rt object is byte-identical to the compiler without this change.
- **On gem5:**
  - **A test program:** the walk, a key search, a circular list and lout's `Child()` as C, compiled by this pass, with poisoned pointers past every stopping point. It gives the right result in all 256 checks, at D = 1 (the default), 2, 3 and 4.
  - **Exact counts:** gem5 commits exactly the predicated loads, and the off ones, that the pipelining's shape predicts.
- **Address audits** (gem5 execution traces, at D = 4):
  - **The test program:** every address a predicated load reads while on is read by the same program built without predicated loads.
  - **A 2M-cycle window of dijkstra:** the same holds against the program's own loads (153,980 loads).
- **Performance:** the optimization guide's 2.9.
- **The cleanup** (step from the run-ahead copy at D = 1, the bit as an XLen integer, equality users neutral;
  2026-12-21 night):
  - lit: the same 1,714 failures by name;
  - 18 mutations caught: the 13 above, plus the step taken at any distance, the step not taken, the step taken one
    iteration too far ahead, every comparison neutral, and none neutral;
  - nothing changes with the flag: every object identical, apart from lout's and sphinx's build dates;
  - the test program on gem5: 256 checks at D = 1 to 4, with exactly the predicted predicated loads (on and off),
    unchanged, as the step it removes was an ordinary load.
