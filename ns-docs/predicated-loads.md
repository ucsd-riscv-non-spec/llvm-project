# Predicated loads (`Xnspload`)

A load that does nothing when its predicate register is zero. It lets branch condition pipelining compute the conditions of later iterations ahead of time even when they depend on a load, such as a pointer chase `p = p->next`, which today stops pipelining. Only the pb toolchains (the workspace's `ns-*` configurations) get it; the vanilla and nsb baselines never do.

**Status (2026-12-21):**
- **Done:** the assembler, disassembler and printer (the MC layer), with tests.
- **Next:** an IR intrinsic and its instruction selection, then the use in pipelining.
- **So far nothing generates these instructions;** they can only be written in assembly.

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

## 5. Tests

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
