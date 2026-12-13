//===- RISCVPruneBranchRegSaves.cpp - Drop unused B-register saves --------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Runs after the register allocator that assigns B-registers, which runs after
// the prologue and epilogue are in place.
//
// RISCVFrameLowering::determineCalleeSaves cannot know how many callee-saved
// B-registers that allocator will need, so it saves as many as it might. This
// pass removes the BPUSH and BPOP of each one the allocator left unused. Their
// stack slots stay, as the frame is already laid out.
//
// That allocator cannot spill, as the frame is laid out. If it splits a live
// range instead, it joins the pieces with a COPY between B-registers, which no
// instruction can do. This pass reports that as an error naming the function,
// instead of leaving it to fail in the assembly printer.
//
//===----------------------------------------------------------------------===//

#include "RISCV.h"
#include "RISCVInstrInfo.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/Statistic.h"
#include "llvm/CodeGen/MachineFrameInfo.h"
#include "llvm/CodeGen/MachineFunctionPass.h"
#include "llvm/CodeGen/TargetSubtargetInfo.h"
#include "llvm/Support/ErrorHandling.h"

using namespace llvm;

#define DEBUG_TYPE "riscv-prune-branch-reg-saves"
#define PASS_NAME "RISC-V prune unused B-register saves"

STATISTIC(NumBRegSavesPruned,
          "Number of callee-saved B-registers saved but never assigned");

namespace {
class RISCVPruneBranchRegSaves : public MachineFunctionPass {
public:
  static char ID;
  RISCVPruneBranchRegSaves() : MachineFunctionPass(ID) {}

  bool runOnMachineFunction(MachineFunction &MF) override;

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.setPreservesCFG();
    MachineFunctionPass::getAnalysisUsage(AU);
  }

  StringRef getPassName() const override { return PASS_NAME; }
};
} // namespace

char RISCVPruneBranchRegSaves::ID = 0;

INITIALIZE_PASS(RISCVPruneBranchRegSaves, DEBUG_TYPE, PASS_NAME, false, false)

/// Whether \p MI is the prologue's save or an epilogue's restore of \p Reg.
static bool isSaveOrRestoreOf(const MachineInstr &MI, MCRegister Reg) {
  return ((MI.getOpcode() == RISCV::BPUSH &&
           MI.getFlag(MachineInstr::FrameSetup)) ||
          (MI.getOpcode() == RISCV::BPOP &&
           MI.getFlag(MachineInstr::FrameDestroy))) &&
         MI.getOperand(0).isReg() && MI.getOperand(0).getReg() == Reg;
}

/// Whether \p MO is the implicit use that
/// RISCVFrameLowering::restoreCalleeSavedRegisters puts on a return, to keep a
/// restored register live until the function leaves.
static bool isRestoreLivenessUse(const MachineOperand &MO) {
  const MachineInstr &MI = *MO.getParent();
  return MO.isImplicit() && MO.isUse() && MI.isTerminator();
}

bool RISCVPruneBranchRegSaves::runOnMachineFunction(MachineFunction &MF) {
  const TargetRegisterInfo *TRI = MF.getSubtarget().getRegisterInfo();

  for (const MachineBasicBlock &MBB : MF)
    for (const MachineInstr &MI : MBB)
      if (MI.isCopy() &&
          (RISCV::PBRRegClass.contains(MI.getOperand(0).getReg()) ||
           RISCV::PBRRegClass.contains(MI.getOperand(1).getReg()))) {
        std::string Msg;
        raw_string_ostream OS(Msg);
        OS << "function '" << MF.getName()
           << "': the B-register allocator split a live range, leaving a copy "
              "between B-registers ("
           << printReg(MI.getOperand(0).getReg(), TRI) << " = COPY "
           << printReg(MI.getOperand(1).getReg(), TRI)
           << "), which no instruction can do";
        reportFatalInternalError(Twine(Msg));
      }

  MachineFrameInfo &MFI = MF.getFrameInfo();
  if (!MFI.isCalleeSavedInfoValid())
    return false;

  std::vector<CalleeSavedInfo> CSI = MFI.getCalleeSavedInfo();
  SmallVector<MCRegister, 8> Unused;
  for (const CalleeSavedInfo &CS : CSI) {
    MCRegister Reg = CS.getReg();
    if (!RISCV::PBRRegClass.contains(Reg))
      continue;
    bool Used = llvm::any_of(MF, [&](const MachineBasicBlock &MBB) {
      return llvm::any_of(MBB, [&](const MachineInstr &MI) {
        if (isSaveOrRestoreOf(MI, Reg))
          return false;
        return llvm::any_of(MI.operands(), [&](const MachineOperand &MO) {
          return MO.isReg() && MO.getReg() == Reg && !isRestoreLivenessUse(MO);
        });
      });
    });
    if (!Used)
      Unused.push_back(Reg);
  }
  if (Unused.empty())
    return false;

  for (MachineBasicBlock &MBB : MF) {
    for (MachineInstr &MI : llvm::make_early_inc_range(MBB)) {
      for (MCRegister Reg : Unused) {
        if (isSaveOrRestoreOf(MI, Reg)) {
          MI.eraseFromParent();
          break;
        }
        for (unsigned I = MI.getNumOperands(); I-- > 0;) {
          const MachineOperand &MO = MI.getOperand(I);
          if (MO.isReg() && MO.getReg() == Reg && isRestoreLivenessUse(MO))
            MI.removeOperand(I);
        }
      }
    }
  }

  llvm::erase_if(CSI, [&](const CalleeSavedInfo &CS) {
    return llvm::is_contained(Unused, CS.getReg());
  });
  MFI.setCalleeSavedInfo(CSI);
  for (MachineBasicBlock &MBB : MF)
    for (MCRegister Reg : Unused)
      MBB.removeLiveIn(Reg);
  NumBRegSavesPruned += Unused.size();
  return true;
}

FunctionPass *llvm::createRISCVPruneBranchRegSavesPass() {
  return new RISCVPruneBranchRegSaves();
}
