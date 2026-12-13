# Tuning for the gem5 O3 core (`-mtune=pbtb-o3`)

`pbtb-o3` is a tune CPU for the core the Non-Spec work runs on: gem5's O3 CPU
as `pbtb/configs/pbtb/riscv_o3_core.py` configures it. It sets a scheduling
model measured on that core, aligns functions and loops to its 16-byte fetch
blocks, and gives the cache line size. It is opt-in: without `-mtune`, the
compiler keeps generic tuning (no scheduling model), as before.

It changes only tuning. It does not change `-march`, and the Non-Spec passes
neither read the model nor change with it: pseudo expansion and branch setup
hoisting run after both schedulers. Documented against `8f90da2b2365`,
2026-12-07.

## 1. Using it

- Clang: `-mtune=pbtb-o3`.
- A workspace configuration: `flags = ["-mtune=pbtb-o3"]` in
  `config/toolchains.toml`. `build-musl` and `build-runtimes` compile musl and
  compiler-rt with the flags and write them into the configuration's
  `clang.cfg`, so `nscc` applies them to programs too.
- IR and `llc`: the function attribute `"tune-cpu"="pbtb-o3"`.
- `llvm-mca`: `-mcpu=pbtb-o3`. A tune CPU has no extensions, so add them:
  `-mtriple=riscv64 -mattr=+64bit,+m,+a,+f,+d,+c`.

The vanilla compiler (upstream 21.1.8) has no `pbtb-o3`. For a vanilla
comparison built the same way, `-falign-functions=16 -falign-loops=16` gives
it the same alignment (section 4), but not the scheduling model.

## 2. What it sets

| Setting | Value | Source |
|---|---|---|
| `IssueWidth` | 4 | fetch reads 16 bytes a cycle: 4 full-size instructions. Independent 32-bit adds sustain 3.7 a cycle, 16-bit ones 6 (the 6 ALUs); decode and dispatch are 8 wide |
| `MicroOpBufferSize` | 384 | ROB entries (the issue queue holds 168) |
| `LoadLatency` | 5 | measured load to use on an L1 hit: the FU's 4 cycles plus the cache |
| `MispredictPenalty` | 8 | measured, a `pb` on a random condition |
| ALU x6 | 1 cycle | IntAlu, which also runs `bmovs`, `bmovt`, `bmovc` and the bit-manipulation extensions |
| MulDiv x2 | mul 4, pipelined; div/rem 5, not pipelined | IntMult, IntDiv |
| FPU x3 | fadd 3, fmul 4, fmadd 5, fdiv 9 and fsqrt 33 (not pipelined), everything else 3 | Float* op classes, including int/FP conversions and `fmv` |
| Load x2, Store x4 | loads 5, stores 1 | MemRead, MemWrite |
| `PrefFunctionAlignment`, `PrefLoopAlignment` | 16 | fetch reads aligned 16-byte blocks |
| `CacheLineSize` | 64 | gem5's classic caches |

The units, their counts and latencies are the `FUDesc` entries of
`riscv_o3_core.py`, and each instruction's unit is the op class gem5's RISC-V
decoder gives it. The model is in `llvm/lib/Target/RISCV/RISCVSchedPBTBO3.td`.

What in the compiler uses it:

- The pre-RA machine scheduler. Without a model it assumed 4 cycles for a
  load and 1 for everything else, one instruction a cycle, in order.
- The machine combiner's critical-path check, and SelectOptimize's
  select-versus-branch cost (`MispredictPenalty`, 8 instead of the default 10).
- How many instructions may build a constant before a constant-pool load is
  cheaper: `LoadLatency + 1`, 6 instead of 5.
- Block placement and the asm printer, for the alignment.

The post-RA scheduler stays off (section 4).

## 3. The measurements

[`pbtb-o3-microbench.py`](pbtb-o3-microbench.py) measures the core:
each test is a loop around 256 copies of one instruction, as a dependent chain
or spread over 16 registers, run at 100 and 300 iterations. The cycle
difference over the extra instructions is the cost of one. Run it with the
workspace's `nscc` and `sim` on `PATH` after changing `riscv_o3_core.py`.

