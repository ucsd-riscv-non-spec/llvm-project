# The LLVM Compiler Infrastructure

Non-speculative RISCV modification to the [LLVM Project](https://github.com/llvm/llvm-project).

## Overview of changes
- Added new BMOV/PBAL instructions to RISCV ISA
- Removed tablegen instruction selection for Pseudo branch instructions
- Added Pseudo branch instruction expansion after optimizations
	- See RISCVExpandPseudoInsts.cpp
- Added Branch Support Analysis pass (used to emit PBAL labels)
	- See RISCVBranchSupportAnalysis.{h,cpp} and RISCVAsmPrinter.cpp
- Added Branch Condition Pipelining pass (software pipelining of loop branch conditions)
	- Pushes each in-loop branch's condition into its branch register's FIFO
	  N iterations before the PB consumes it
	- See RISCVBranchConditionPipelining.cpp and the llvm.riscv.ns.cond.* intrinsics
- Added the `pbtb-o3` tune CPU (`-mtune=pbtb-o3`): a scheduling model and alignment for the gem5 O3 core
	- See RISCVSchedPBTBO3.td and [ns-docs/pbtb-o3.md](ns-docs/pbtb-o3.md)
- Moved each conditional PB's condition push (BMOVC) away from its PB, and the instructions it reads with it
	- A loop branch's paired push moves up within its block; every other push is hoisted after its target setup,
	  into earlier blocks too; a pre-RA scheduler mutation computes branch conditions early in their block
	- See RISCVBranchSetupHoisting.cpp, RISCVTargetMachine.cpp and
	  [ns-docs/condition-push-placement.md](ns-docs/condition-push-placement.md)
	
## New Compiler Flags
| Flag                                      | Description                                              |
|-------------------------------------------|----------------------------------------------------------|
| `-riscv-ns-disable-hardware-loops`        | Disables BMOVC_LOOP transformation/emission              |
| `-riscv-ns-disable-branch-setup-hoisting` | Disables BMOV hoisting optimization pass                 |
| `-riscv-ns-disable-cross-bb-hoisting`     | Disables cross basic block hoisting of BMOV instructions |
| `-riscv-ns-hoist-max-freq-ratio=N`        | Hoists no BMOV into a block expected to run more than N times as often as its own (default 2, 0 for no limit) |
| `-riscv-ns-disable-branch-reg-hints`      | Lets the register allocator pick each branch's B-register without a preference |
| `-riscv-ns-hoist-paired-push=false`       | Keeps a loop branch's paired BMOVC right before its PB (default true: it moves up within its block) |
| `-riscv-ns-hoist-push-after-target=false` | Hoists a branch's BMOVC before its BMOVT has moved, so the BMOVT stops it (default true: after it, so the BMOVC can follow its operand up) |
| `-riscv-ns-branch-cond-lead=N`            | Has the pre-RA scheduler compute a conditional branch's operands N cycles before the block's end (default 8, 0 to disable) |
| `-riscv-ns-disable-software-pipelining`   | Disables branch condition pipelining                     |
| `-riscv-ns-swp-distance=N`                | Iterations ahead to compute conditions (default 16, max 62) |

From clang, pass these flags through `-mllvm`.

[ns-docs/optimization-guide.md](ns-docs/optimization-guide.md) covers every Non-Spec flag, including
the ones not listed above: what each one does, its default, when to change it, and what has been measured.

## Known Issues
- `RISCVExpandPseudo` claims to preserve every analysis (`AU.setPreservesAll()`), but
  `expandCCOp` splits blocks when it expands the `PseudoCC*` instructions (selected with
  `short-forward-branch-opt`), leaving its `MachineDominatorTree` and `MachineLoopInfo` stale
	- Latent for now: `RISCVExpandAtomicPseudo` runs next and preserves neither, so the
	  pass manager frees them and `RISCVBranchSetupHoisting` gets freshly computed ones
	- Becomes a real bug if a pass that needs them is scheduled right after
	  `RISCVExpandPseudo`, or if `RISCVExpandAtomicPseudo` starts preserving them
	- Fix by dropping `setPreservesAll()`, or by updating both analyses in `expandCCOp`
	- See RISCVExpandPseudoInsts.cpp


## My CMake Setup
```bash
-G Ninja
-DCMAKE_C_COMPILER=clang
-DCMAKE_CXX_COMPILER=clang++
-DCMAKE_BUILD_TYPE=Debug
"-DLLVM_ENABLE_PROJECTS=clang;lld"
-DLLVM_TARGETS_TO_BUILD=RISCV
-DLLVM_DEFAULT_TARGET_TRIPLE=riscv64-unknown-linux-gnu
-DCLANG_DEFAULT_RTLIB=compiler-rt
-DCLANG_DEFAULT_LINKER=lld
-DCLANG_DEFAULT_CXX_STDLIB=libc++
-DCLANG_DEFAULT_UNWINDLIB=libunwind
-DLLVM_RUNTIME_TARGETS=riscv64-unknown-linux-gnu
"-DLLVM_ENABLE_RUNTIMES=compiler-rt;libunwind;libc;libcxx;libcxxabi"
-DRUNTIMES_riscv64-unknown-linux-gnu_LIBUNWIND_USE_COMPILER_RT=ON
-DRUNTIMES_riscv64-unknown-linux-gnu_LIBUNWIND_ENABLE_SHARED=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_LIBCXXABI_ENABLE_SHARED=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_LIBCXX_ENABLE_SHARED=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_LIBC_KERNEL_HEADERS=/home/mitchell/riscv-kernel-headers/include
"-DRUNTIMES_riscv64-unknown-linux-gnu_LLVM_ENABLE_RUNTIMES=compiler-rt;libunwind;libc;libcxx;libcxxabi"
-DRUNTIMES_riscv64-unknown-linux-gnu_LLVM_INCLUDE_TESTS=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_COMPILER_RT_BUILD_SANITIZERS=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_COMPILER_RT_BUILD_XRAY=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_COMPILER_RT_BUILD_LIBFUZZER=OFF
-DRUNTIMES_riscv64-unknown-linux-gnu_COMPILER_RT_BUILD_MEMPROF=OFF
```

## How to Build
```bash
ninja -C build llc llvm-mc llvm-objdump
```

List of Implicit LLVM Assumptions that are not documented anywhere:
- Branch instructions will always hold their branch target
- All terminators of a basic block will be at the end of a basic block
- All Phi instructions must be at the beginning of a basic block
- LLVM will just copy MachineInstr's as it pleases without letting you know

# NOTES TO SELF
- Try reverting back to old MachineBasicBlock.cpp, I don't think my changes matter anymore..

