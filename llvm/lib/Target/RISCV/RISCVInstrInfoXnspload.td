//===-- RISCVInstrInfoXnspload.td - Predicated loads -------*- tablegen -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// [Non-Spec] Predicated loads (Xnspload), see ns-docs/predicated-loads.md.
//
//   l{b,h,w,d,bu,hu,wu}.p  rd, off(rs1), rs2
//     x[rs2] != 0: exactly the base load with the same funct3.
//     x[rs2] == 0: rd = 0, with no memory access and no fault.
//
//   l*.nz  rd, off(rs1)  =  l*.p rd, off(rs1), rs1   (load through a non-null
//                                                     base only)
//
// Encoding: major opcode 0x6B, R-type. The offset is unsigned and scaled by
// the access size: inst[31:25] = off / size. funct3 is the base LOAD's;
// funct3 = 111 is reserved, and so is rs2 = x0 (a load that never runs).
//
//===----------------------------------------------------------------------===//

//===----------------------------------------------------------------------===//
// Operand definitions.
//===----------------------------------------------------------------------===//

// The 7-bit offset field is scaled by the access size, so each width has its
// own offset operand: uimm7 for bytes (0-127), and the three below for
// halfwords (0-254), words (0-508) and doublewords (0-1016).

// An 8-bit unsigned immediate where the least significant bit is zero.
def uimm8_lsb0 : RISCVOp,
                 ImmLeaf<XLenVT, [{return isShiftedUInt<7, 1>(Imm);}]> {
  let ParserMatchClass = UImmAsmOperand<8, "Lsb0">;
  let EncoderMethod = "getImmOpValue";
  let DecoderMethod = "decodeUImmOperand<8>";
  let OperandType = "OPERAND_UIMM8_LSB0";
  let MCOperandPredicate = [{
    int64_t Imm;
    if (!MCOp.evaluateAsConstantImm(Imm))
      return false;
    return isShiftedUInt<7, 1>(Imm);
  }];
}

// A 9-bit unsigned immediate where the least significant two bits are zero.
def uimm9_lsb00 : RISCVOp,
                  ImmLeaf<XLenVT, [{return isShiftedUInt<7, 2>(Imm);}]> {
  let ParserMatchClass = UImmAsmOperand<9, "Lsb00">;
  let EncoderMethod = "getImmOpValue";
  let DecoderMethod = "decodeUImmOperand<9>";
  let OperandType = "OPERAND_UIMM9_LSB00";
  let MCOperandPredicate = [{
    int64_t Imm;
    if (!MCOp.evaluateAsConstantImm(Imm))
      return false;
    return isShiftedUInt<7, 2>(Imm);
  }];
}

// A 10-bit unsigned immediate where the least significant three bits are zero.
def uimm10_lsb000 : RISCVOp,
                    ImmLeaf<XLenVT, [{return isShiftedUInt<7, 3>(Imm);}]> {
  let ParserMatchClass = UImmAsmOperand<10, "Lsb000">;
  let EncoderMethod = "getImmOpValue";
  let DecoderMethod = "decodeUImmOperand<10>";
  let OperandType = "OPERAND_UIMM10_LSB000";
  let MCOperandPredicate = [{
    int64_t Imm;
    if (!MCOp.evaluateAsConstantImm(Imm))
      return false;
    return isShiftedUInt<7, 3>(Imm);
  }];
}

//===----------------------------------------------------------------------===//
// Instruction class.
//===----------------------------------------------------------------------===//

// The operands are in the order they are written: rd, off(rs1), rs2. Each def
// below sets inst[31:25] from its offset. The predicate rs2 has no read of its
// own in the scheduling models (ReadMemBase is for rs1).
let hasSideEffects = 0, mayLoad = 1, mayStore = 0 in
class NSPredLoad<bits<3> funct3, string opcodestr, DAGOperand offset>
    : RVInstRBase<funct3, OPC_NSPLOAD, (outs GPR:$rd),
                  (ins GPRMem:$rs1, offset:$imm, GPRNoX0:$rs2),
                  opcodestr, "$rd, ${imm}(${rs1}), $rs2">;