| Test | Cycles |
|---|---|
| `add` chain / independent 32-bit / independent 16-bit | 1 / 0.27 / 0.17 |
| `ld` chain (load to use) / independent | 5 / 0.5 |
| `sd` then `ld` of the same word (forwarding), per pair | 7 |
| `mul`, `mulw` chain / independent | 4 / 0.5 |
| `div`, `divw`, `remu` chain / independent | 5 / 2.5 |
| `fadd.d` chain / independent | 3 / 0.35 |
| `fmul.d` / `fmadd.d` (either input) chain | 4 / 5 |
| `fdiv.d` chain / independent | 9 / 3.0 |
| `fsqrt.d` chain / independent | 33 / 11.0 |
| `fsgnj.d`, `fmin.d`, `fcvt`, `fmv`, `feq` | 3 |
| `fld` then `fmv.x.d`, per pair | 8 |

The branch test computes each `pb`'s condition late, at the end of a serial
xorshift, so fetch predicts the `pb` before its `bmovc` executes. With a random
condition, 0.50 of the `pb`s mispredict and each costs 13.6 cycles; with a
constant one, none mispredict and each costs 9.6. That is 8.0 cycles per
mispredict (7.9 to 8.1 over five body sizes). The constant case also shows the
other cost of a late condition: each `pb` takes 9.6 cycles where its xorshift
needs 6, because the `pb` holds dispatch of everything after it until its
`bmovc` has executed.

## 4. Effect

basicmath_small, stringsearch (search_small) and dijkstra_small, built at
`-O3` with musl `0258657f2cc8` and compiler-rt `7e3ac9a7cfaa` (the `current`
configuration's), every part compiled with each variant's flags. Each variant
was linked at 4 code offsets (a 0-, 4-, 8- or 12-byte object linked first) and
run from 2 path lengths, since both move cycles. Cycles are the mean of the 8
runs; sd is their standard deviation. Outputs were identical in every run.
The `pbtb-o3` binaries are byte-identical to those built with the model and
the two alignment flags.

| Variant | basicmath (sd) | stringsearch (sd) | dijkstra (sd) |
|---|---|---|---|
| generic (no `-mtune`) | 53.234M (306K) | 198.0K (6.2K) | 33.237M (550K) |
| model only | +0.22% (285K) | +0.14% (6.4K) | +0.73% (1111K) |
| alignment only (`-falign-functions=16 -falign-loops=16`) | +0.13% (1K) | -2.94% (0.1K) | -0.92% (1K) |
| **`-mtune=pbtb-o3`** (model and alignment) | **+0.25%** (15K) | **-4.62%** (0.1K) | **-0.73%** (1K) |
| model, function alignment only | -0.16% (52K) | +2.87% (0.2K) | +4.20% (1K) |
| model, loop alignment only | +0.17% (11K) | -3.90% (0.0K) | -0.35% (0.3K) |

- **The model is neutral on cycles.** Compared without layout noise (alignment
  only, then `pbtb-o3`): +0.12% basicmath, -1.72% stringsearch, +0.20%
  dijkstra. It cuts basicmath's committed instructions by 1.6% (113.6M to
  111.7M): the soft-float builtins (`__addtf3`, `__divtf3`, `__multf3`) and
  `fmt_fp` get shorter. Scheduling stays inside a block and runs before the
  branch setups exist, so it does not move a `pb`'s condition earlier.
- **Loop alignment is the gain, and it removes layout noise.** Without it,
  dijkstra's cycles vary by up to 9% with the code offset (31.9M to 34.7M under
  the model); with it, by less than 0.01%. Function alignment alone also fixes
  the layout, but to a bad one here.
- The alignment costs instructions: NOPs before a loop run on each entry
  (+0.5% on basicmath, +3% on stringsearch).

Three other settings were tried, each against generic tuning and without
alignment, so they compare with the model alone (+0.22% / +0.14% / +0.73%):
`IssueWidth = 8`, the dispatch width (+0.41% / +0.23% / +0.23%); a branch
reading its condition 2 cycles early, `ReadAdvance<ReadJmp, -2>`, to compute
conditions earlier in a block (+0.65% / +0.14% / +0.69%); and the post-RA
scheduler, `+use-postra-scheduler` (+0.68% / +0.91% / +0.45%). None differs
from the model alone by more than the layout noise, so the model keeps the
measured width and latencies and the post-RA scheduler stays off.

MiBench cjpeg/djpeg could not be measured: `jcphuff.c` (`hardware loop in
encode_mcu_AC_first has no PseudoLoopSetup of its own`) and `wrbmp.c` (`Not
supported instr` in the asm printer) fail to compile at `-O3` with or without
`-mtune`.
