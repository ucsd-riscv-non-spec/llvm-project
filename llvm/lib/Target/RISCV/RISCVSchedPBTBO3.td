//===-- RISCVSchedPBTBO3.td - PBTB gem5 O3 core ------------*- tablegen -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

//===----------------------------------------------------------------------===//
// The RISC-V out-of-order core of the PBTB gem5 fork: gem5's O3 CPU as
// pbtb/configs/pbtb/riscv_o3_core.py configures it. Selected with
// -mtune=pbtb-o3. The Non-Spec compiler's pbtb-o3 is the same model with the
// mispredict penalty of its pb instruction in place of an ordinary branch's.
//
// Units, counts and latencies are the FUDesc entries of riscv_o3_core.py, and
// the op classes are those gem5's RISC-V decoder gives each instruction.
// Dependent chains on that core in gem5 confirmed every latency they covered
// (add, mul, mulw, div, divw, remu, fadd, fmul, fmadd through either input,
// fdiv, fsqrt, fsgnj, fmin, fcvt, fmv and feq), and the throughputs of the
// ALU, mul, div, FPU and load units. Loads are the exception: an L1 hit is 5
// cycles from load to use, the FU's 4 plus the cache.
//
// * Front end: fetch reads one 16-byte buffer a cycle, four 32-bit or eight
//   16-bit instructions. Decode, rename and dispatch are 8 wide, but
//   independent 32-bit adds sustain 3.7 a cycle and 16-bit ones 6 (the six
//   ALUs), so IssueWidth is the 32-bit figure, 4.
// * Window: 384-entry ROB, 168-entry unified issue queue, 128 loads and 72
//   stores in flight.
// * Units (gem5 op classes):
//   * ALU x6: IntAlu, which includes the bit-manipulation extensions.
//   * MulDiv x2: IntMult, 4 cycles, pipelined; IntDiv, 5 cycles, not
//     pipelined (div, divu, rem, remu and their W forms alike).
//   * FPU x3: every FP operation. fadd/fsub 3, fmul 4, fmadd 5; compare,
//     min/max, sign injection, classify, conversion and fmv 3; fdiv 9 and
//     fsqrt 33, neither pipelined.
//   * Load x2 (5 cycles), Store x4. A load of a word just stored has it 7
//     cycles after the store's data was ready.
// * Branches: a mispredicted conditional branch costs 13 cycles (a bne on a
//   random condition against one on a constant condition, 12.8 to 13.2 over
//   five body sizes). CSR accesses have no unit in gem5 and serialize; they
//   are modelled as ALU operations.
//===----------------------------------------------------------------------===//

def PBTBO3Model : SchedMachineModel {
  int IssueWidth = 4;
  int MicroOpBufferSize = 384;
  int LoadLatency = 5;
  int MispredictPenalty = 13;
  let CompleteModel = 0;
}