//===----------------------------------------------------------------------===//
// Instructions.
//===----------------------------------------------------------------------===//

let Predicates = [HasVendorXnspload], DecoderNamespace = "Xnspload" in {
let IsSignExtendingOpW = 1 in {
def LB_P : NSPredLoad<0b000, "lb.p", uimm7>,
           Sched<[WriteLDB, ReadMemBase]> {
  bits<7> imm;
  let Inst{31-25} = imm;
}
def LH_P : NSPredLoad<0b001, "lh.p", uimm8_lsb0>,
           Sched<[WriteLDH, ReadMemBase]> {
  bits<8> imm;
  let Inst{31-25} = imm{7-1};
}
def LW_P : NSPredLoad<0b010, "lw.p", uimm9_lsb00>,
           Sched<[WriteLDW, ReadMemBase]> {
  bits<9> imm;
  let Inst{31-25} = imm{8-2};
}
def LBU_P : NSPredLoad<0b100, "lbu.p", uimm7>,
            Sched<[WriteLDB, ReadMemBase]> {
  bits<7> imm;
  let Inst{31-25} = imm;
}
def LHU_P : NSPredLoad<0b101, "lhu.p", uimm8_lsb0>,
            Sched<[WriteLDH, ReadMemBase]> {
  bits<8> imm;
  let Inst{31-25} = imm{7-1};
}
} // IsSignExtendingOpW = 1

// As in the base ISA, ld and lwu exist on RV64 only.
let Predicates = [HasVendorXnspload, IsRV64] in {
def LWU_P : NSPredLoad<0b110, "lwu.p", uimm9_lsb00>,
            Sched<[WriteLDW, ReadMemBase]> {
  bits<9> imm;
  let Inst{31-25} = imm{8-2};
}
def LD_P : NSPredLoad<0b011, "ld.p", uimm10_lsb000>,
           Sched<[WriteLDD, ReadMemBase]> {
  bits<10> imm;
  let Inst{31-25} = imm{9-3};
}
} // Predicates = [HasVendorXnspload, IsRV64]
} // Predicates = [HasVendorXnspload], DecoderNamespace = "Xnspload"

//===----------------------------------------------------------------------===//
// Aliases.
//===----------------------------------------------------------------------===//

// l*.nz rd, off(rs1) is l*.p rd, off(rs1), rs1. It is printed whenever
// rs2 = rs1 (the repeated $rs1 makes the printer check that). The base is
// also the predicate, so it cannot be x0 here.
let Predicates = [HasVendorXnspload] in {
def : InstAlias<"lb.nz $rd, ${imm}(${rs1})",
                (LB_P GPR:$rd, GPRNoX0:$rs1, uimm7:$imm, GPRNoX0:$rs1)>;
def : InstAlias<"lh.nz $rd, ${imm}(${rs1})",
                (LH_P GPR:$rd, GPRNoX0:$rs1, uimm8_lsb0:$imm, GPRNoX0:$rs1)>;
def : InstAlias<"lw.nz $rd, ${imm}(${rs1})",
                (LW_P GPR:$rd, GPRNoX0:$rs1, uimm9_lsb00:$imm, GPRNoX0:$rs1)>;
def : InstAlias<"lbu.nz $rd, ${imm}(${rs1})",
                (LBU_P GPR:$rd, GPRNoX0:$rs1, uimm7:$imm, GPRNoX0:$rs1)>;
def : InstAlias<"lhu.nz $rd, ${imm}(${rs1})",
                (LHU_P GPR:$rd, GPRNoX0:$rs1, uimm8_lsb0:$imm, GPRNoX0:$rs1)>;
}
let Predicates = [HasVendorXnspload, IsRV64] in {
def : InstAlias<"lwu.nz $rd, ${imm}(${rs1})",
                (LWU_P GPR:$rd, GPRNoX0:$rs1, uimm9_lsb00:$imm, GPRNoX0:$rs1)>;
def : InstAlias<"ld.nz $rd, ${imm}(${rs1})",
                (LD_P GPR:$rd, GPRNoX0:$rs1, uimm10_lsb000:$imm, GPRNoX0:$rs1)>;
}

//===----------------------------------------------------------------------===//
// Selection.
//===----------------------------------------------------------------------===//

// llvm.riscv.ns.pred.load becomes one of these nodes in RISCVISelLowering.cpp
// (lowerNSPredLoadIntrinsic): (ptr, pred) -> XLen, with the loaded type as
// the memory VT. NS_PRED_LOAD sign-extends it, NS_PRED_LOADU zero-extends it.
def SDT_RISCVNSPredLoad : SDTypeProfile<1, 2, [SDTCisVT<0, XLenVT>,
                                               SDTCisVT<1, XLenVT>,
                                               SDTCisVT<2, XLenVT>]>;
def riscv_ns_pred_load : RVSDNode<"NS_PRED_LOAD", SDT_RISCVNSPredLoad,
                                  [SDNPHasChain, SDNPMayLoad, SDNPMemOperand]>;
def riscv_ns_pred_loadu : RVSDNode<"NS_PRED_LOADU", SDT_RISCVNSPredLoad,
                                   [SDNPHasChain, SDNPMayLoad, SDNPMemOperand]>;

// One of the nodes, with the given memory VT.
class NSPredLoadFrag<SDPatternOperator Op, string MemVT>
    : PatFrag<(ops node:$ptr, node:$pred), (Op node:$ptr, node:$pred), [{
  return cast<MemSDNode>(N)->getMemoryVT() == MVT::}] # MemVT # [{;
}]>;

def ns_pred_load_i8   : NSPredLoadFrag<riscv_ns_pred_load, "i8">;
def ns_pred_load_i16  : NSPredLoadFrag<riscv_ns_pred_load, "i16">;
def ns_pred_load_i32  : NSPredLoadFrag<riscv_ns_pred_load, "i32">;
def ns_pred_load_i64  : NSPredLoadFrag<riscv_ns_pred_load, "i64">;
def ns_pred_loadu_i8  : NSPredLoadFrag<riscv_ns_pred_loadu, "i8">;
def ns_pred_loadu_i16 : NSPredLoadFrag<riscv_ns_pred_loadu, "i16">;
def ns_pred_loadu_i32 : NSPredLoadFrag<riscv_ns_pred_loadu, "i32">;

// A constant offset that fits the width's scaled field is folded in; any other
// address is computed into the base register (offset 0). When the predicate
// is the base itself, the register allocator gives both the same register and
// the result prints as l*.nz.
multiclass NSPredLoadPat<PatFrag LoadOp, Instruction Inst, DAGOperand Off> {
  def : Pat<(XLenVT (LoadOp (XLenVT GPR:$rs1), (XLenVT GPRNoX0:$pred))),
            (Inst GPR:$rs1, 0, GPRNoX0:$pred)>;
  def : Pat<(XLenVT (LoadOp (add_like (XLenVT GPR:$rs1), Off:$off),
                            (XLenVT GPRNoX0:$pred))),
            (Inst GPR:$rs1, Off:$off, GPRNoX0:$pred)>;
}

let Predicates = [HasVendorXnspload] in {
defm : NSPredLoadPat<ns_pred_load_i8, LB_P, uimm7>;
defm : NSPredLoadPat<ns_pred_load_i16, LH_P, uimm8_lsb0>;
defm : NSPredLoadPat<ns_pred_load_i32, LW_P, uimm9_lsb00>;
defm : NSPredLoadPat<ns_pred_loadu_i8, LBU_P, uimm7>;
defm : NSPredLoadPat<ns_pred_loadu_i16, LHU_P, uimm8_lsb0>;
}
let Predicates = [HasVendorXnspload, IsRV64] in {
defm : NSPredLoadPat<ns_pred_load_i64, LD_P, uimm10_lsb000>;
defm : NSPredLoadPat<ns_pred_loadu_i32, LWU_P, uimm9_lsb00>;
}