let SchedModel = PBTBO3Model in {
//===----------------------------------------------------------------------===//
// Resources
//===----------------------------------------------------------------------===//
def PBTBO3ALU : ProcResource<6>;
def PBTBO3MulDiv : ProcResource<2>;
def PBTBO3FPU : ProcResource<3>;
def PBTBO3Load : ProcResource<2>;
def PBTBO3Store : ProcResource<4>;

//===----------------------------------------------------------------------===//
// Branches
//===----------------------------------------------------------------------===//
def : WriteRes<WriteJmp, [PBTBO3ALU]>;
def : WriteRes<WriteJalr, [PBTBO3ALU]>;
def : WriteRes<WriteJal, [PBTBO3ALU]>;

//===----------------------------------------------------------------------===//
// Integer arithmetic and logic
//===----------------------------------------------------------------------===//
def : WriteRes<WriteIALU, [PBTBO3ALU]>;
def : WriteRes<WriteIALU32, [PBTBO3ALU]>;
def : WriteRes<WriteShiftImm, [PBTBO3ALU]>;
def : WriteRes<WriteShiftImm32, [PBTBO3ALU]>;
def : WriteRes<WriteShiftReg, [PBTBO3ALU]>;
def : WriteRes<WriteShiftReg32, [PBTBO3ALU]>;

//===----------------------------------------------------------------------===//
// Integer multiplication and division
//===----------------------------------------------------------------------===//
let Latency = 4 in {
  def : WriteRes<WriteIMul, [PBTBO3MulDiv]>;
  def : WriteRes<WriteIMul32, [PBTBO3MulDiv]>;
}

let Latency = 5, ReleaseAtCycles = [5] in {
  def : WriteRes<WriteIDiv, [PBTBO3MulDiv]>;
  def : WriteRes<WriteIDiv32, [PBTBO3MulDiv]>;
  def : WriteRes<WriteIRem, [PBTBO3MulDiv]>;
  def : WriteRes<WriteIRem32, [PBTBO3MulDiv]>;
}

//===----------------------------------------------------------------------===//
// Memory
//===----------------------------------------------------------------------===//
let Latency = 5 in {
  def : WriteRes<WriteLDB, [PBTBO3Load]>;
  def : WriteRes<WriteLDH, [PBTBO3Load]>;
  def : WriteRes<WriteLDW, [PBTBO3Load]>;
  def : WriteRes<WriteLDD, [PBTBO3Load]>;
  def : WriteRes<WriteFLD16, [PBTBO3Load]>;
  def : WriteRes<WriteFLD32, [PBTBO3Load]>;
  def : WriteRes<WriteFLD64, [PBTBO3Load]>;
}

def : WriteRes<WriteSTB, [PBTBO3Store]>;
def : WriteRes<WriteSTH, [PBTBO3Store]>;
def : WriteRes<WriteSTW, [PBTBO3Store]>;
def : WriteRes<WriteSTD, [PBTBO3Store]>;
def : WriteRes<WriteFST16, [PBTBO3Store]>;
def : WriteRes<WriteFST32, [PBTBO3Store]>;
def : WriteRes<WriteFST64, [PBTBO3Store]>;

// Atomics: lr is a load and the AMOs load and store; sc and the AMOs return
// their result no sooner than a load.
let Latency = 5 in {
  def : WriteRes<WriteAtomicLDW, [PBTBO3Load]>;
  def : WriteRes<WriteAtomicLDD, [PBTBO3Load]>;
  def : WriteRes<WriteAtomicW, [PBTBO3Load, PBTBO3Store]>;
  def : WriteRes<WriteAtomicD, [PBTBO3Load, PBTBO3Store]>;
  def : WriteRes<WriteAtomicB, [PBTBO3Load, PBTBO3Store]>;
  def : WriteRes<WriteAtomicH, [PBTBO3Load, PBTBO3Store]>;
  def : WriteRes<WriteAtomicSTW, [PBTBO3Store]>;
  def : WriteRes<WriteAtomicSTD, [PBTBO3Store]>;
}

//===----------------------------------------------------------------------===//
// Floating point
//===----------------------------------------------------------------------===//
let Latency = 3 in {
  def : WriteRes<WriteFAdd16, [PBTBO3FPU]>;
  def : WriteRes<WriteFAdd32, [PBTBO3FPU]>;
  def : WriteRes<WriteFAdd64, [PBTBO3FPU]>;
  def : WriteRes<WriteFSGNJ16, [PBTBO3FPU]>;
  def : WriteRes<WriteFSGNJ32, [PBTBO3FPU]>;
  def : WriteRes<WriteFSGNJ64, [PBTBO3FPU]>;
  def : WriteRes<WriteFMinMax16, [PBTBO3FPU]>;
  def : WriteRes<WriteFMinMax32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMinMax64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCmp16, [PBTBO3FPU]>;
  def : WriteRes<WriteFCmp32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCmp64, [PBTBO3FPU]>;
  def : WriteRes<WriteFClass16, [PBTBO3FPU]>;
  def : WriteRes<WriteFClass32, [PBTBO3FPU]>;
  def : WriteRes<WriteFClass64, [PBTBO3FPU]>;
}

let Latency = 4 in {
  def : WriteRes<WriteFMul16, [PBTBO3FPU]>;
  def : WriteRes<WriteFMul32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMul64, [PBTBO3FPU]>;
}

let Latency = 5 in {
  def : WriteRes<WriteFMA16, [PBTBO3FPU]>;
  def : WriteRes<WriteFMA32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMA64, [PBTBO3FPU]>;
}

let Latency = 9, ReleaseAtCycles = [9] in {
  def : WriteRes<WriteFDiv16, [PBTBO3FPU]>;
  def : WriteRes<WriteFDiv32, [PBTBO3FPU]>;
  def : WriteRes<WriteFDiv64, [PBTBO3FPU]>;
}

let Latency = 33, ReleaseAtCycles = [33] in {
  def : WriteRes<WriteFSqrt16, [PBTBO3FPU]>;
  def : WriteRes<WriteFSqrt32, [PBTBO3FPU]>;
  def : WriteRes<WriteFSqrt64, [PBTBO3FPU]>;
}

// Conversions and moves between the register files (gem5's FloatCvt).
let Latency = 3 in {
  def : WriteRes<WriteFCvtI32ToF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtI32ToF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtI32ToF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtI64ToF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtI64ToF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtI64ToF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF16ToI32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF16ToI64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF32ToI32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF32ToI64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF64ToI32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF64ToI64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF16ToF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF16ToF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF32ToF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF32ToF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF64ToF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFCvtF64ToF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovI16ToF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovI32ToF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovI64ToF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovF16ToI16, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovF32ToI32, [PBTBO3FPU]>;
  def : WriteRes<WriteFMovF64ToI64, [PBTBO3FPU]>;
}

// Zfa
let Latency = 3 in {
  def : WriteRes<WriteFRoundF16, [PBTBO3FPU]>;
  def : WriteRes<WriteFRoundF32, [PBTBO3FPU]>;
  def : WriteRes<WriteFRoundF64, [PBTBO3FPU]>;
  def : WriteRes<WriteFLI16, [PBTBO3FPU]>;
  def : WriteRes<WriteFLI32, [PBTBO3FPU]>;
  def : WriteRes<WriteFLI64, [PBTBO3FPU]>;
}

//===----------------------------------------------------------------------===//
// Zicsr
//===----------------------------------------------------------------------===//
def : WriteRes<WriteCSR, [PBTBO3ALU]>;

//===----------------------------------------------------------------------===//
// Bit manipulation (Zba, Zbb, Zbc, Zbs, Zbkb, Zbkx): IntAlu in gem5.
//===----------------------------------------------------------------------===//
def : WriteRes<WriteSHXADD, [PBTBO3ALU]>;
def : WriteRes<WriteSHXADD32, [PBTBO3ALU]>;
def : WriteRes<WriteCLZ, [PBTBO3ALU]>;
def : WriteRes<WriteCTZ, [PBTBO3ALU]>;
def : WriteRes<WriteCPOP, [PBTBO3ALU]>;
def : WriteRes<WriteCLZ32, [PBTBO3ALU]>;
def : WriteRes<WriteCTZ32, [PBTBO3ALU]>;
def : WriteRes<WriteCPOP32, [PBTBO3ALU]>;
def : WriteRes<WriteRotateReg, [PBTBO3ALU]>;
def : WriteRes<WriteRotateImm, [PBTBO3ALU]>;
def : WriteRes<WriteRotateReg32, [PBTBO3ALU]>;
def : WriteRes<WriteRotateImm32, [PBTBO3ALU]>;
def : WriteRes<WriteREV8, [PBTBO3ALU]>;
def : WriteRes<WriteORCB, [PBTBO3ALU]>;
def : WriteRes<WriteIMinMax, [PBTBO3ALU]>;
def : WriteRes<WriteCLMUL, [PBTBO3ALU]>;
def : WriteRes<WriteSingleBit, [PBTBO3ALU]>;
def : WriteRes<WriteSingleBitImm, [PBTBO3ALU]>;
def : WriteRes<WriteBEXT, [PBTBO3ALU]>;
def : WriteRes<WriteBEXTI, [PBTBO3ALU]>;
def : WriteRes<WriteBREV8, [PBTBO3ALU]>;
def : WriteRes<WritePACK, [PBTBO3ALU]>;
def : WriteRes<WritePACK32, [PBTBO3ALU]>;
def : WriteRes<WriteZIP, [PBTBO3ALU]>;
def : WriteRes<WriteXPERM, [PBTBO3ALU]>;

//===----------------------------------------------------------------------===//
// Misc
//===----------------------------------------------------------------------===//
let Latency = 0 in
def : WriteRes<WriteNop, [PBTBO3ALU]>;

//===----------------------------------------------------------------------===//
// Bypass and advance: gem5 forwards every result to every unit, so no
// operand is read late.
//===----------------------------------------------------------------------===//
def : ReadAdvance<ReadJmp, 0>;
def : ReadAdvance<ReadJalr, 0>;
def : ReadAdvance<ReadCSR, 0>;
def : ReadAdvance<ReadStoreData, 0>;
def : ReadAdvance<ReadMemBase, 0>;
def : ReadAdvance<ReadIALU, 0>;
def : ReadAdvance<ReadIALU32, 0>;
def : ReadAdvance<ReadShiftImm, 0>;
def : ReadAdvance<ReadShiftImm32, 0>;
def : ReadAdvance<ReadShiftReg, 0>;
def : ReadAdvance<ReadShiftReg32, 0>;
def : ReadAdvance<ReadIDiv, 0>;
def : ReadAdvance<ReadIDiv32, 0>;
def : ReadAdvance<ReadIRem, 0>;
def : ReadAdvance<ReadIRem32, 0>;
def : ReadAdvance<ReadIMul, 0>;
def : ReadAdvance<ReadIMul32, 0>;
def : ReadAdvance<ReadAtomicWA, 0>;
def : ReadAdvance<ReadAtomicWD, 0>;
def : ReadAdvance<ReadAtomicDA, 0>;
def : ReadAdvance<ReadAtomicDD, 0>;
def : ReadAdvance<ReadAtomicLDW, 0>;
def : ReadAdvance<ReadAtomicLDD, 0>;
def : ReadAdvance<ReadAtomicSTW, 0>;
def : ReadAdvance<ReadAtomicSTD, 0>;
def : ReadAdvance<ReadAtomicBA, 0>;
def : ReadAdvance<ReadAtomicBD, 0>;
def : ReadAdvance<ReadAtomicHA, 0>;
def : ReadAdvance<ReadAtomicHD, 0>;
def : ReadAdvance<ReadFStoreData, 0>;
def : ReadAdvance<ReadFMemBase, 0>;
def : ReadAdvance<ReadFAdd16, 0>;
def : ReadAdvance<ReadFAdd32, 0>;
def : ReadAdvance<ReadFAdd64, 0>;
def : ReadAdvance<ReadFMul16, 0>;
def : ReadAdvance<ReadFMul32, 0>;
def : ReadAdvance<ReadFMul64, 0>;
def : ReadAdvance<ReadFMA16, 0>;
def : ReadAdvance<ReadFMA16Addend, 0>;
def : ReadAdvance<ReadFMA32, 0>;
def : ReadAdvance<ReadFMA32Addend, 0>;
def : ReadAdvance<ReadFMA64, 0>;
def : ReadAdvance<ReadFMA64Addend, 0>;
def : ReadAdvance<ReadFDiv16, 0>;
def : ReadAdvance<ReadFDiv32, 0>;
def : ReadAdvance<ReadFDiv64, 0>;
def : ReadAdvance<ReadFSqrt16, 0>;
def : ReadAdvance<ReadFSqrt32, 0>;
def : ReadAdvance<ReadFSqrt64, 0>;
def : ReadAdvance<ReadFCmp16, 0>;
def : ReadAdvance<ReadFCmp32, 0>;
def : ReadAdvance<ReadFCmp64, 0>;
def : ReadAdvance<ReadFSGNJ16, 0>;
def : ReadAdvance<ReadFSGNJ32, 0>;
def : ReadAdvance<ReadFSGNJ64, 0>;
def : ReadAdvance<ReadFMinMax16, 0>;
def : ReadAdvance<ReadFMinMax32, 0>;
def : ReadAdvance<ReadFMinMax64, 0>;
def : ReadAdvance<ReadFCvtF16ToI32, 0>;
def : ReadAdvance<ReadFCvtF16ToI64, 0>;
def : ReadAdvance<ReadFCvtF32ToI32, 0>;
def : ReadAdvance<ReadFCvtF32ToI64, 0>;
def : ReadAdvance<ReadFCvtF64ToI32, 0>;
def : ReadAdvance<ReadFCvtF64ToI64, 0>;
def : ReadAdvance<ReadFCvtI32ToF16, 0>;
def : ReadAdvance<ReadFCvtI32ToF32, 0>;
def : ReadAdvance<ReadFCvtI32ToF64, 0>;
def : ReadAdvance<ReadFCvtI64ToF16, 0>;
def : ReadAdvance<ReadFCvtI64ToF32, 0>;
def : ReadAdvance<ReadFCvtI64ToF64, 0>;
def : ReadAdvance<ReadFCvtF16ToF32, 0>;
def : ReadAdvance<ReadFCvtF16ToF64, 0>;
def : ReadAdvance<ReadFCvtF32ToF16, 0>;
def : ReadAdvance<ReadFCvtF32ToF64, 0>;
def : ReadAdvance<ReadFCvtF64ToF16, 0>;
def : ReadAdvance<ReadFCvtF64ToF32, 0>;
def : ReadAdvance<ReadFMovF16ToI16, 0>;
def : ReadAdvance<ReadFMovI16ToF16, 0>;
def : ReadAdvance<ReadFMovF32ToI32, 0>;
def : ReadAdvance<ReadFMovI32ToF32, 0>;
def : ReadAdvance<ReadFMovF64ToI64, 0>;
def : ReadAdvance<ReadFMovI64ToF64, 0>;
def : ReadAdvance<ReadFClass16, 0>;
def : ReadAdvance<ReadFClass32, 0>;
def : ReadAdvance<ReadFClass64, 0>;
def : ReadAdvance<ReadFRoundF16, 0>;
def : ReadAdvance<ReadFRoundF32, 0>;
def : ReadAdvance<ReadFRoundF64, 0>;
def : ReadAdvance<ReadSHXADD, 0>;
def : ReadAdvance<ReadSHXADD32, 0>;
def : ReadAdvance<ReadRotateImm, 0>;
def : ReadAdvance<ReadRotateImm32, 0>;
def : ReadAdvance<ReadRotateReg, 0>;
def : ReadAdvance<ReadRotateReg32, 0>;
def : ReadAdvance<ReadCLZ, 0>;
def : ReadAdvance<ReadCLZ32, 0>;
def : ReadAdvance<ReadCTZ, 0>;
def : ReadAdvance<ReadCTZ32, 0>;
def : ReadAdvance<ReadCPOP, 0>;
def : ReadAdvance<ReadCPOP32, 0>;
def : ReadAdvance<ReadREV8, 0>;
def : ReadAdvance<ReadORCB, 0>;
def : ReadAdvance<ReadIMinMax, 0>;
def : ReadAdvance<ReadCLMUL, 0>;
def : ReadAdvance<ReadSingleBit, 0>;
def : ReadAdvance<ReadSingleBitImm, 0>;
def : ReadAdvance<ReadBREV8, 0>;
def : ReadAdvance<ReadPACK, 0>;
def : ReadAdvance<ReadPACK32, 0>;
def : ReadAdvance<ReadZIP, 0>;
def : ReadAdvance<ReadXPERM, 0>;

//===----------------------------------------------------------------------===//
// Unsupported extensions
//===----------------------------------------------------------------------===//
defm : UnsupportedSchedQ;
defm : UnsupportedSchedV;
defm : UnsupportedSchedZfaWithQ;
defm : UnsupportedSchedZvk;
defm : UnsupportedSchedSFB;
defm : UnsupportedSchedXsf;
}
