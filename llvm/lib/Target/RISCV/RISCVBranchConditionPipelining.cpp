//===-- RISCVBranchConditionPipelining.cpp - Queue conditions ahead -------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Software-pipelines the branch conditions of loops for the Non-Spec
// decoupled branches.
//
// A PB branch takes its condition from a FIFO in its branch register: each
// bmovc_* appends a bit and each PB consumes one. When the condition is
// computed just before the branch, typically from a load, the front end
// reaches the PB before the bmovc_* has produced its bit, and has to wait or
// guess. This pass computes such a condition D iterations before the branch
// consumes it, so that its bit is normally queued by the time the PB is
// fetched:
//
//   preheader:                            preheader:
//     br header                             if (tc <= D) goto drain.ph
//   header:                    =>         swp.ph:
//     c = cond(i)                           init(q)
//     br c, then, latch                     push(q, cond(0)) ... push(q, cond(D-1))
//   ...                                   kernel (tc - D iterations):
//                                           push(q, cond(i + D))
//                                           br pop(q), then', latch'
//                                         drain.ph:
//                                           the original loop runs what remains
//
// cond(j) is a clone of the instructions the branch condition depends on,
// evaluated with every induction variable advanced to iteration j. The
// kernel stops D iterations early so that it never evaluates the condition
// of an iteration that does not exist, and the original loop finishes the
// last D iterations with its ordinary branches. It cannot instead consume
// the D conditions the kernel queued for it: a branch register is bound to
// the address of a single PB. Those conditions are discarded when init(q)
// resets the queue the next time the loop is entered.
//
// Conditions are evaluated early, so the transformation requires that:
//  - the branch executes exactly once per iteration, so that pushes and pops
//    pair up;
//  - the condition depends only on loop-invariant values, affine induction
//    variables and side-effect-free instructions, which dominate the branch
//    and so already execute in every iteration;
//  - no store in the loop can write what a load in the condition reads in
//    the iterations the load now moves across;
//  - the loop has a computable trip count (but see below) and no exit but
//    its latch, other than into undefined behavior.
//
// A loop without a computable trip count is also pipelined, unless
// -riscv-ns-disable-swp-speculative is given, if each instruction of its
// conditions is safe to execute on any operands (no loads, no division that
// could trap or be undefined). Its conditions are then also computed for
// iterations that never run, so there is no kernel copy, guard or drain loop:
// the loop is rewritten in place, its latch's condition can be pipelined too,
// and the conditions left queued when it exits are discarded by init the next
// time it is entered. The clones drop flags such as nsw, which an iteration
// that never runs could violate.
//
// A value shifted by a constant every iteration (x >>= c, x <<= c) is also
// computed ahead like an induction variable, by one shift of c times the
// distance, unless -riscv-ns-disable-swp-shift-recurrences is given.
//
// With the predicated loads of Xnspload (llvm.riscv.ns.pred.load), a loop
// without a trip count may also chase a pointer (p = p->next) and load
// through it in its conditions, unless -riscv-ns-disable-pred-loads is given.
// The chase is computed ahead by a run-ahead copy of the pointer, D steps
// ahead: D steps in the preheader, then one per iteration. D is
// -riscv-ns-swp-pred-load-distance (default 1), as a chase stays serial
// however far ahead it runs. At distance 1 the program's own step takes the
// run-ahead copy's value instead of loading it again. Every load of a
// condition computed ahead is predicated so that it is on only if its
// iteration runs, and then reads exactly what that iteration reads:
//  - in a loop that runs exactly while the chased pointer is non-null
//    (while (p->next) p = p->next), on the pointer it loads through, which
//    stays null once a load is off (ld.nz);
//  - otherwise on a validity bit, the and of the loop's continue conditions
//    of the iterations before it.
// Loops whose conditions load without a chase (scans) are left alone.
//
// A value flipped every iteration (x = !x, or x ^= m for an invariant m) is
// computed ahead like an induction variable, unless
// -riscv-ns-disable-swp-toggles is given, and a branch may test it directly.
// Such a value repeats every two iterations whether or not those iterations
// run, so a loop whose pipelined conditions read nothing else is also
// pipelined in place, even if it has a trip count. Its latch stays a counted
// exit.
//
// With -riscv-ns-swp-survey=<file>, the pass also appends to <file> every
// reason each loop, and each conditional branch in it, would not be
// pipelined, not only the first one it stops at, as if the features above
// were all on. The survey only reads the IR, so the output does not change.
// ns-docs/swp-survey.md describes the records.
//
// The queue operations are the llvm.riscv.ns.cond.* intrinsics. Instruction
// selection turns them into PseudoNSQ* instructions, which RISCVExpandPseudo
// assigns a branch register.
//
// The pass runs before HardwareLoops, which then turns the kernel and the
// remainder loop into hardware loops.
//
//===----------------------------------------------------------------------===//

#include "RISCV.h"
#include "RISCVNSLoopOptions.h"
#include "RISCVSubtarget.h"
#include "RISCVTargetMachine.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/Statistic.h"
#include "llvm/Analysis/AliasAnalysis.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/LoopIterator.h"
#include "llvm/Analysis/MemoryLocation.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/CodeGen/TargetPassConfig.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/IntrinsicsRISCV.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/IR/Verifier.h"
#include "llvm/InitializePasses.h"
#include "llvm/Support/CheckedArithmetic.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/ScalarEvolutionExpander.h"
#include "llvm/Transforms/Utils/ValueMapper.h"
#include <optional>
#include <set>
#include <string>

using namespace llvm;
using namespace llvm::PatternMatch;

#define DEBUG_TYPE "riscv-branch-condition-pipelining"
#define PASS_NAME "RISC-V branch condition pipelining"

static cl::opt<bool> DisableSoftwarePipelining(
    "riscv-ns-disable-software-pipelining", cl::Hidden, cl::init(false),
    cl::desc("Disable computing loop branch conditions iterations ahead"));

static cl::opt<unsigned> PipelineDistance(
    "riscv-ns-swp-distance", cl::Hidden, cl::init(16),
    cl::desc("Number of iterations ahead of its branch that a pipelined "
             "loop computes a condition"));

static cl::opt<unsigned> MaxSliceSize(
    "riscv-ns-swp-max-slice-size", cl::Hidden, cl::init(16),
    cl::desc("Maximum number of instructions computing a pipelined branch "
             "condition"));

static cl::opt<unsigned>
    MaxLoopSize("riscv-ns-swp-max-loop-size", cl::Hidden, cl::init(256),
                cl::desc("Maximum number of instructions in a loop the "
                         "pipeliner duplicates"));

static cl::opt<unsigned> MaxPrologueSize(
    "riscv-ns-swp-max-prologue-size", cl::Hidden, cl::init(512),
    cl::desc("Maximum number of instructions in a pipelined loop's "
             "prologue; a branch's distance is reduced to fit"));

static cl::opt<unsigned> MaxFunctionBranches(
    "riscv-ns-swp-max-function-branches", cl::Hidden, cl::init(32),
    cl::desc("Do not pipeline a loop if the function could then need more "
             "branch registers than this"));

static cl::opt<bool> DisableShiftRecurrences(
    "riscv-ns-disable-swp-shift-recurrences", cl::Hidden, cl::init(false),
    cl::desc("Do not compute ahead conditions on values shifted by a "
             "constant every iteration, such as x >>= 1"));

static cl::opt<bool> DisableToggles(
    "riscv-ns-disable-swp-toggles", cl::Hidden, cl::init(false),
    cl::desc("Do not compute ahead conditions on values flipped every "
             "iteration, such as x = !x (nor pipeline in place a counted "
             "loop whose conditions read nothing else)"));

static cl::opt<bool> DisableSpeculativePipelining(
    "riscv-ns-disable-swp-speculative", cl::Hidden, cl::init(false),
    cl::desc("Do not pipeline loops without a computable trip count, whose "
             "conditions would also be computed for iterations that never "
             "run"));

static cl::opt<bool> DisablePredLoads(
    "riscv-ns-disable-pred-loads", cl::Hidden, cl::init(false),
    cl::desc("Do not compute ahead, with predicated loads (Xnspload), the "
             "conditions of loops without a trip count that chase a pointer "
             "or load through one"));

// Each entry of a loop without a trip count computes this many conditions
// for iterations that may never run, so it is kept shorter than the distance
// of counted loops.
static cl::opt<unsigned> SpeculativePipelineDistance(
    "riscv-ns-swp-speculative-distance", cl::Hidden, cl::init(4),
    cl::desc("Number of iterations ahead of its branch that a loop pipelined "
             "without a trip count computes a condition"));

// A condition that needs predicated loads reads a chase, whose run-ahead copy
// is as serial as the chase itself: running it further ahead hides nothing
// more, and each entry's prologue gets longer. Measured on gem5: dijkstra's
// walk gains the same at distances 1 to 16, while lout's Child() loops (about
// 1.4 iterations per entry) lose more the longer the prologue.
static cl::opt<unsigned> PredLoadDistance(
    "riscv-ns-swp-pred-load-distance", cl::Hidden, cl::init(1),
    cl::desc("Number of iterations ahead of its branch that a loop without a "
             "trip count computes a condition that needs predicated loads (at "
             "most the speculative distance, at least 1)"));

// A debugging and measurement aid: every reason a loop or branch is not
// pipelined, not just the first one the pass stops at.
static cl::opt<std::string> SurveyFile(
    "riscv-ns-swp-survey", cl::Hidden, cl::init(""),
    cl::desc("Append to this file, for every loop and every conditional "
             "branch in it, all the reasons it would not be pipelined "
             "(analysis only: the generated code does not change)"));

STATISTIC(NumLoopsPipelined, "Number of loops whose conditions were pipelined");
STATISTIC(NumBranchesPipelined, "Number of branches given a condition queue");
STATISTIC(NumLoopsPipelinedSpeculatively,
          "Number of loops without a trip count whose conditions were "
          "pipelined");
STATISTIC(NumLoopsPipelinedWithPredLoads,
          "Number of loops whose conditions are computed ahead with "
          "predicated loads");
STATISTIC(NumToggleLoopsPipelined,
          "Number of loops with a trip count whose toggle conditions were "
          "pipelined in place");

/// The FIFO of a branch register holds RISCVNS::MaxQueueDepth conditions, and
/// a pipelined branch's holds its distance plus the one pushed before it is
/// popped.
static constexpr unsigned MaxDistance = RISCVNS::MaxSWPDistance;

namespace {

/// A header phi whose value in iteration I is Start + I * Step.
struct InductionVar {
  PHINode *Phi;
  Value *Start;
  /// Null for a shift recurrence or a toggle.
  const SCEV *Step;
  /// Step, materialized in the preheader.
  Value *StepV = nullptr;
  /// For a shift recurrence, whose value in iteration I is Start shifted by
  /// I * ShiftAmount: the shift (LShr, AShr or Shl) and its amount.
  Instruction::BinaryOps ShiftOp = Instruction::BinaryOpsEnd;
  unsigned ShiftAmount = 0;

  /// For a toggle, whose value in iteration I is Start for even I and
  /// Start ^ ToggleMask for odd I: the loop-invariant mask.
  Value *ToggleMask = nullptr;

  /// For a chase, a pointer whose value in iteration I + 1 is loaded from its
  /// value in iteration I plus ChaseOffset (p = p->next): that load. Its later
  /// values are computed by a run-ahead copy, with predicated loads.
  LoadInst *ChaseLoad = nullptr;
  int64_t ChaseOffset = 0;

  bool isShift() const { return ShiftOp != Instruction::BinaryOpsEnd; }
  bool isToggle() const { return ToggleMask != nullptr; }
  bool isChase() const { return ChaseLoad != nullptr; }
};

/// A branch whose condition the pipelined loop computes ahead of it.
struct PipelinedBranch {
  BranchInst *Br;
  /// The instructions of the loop the condition is computed by, operands
  /// before users. The condition is last.
  SmallVector<Instruction *, 8> Slice;
  /// Indices into LoopPlan::IVs of the induction variables the slice reads.
  SmallVector<unsigned, 2> IVs;
  /// How many iterations ahead of the branch the condition is computed.
  unsigned Distance = 0;
  unsigned Queue = 0;
};

struct LoopPlan {
  RISCVNS::SWPSettings Settings;
  bool Annotated = false;
  Loop *L;
  BasicBlock *Preheader;
  BasicBlock *Header;
  BasicBlock *Latch;
  /// The loop's blocks in reverse post-order.
  SmallVector<BasicBlock *, 8> Blocks;
  /// The trip count, as an XLen integer. Null if it is not computable.
  const SCEV *TripCount = nullptr;
  /// TripCount, materialized in the preheader. Null when Speculative.
  Value *TripCountV = nullptr;
  /// Whether the loop's conditions are computed for iterations that may
  /// never run: it has no computable trip count, or its conditions read only
  /// toggles. The loop is then pipelined in place, without a kernel copy, a
  /// guard or a drain loop, and every condition must be safe to compute for
  /// any iteration.
  bool Speculative = false;
  SmallVector<InductionVar, 4> IVs;
  SmallVector<PipelinedBranch, 2> Branches;

  /// How the loads of conditions computed ahead are made safe in a
  /// speculative loop: each becomes a predicated load (Xnspload) that is on
  /// only if its iteration runs. None: the conditions load nothing and chase
  /// nothing.
  enum class PredKind {
    None,
    /// The loop runs exactly while the chase PredChase is non-null, so each
    /// load is predicated on the pointer it loads through (l*.nz).
    NonNull,
    /// Each load is predicated on a validity bit: whether its iteration
    /// runs, the and of the latch's continue conditions of the iterations
    /// before it, which the latch's condition computed ahead provides.
    Valid,
  };
  PredKind Pred = PredKind::None;
  /// For NonNull: the index in IVs of the chase whose non-null value means
  /// its iteration runs.
  unsigned PredChase = 0;

  unsigned maxDistance() const {
    unsigned D = 0;
    for (const PipelinedBranch &PB : Branches)
      D = std::max(D, PB.Distance);
    return D;
  }
};

/// The integers from Lo to Hi.
struct Interval {
  int64_t Lo;
  int64_t Hi;
};

/// How the address of a memory access moves through a loop: in iteration t
/// it is Start plus between MinStep * t and MaxStep * t bytes.
struct AddressEvolution {
  const SCEV *Start;
  int64_t MinStep;
  int64_t MaxStep;
};

class RISCVBranchConditionPipelining : public FunctionPass {
public:
  static char ID;

  RISCVBranchConditionPipelining() : FunctionPass(ID) {}

  bool runOnFunction(Function &F) override;

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.addRequired<TargetPassConfig>();
    AU.addRequired<DominatorTreeWrapperPass>();
    AU.addRequired<LoopInfoWrapperPass>();
    AU.addRequired<ScalarEvolutionWrapperPass>();
    AU.addRequired<AAResultsWrapperPass>();
    AU.addRequired<OptimizationRemarkEmitterWrapperPass>();
  }

  StringRef getPassName() const override { return PASS_NAME; }

private:
  const DataLayout *DL = nullptr;
  DominatorTree *DT = nullptr;
  LoopInfo *LI = nullptr;
  ScalarEvolution *SE = nullptr;
  AAResults *AA = nullptr;
  OptimizationRemarkEmitter *ORE = nullptr;

  // Why canPipelineLoopBody or buildSlice said no, for the missed remarks
  std::string Why;
  bool reject(const Twine &W) {
    Why = W.str();
    return false;
  }
  void missedLoop(Loop *L, StringRef Name, const Twine &Msg) {
    ORE->emit([&]() {
      return OptimizationRemarkMissed(DEBUG_TYPE, Name, L->getStartLoc(),
                                      L->getHeader())
             << ("not pipelining branch conditions: " + Msg).str();
    });
  }
  void missedBranch(BranchInst *Br, StringRef Name, const Twine &Msg) {
    ORE->emit([&]() {
      return OptimizationRemarkMissed(DEBUG_TYPE, Name, Br->getDebugLoc(),
                                      Br->getParent())
             << ("not pipelining this branch's condition: " + Msg).str();
    });
  }
  IntegerType *XLenTy = nullptr;
  StringRef FailureReason;
  /// Whether conditions may be computed ahead with predicated loads: the
  /// subtarget has Xnspload and -riscv-ns-disable-pred-loads is not given.
  bool PredLoads = false;

  std::optional<LoopPlan> analyzeLoop(Loop *L, RISCVNS::SWPSettings Settings,
                                      bool Annotated);
  void missed(Loop *L, StringRef Name, StringRef Reason);
  bool canPipelineLoopBody(const LoopPlan &P);
  bool buildSlice(LoopPlan &P, PipelinedBranch &PB);
  std::optional<unsigned> findInductionVar(LoopPlan &P, PHINode *Phi,
                                           bool AllowChase = false);
  void planPredicatedLoads(LoopPlan &P);
  bool isNonNullExit(const LoopPlan &P, const InductionVar &IV);
  unsigned findSafeDistance(const LoopPlan &P, const PipelinedBranch &PB,
                            unsigned Distance);
  std::optional<AddressEvolution> getAddressEvolution(const LoopPlan &P,
                                                      Value *Ptr);
  std::optional<AddressEvolution> getTermEvolution(const LoopPlan &P,
                                                   const SCEV *Term);
  bool isLoadMovableAcross(const LoopPlan &P, const PipelinedBranch &PB,
                           LoadInst *Load, StoreInst *Store,
                           unsigned Distance);
  void materializeValues(LoopPlan &P);
  void transformLoop(LoopPlan &P);
  Value *cloneCondition(IRBuilder<> &B, const PipelinedBranch &PB,
                        ValueToValueMapTy &Map, const Twine &Suffix,
                        bool Speculative, bool Force,
                        LoopPlan::PredKind Pred = LoopPlan::PredKind::None,
                        Value *Valid = nullptr);
  Value *emitPredLoad(IRBuilder<> &B, LoadInst *Orig, Value *Ptr, Value *Pred,
                      const Twine &Name);
  Value *emitChaseStep(IRBuilder<> &B, const LoopPlan &P,
                       const InductionVar &IV, Value *Base, Value *Valid,
                       const Twine &Name);
  void transformLoopInPlace(LoopPlan &P);
  void emitPush(IRBuilder<> &B, unsigned Queue, Value *Cond);

  // The survey (-riscv-ns-swp-survey).
  void surveyFunction(Function &F,
                      const DenseMap<const Loop *, std::string> &Status,
                      const SmallPtrSetImpl<const BranchInst *> &Pipelined);
  void surveyLoop(Loop *L, unsigned FnBranches, StringRef Status,
                  const SmallPtrSetImpl<const BranchInst *> &Pipelined,
                  raw_ostream &OS);
  void surveyRecurrence(LoopPlan &P, PHINode *Phi, std::set<std::string> &Tags,
                        SmallVectorImpl<LoadInst *> &Loads);
  std::string surveyLoad(LoopPlan &P, LoadInst *Load);
  bool surveyAlwaysInBounds(const Loop &L, LoadInst *Load);
  DenseMap<const PHINode *, std::string> SurveyRecKind;
};

} // end anonymous namespace

char RISCVBranchConditionPipelining::ID = 0;

static std::string loopName(const Loop &L) {
  if (L.getHeader()->hasName())
    return L.getHeader()->getName().str();
  std::string Name;
  raw_string_ostream OS(Name);
  L.getHeader()->printAsOperand(OS, false);
  return Name;
}

/// Whether a block of \p L can reach \p To without going around the loop:
/// whether, in one iteration, something in \p From can run before \p To.
static bool reachesInIteration(const Loop &L, const BasicBlock *From,
                               const BasicBlock *To) {
  SmallPtrSet<const BasicBlock *, 16> Visited;
  SmallVector<const BasicBlock *, 16> WorkList(succ_begin(From),
                                               succ_end(From));
  while (!WorkList.empty()) {
    const BasicBlock *BB = WorkList.pop_back_val();
    if (BB == L.getHeader() || !L.contains(BB) || !Visited.insert(BB).second)
      continue;
    if (BB == To)
      return true;
    llvm::append_range(WorkList, successors(BB));
  }
  return false;
}

/// "a call to f at line 12", "'load' at line 12": what an instruction is, for
/// remarks.
static std::string describe(const Instruction &I) {
  std::string S;
  raw_string_ostream OS(S);
  if (auto *CB = dyn_cast<CallBase>(&I)) {
    if (const Function *F = CB->getCalledFunction())
      OS << "a call to " << F->getName();
    else
      OS << "an indirect call";
  } else {
    OS << "'" << I.getOpcodeName() << "'";
  }
  if (const DebugLoc &DL = I.getDebugLoc())
    OS << " at line " << DL.getLine();
  return S;
}

/// Whether \p I may be evaluated for a later iteration: it computes its
/// result from its operands alone (or, for a load, from memory the caller
/// checks), so it can run again elsewhere without changing the program.
static bool isClonableIntoCondition(const Instruction &I, bool Force) {
  // PHIs require a future recurrence (handled separately), and terminators,
  // EH pads and token results cannot be emitted as a straight-line condition.
  if (Force)
    return !I.isTerminator() && !I.isEHPad() && !I.getType()->isTokenTy();
  if (auto *Load = dyn_cast<LoadInst>(&I))
    return Load->isSimple();
  if (auto *II = dyn_cast<IntrinsicInst>(&I))
    return II->doesNotAccessMemory() && II->willReturn() &&
           !II->mayHaveSideEffects() && !II->isConvergent() &&
           !II->getType()->isTokenTy();
  // freeze is left out: a second freeze of poison need not agree with the
  // first, while the branch and the rest of the iteration must agree.
  return isa<BinaryOperator>(I) || isa<UnaryOperator>(I) || isa<CastInst>(I) ||
         isa<CmpInst>(I) || isa<SelectInst>(I) || isa<GetElementPtrInst>(I) ||
         isa<ExtractElementInst>(I) || isa<InsertElementInst>(I) ||
         isa<ShuffleVectorInst>(I) || isa<ExtractValueInst>(I) ||
         isa<InsertValueInst>(I);
}

bool RISCVBranchConditionPipelining::canPipelineLoopBody(const LoopPlan &P) {
  Why = "unknown";
  Loop *L = P.L;
  unsigned Size = 0;
  for (BasicBlock *BB : P.Blocks) {
    // The cloner does not remap exceptional entries or block addresses.
    if (BB->isEHPad() || BB->hasAddressTaken())
      return reject("a block is an exception handler or has its address taken");
    for (Instruction &I : *BB) {
      if (I.isDebugOrPseudoInst())
        continue;
      if (++Size > P.Settings.MaxLoopSize && !P.Settings.Force) {
        FailureReason = "loop size limit";
        LLVM_DEBUG(dbgs() << "  loop is too large to duplicate\n");
        return reject("the loop has more than " + Twine(P.Settings.MaxLoopSize) +
                      " instructions (-riscv-ns-swp-max-loop-size)");
      }
      // The kernel is a copy of the loop.
      if (I.getType()->isTokenTy())
        return reject("the loop contains " + describe(I) +
                      ", which cannot be duplicated");
      // The emitter only clones branch/switch CFGs. This is a construction
      // requirement even when force permits duplicated or reordered effects.
      if (I.isTerminator() && !isa<BranchInst>(I) && !isa<SwitchInst>(I))
        return reject("the loop contains " + describe(I));
      if (auto *II = dyn_cast<IntrinsicInst>(&I))
        if (II->getIntrinsicID() == Intrinsic::riscv_ns_cond_init ||
            II->getIntrinsicID() == Intrinsic::riscv_ns_cond_push ||
            II->getIntrinsicID() == Intrinsic::riscv_ns_cond_pop)
          return reject("the loop already uses a condition queue");
      if (P.Settings.Force)
        continue;
      if (isa<AllocaInst>(I))
        return reject("the loop contains " + describe(I) +
                      ", which cannot be duplicated");
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        // A call could write anything a condition reads, and a call to a
        // pure intrinsic is the only kind certain to stay a non-call.
        auto *II = dyn_cast<IntrinsicInst>(CB);
        if (!II || II->isConvergent() || II->cannotDuplicate())
          return reject("the loop contains " + describe(I) +
                        " (a call could write what a condition reads)");
        // A lifetime marker could let a stack slot be reused within an
        // iteration, under a load that now reads it earlier.
        if (II->isLifetimeStartOrEnd())
          return reject("the loop contains a lifetime marker (a local "
                        "variable's scope ends inside the loop)");
        if (isa<DbgInfoIntrinsic>(II) || II->isAssumeLikeIntrinsic())
          continue;
        if (!II->doesNotAccessMemory() || II->mayHaveSideEffects())
          return reject("the loop contains " + describe(I) +
                        ", which accesses memory");
        continue;
      }
      if (auto *Store = dyn_cast<StoreInst>(&I)) {
        if (!Store->isSimple())
          return reject("the loop contains a volatile or atomic store (" +
                        describe(I) + ")");
        continue;
      }
      if (auto *Load = dyn_cast<LoadInst>(&I)) {
        if (!Load->isSimple())
          return reject("the loop contains a volatile or atomic load (" +
                        describe(I) + ")");
        continue;
      }
      // Fences, atomics, va_arg...
      if (I.mayReadOrWriteMemory() || I.mayHaveSideEffects())
        return reject("the loop contains " + describe(I) +
                      ", which accesses memory or has side effects");
    }
  }

  // Each block must run at most once per iteration, or a branch could
  // consume more conditions than the iteration queued. The loop is
  // innermost, so a cycle avoiding the header would be irreducible: look for
  // an edge that goes backwards in reverse post-order.
  DenseMap<BasicBlock *, unsigned> Order;
  for (auto [Idx, BB] : enumerate(P.Blocks))
    Order[BB] = Idx;
  for (BasicBlock *BB : P.Blocks)
    for (BasicBlock *Succ : successors(BB))
      if (L->contains(Succ) && Succ != P.Header && Order[Succ] <= Order[BB])
        return reject("a block can run more than once per iteration "
                      "(irreducible control flow)");
  return true;
}

static std::optional<Interval> offsetFromPhi(const Loop &L, const PHINode *Phi,
                                             const Value *V, bool NoSignedWrap,
                                             const DataLayout &DL,
                                             unsigned Depth = 0);

std::optional<unsigned>
RISCVBranchConditionPipelining::findInductionVar(LoopPlan &P, PHINode *Phi,
                                                 bool AllowChase) {
  for (auto [Idx, IV] : enumerate(P.IVs))
    if (IV.Phi == Phi)
      return Idx;

  if (Phi->getParent() != P.Header)
    return std::nullopt;

  // p = p->next: the next value is loaded through the phi itself, at a
  // constant offset. A run-ahead copy computes it for later iterations with
  // predicated loads (see planPredicatedLoads), so this is only for loops
  // pipelined in place, and only with Xnspload.
  if (AllowChase && Phi->getType()->isPointerTy() &&
      Phi->getType()->getPointerAddressSpace() == 0 &&
      DL->getPointerSizeInBits(0) == XLenTy->getBitWidth() &&
      Phi->getNumIncomingValues() == 2) {
    auto *Next = dyn_cast<LoadInst>(Phi->getIncomingValueForBlock(P.Latch));
    std::optional<Interval> Offset;
    if (Next && Next->isSimple() && P.L->contains(Next) &&
        Next->getType() == Phi->getType())
      Offset = offsetFromPhi(*P.L, Phi, Next->getPointerOperand(),
                             /*NoSignedWrap=*/false, *DL);
    if (Offset && Offset->Lo == Offset->Hi) {
      InductionVar IV = {Phi, Phi->getIncomingValueForBlock(P.Preheader),
                         nullptr, nullptr};
      IV.ChaseLoad = Next;
      IV.ChaseOffset = Offset->Lo;
      P.IVs.push_back(IV);
      return P.IVs.size() - 1;
    }
  }

  // x = x ^ m, the same m every iteration: two iterations on, x is what it
  // is now. An i1 toggle is also an affine recurrence of step 1, so this
  // comes first.
  Value *Mask;
  if (Phi->getType()->isIntegerTy() &&
      Phi->getNumIncomingValues() == 2 &&
      match(Phi->getIncomingValueForBlock(P.Latch),
            m_c_Xor(m_Specific(Phi), m_Value(Mask))) &&
      P.L->isLoopInvariant(Mask)) {
    // In particular, do not let a forced i1 toggle take the affine fallback:
    // force cannot turn on the toggle feature when it was explicitly disabled.
    if (!P.Settings.Toggles && P.Settings.Force)
      return std::nullopt;
    if (P.Settings.Toggles) {
      InductionVar IV = {Phi, Phi->getIncomingValueForBlock(P.Preheader), nullptr,
                         nullptr};
      IV.ToggleMask = Mask;
      P.IVs.push_back(IV);
      return P.IVs.size() - 1;
    }
  }

  if (!SE->isSCEVable(Phi->getType()))
    return std::nullopt;
  auto *AR = dyn_cast<SCEVAddRecExpr>(SE->getSCEV(Phi));
  if (!AR || AR->getLoop() != P.L || !AR->isAffine()) {
    // x = x >> c (or x << c), the same constant every iteration: in iteration
    // I it is x shifted by I * c, so it can be advanced like an affine one.
    using namespace PatternMatch;
    Value *Next = Phi->getNumIncomingValues() == 2
                      ? Phi->getIncomingValueForBlock(P.Latch)
                      : nullptr;
    auto *Shift = dyn_cast_or_null<BinaryOperator>(Next);
    const APInt *C;
    unsigned Width = Phi->getType()->getScalarSizeInBits();
    if (!P.Settings.ShiftRecurrences || !Phi->getType()->isIntegerTy() ||
        !Shift || !P.L->contains(Shift) ||
        (Shift->getOpcode() != Instruction::LShr &&
         Shift->getOpcode() != Instruction::AShr &&
         Shift->getOpcode() != Instruction::Shl) ||
        Shift->getOperand(0) != Phi ||
        !match(Shift->getOperand(1), m_APInt(C)) || C->isZero() ||
        C->uge(Width))
      return std::nullopt;
    InductionVar IV = {Phi, Phi->getIncomingValueForBlock(P.Preheader),
                       nullptr, nullptr};
    IV.ShiftOp = Shift->getOpcode();
    IV.ShiftAmount = C->getZExtValue();
    P.IVs.push_back(IV);
    return P.IVs.size() - 1;
  }
  const SCEV *Step = AR->getStepRecurrence(*SE);
  SCEVExpander Expander(*SE, *DL, "swp");
  if (!isa<SCEVConstant>(Step) &&
      !(P.Settings.Force
            ? SE->dominates(Step, P.Preheader)
            : Expander.isSafeToExpandAt(Step, P.Preheader->getTerminator())))
    return std::nullopt;

  P.IVs.push_back(
      {Phi, Phi->getIncomingValueForBlock(P.Preheader), Step, nullptr});
  return P.IVs.size() - 1;
}

bool RISCVBranchConditionPipelining::buildSlice(LoopPlan &P,
                                                PipelinedBranch &PB) {
  Why = "unknown";
  Loop *L = P.L;
  SmallPtrSet<Instruction *, 16> InSlice;
  SmallVector<Instruction *, 16> WorkList;
  SmallSetVector<unsigned, 2> IVs;

  auto Visit = [&](Value *V) {
    auto *I = dyn_cast<Instruction>(V);
    if (!I || !L->contains(I))
      return true;
    if (auto *Phi = dyn_cast<PHINode>(I)) {
      // Any other phi carries a value that the slice cannot recompute.
      std::optional<unsigned> IV =
          findInductionVar(P, Phi, /*AllowChase=*/P.Speculative && PredLoads &&
                                       !P.Settings.Force);
      if (!IV) {
        FailureReason = "cannot construct future recurrence values with the "
                        "enabled features";
        return reject("it depends on a value carried from the previous "
                      "iteration (" +
                      Phi->getName() + ") that is not an induction variable");
      }
      IVs.insert(*IV);
      return true;
    }
    if (!isClonableIntoCondition(*I, P.Settings.Force)) {
      FailureReason = "condition contains an operation that cannot be cloned";
      return reject("it depends on " + describe(*I) +
                    ", which cannot be computed again for a later iteration");
    }
    // Without a trip count, conditions are also computed for iterations that
    // never run, so each instruction must be safe to execute on any operands.
    // No load is: its address may not be valid in such an iteration. With
    // Xnspload, a load may still become a predicated load, if
    // planPredicatedLoads finds a predicate that is on only in iterations
    // that run.
    if (P.Speculative && !P.Settings.Force &&
        !(PredLoads && isa<LoadInst>(I)) &&
        (isa<LoadInst>(I) || !isSafeToSpeculativelyExecute(I))) {
      FailureReason = "condition is not safe to speculate";
      return reject("it needs " + describe(*I) +
                    ", and without a trip count conditions are also computed "
                    "for iterations that never run");
    }
    if (InSlice.insert(I).second)
      WorkList.push_back(I);
    return true;
  };

  if (!Visit(PB.Br->getCondition()))
    return false;
  while (!WorkList.empty()) {
    Instruction *I = WorkList.pop_back_val();
    for (Value *Op : I->operands())
      if (!Visit(Op))
        return false;
  }

  if (InSlice.size() > P.Settings.MaxSliceSize && !P.Settings.Force) {
    FailureReason = "condition slice size limit";
    return reject("it needs " + Twine(InSlice.size()) +
                  " instructions, more than " + Twine(P.Settings.MaxSliceSize) +
                  " (-riscv-ns-swp-max-slice-size)");
  }
  // An invariant condition gains nothing from being queued early, and a
  // condition that is itself a header phi is only handled if it is a toggle.
  if (!P.Settings.Force && InSlice.empty() &&
      (IVs.empty() || !P.IVs[IVs[0]].isToggle()))
    return reject("the condition is loop-invariant or itself a value carried "
                  "between iterations");

  // Everything in the slice dominates the branch, so program order puts
  // every operand before its users.
  for (BasicBlock *BB : P.Blocks)
    for (Instruction &I : *BB)
      if (InSlice.contains(&I))
        PB.Slice.push_back(&I);
  assert(PB.Slice.empty() || PB.Slice.back() == PB.Br->getCondition());
  PB.IVs.assign(IVs.begin(), IVs.end());
  return true;
}

/// Accesses at most this far apart, or with a step this large, are not
/// worth the trouble of checking exactly.
static constexpr int64_t MaxCheckedOffset = int64_t(1) << 40;

static bool isTooFar(std::optional<int64_t> V) {
  return !V || *V > MaxCheckedOffset || *V < -MaxCheckedOffset;
}

/// How many definitions offsetFromPhi follows back from a value.
static constexpr unsigned MaxOffsetDepth = 8;

/// Returns bounds on how much \p V exceeds the header phi \p Phi of \p L in
/// the iteration that computes V, if every path through the iteration
/// computes V by adding constants to Phi. With \p NoSignedWrap, each addition
/// must be nsw, so that the bounds also hold between the sign extensions of V
/// and Phi.
static std::optional<Interval> offsetFromPhi(const Loop &L, const PHINode *Phi,
                                             const Value *V, bool NoSignedWrap,
                                             const DataLayout &DL,
                                             unsigned Depth) {
  if (V == Phi)
    return Interval{0, 0};
  auto *I = dyn_cast<Instruction>(V);
  if (!I || !L.contains(I) || Depth == MaxOffsetDepth)
    return std::nullopt;

  // A phi or select picks one of several values computed earlier in the
  // iteration. A phi in the header would pick one from the previous
  // iteration.
  SmallVector<const Value *, 4> Choices;
  if (auto *PN = dyn_cast<PHINode>(I)) {
    if (PN->getParent() == L.getHeader())
      return std::nullopt;
    append_range(Choices, PN->incoming_values());
  } else if (auto *Sel = dyn_cast<SelectInst>(I)) {
    Choices = {Sel->getTrueValue(), Sel->getFalseValue()};
  }
  if (!Choices.empty()) {
    std::optional<Interval> R;
    for (const Value *Choice : Choices) {
      std::optional<Interval> CR =
          offsetFromPhi(L, Phi, Choice, NoSignedWrap, DL, Depth + 1);
      if (!CR)
        return std::nullopt;
      if (R)
        R = Interval{std::min(R->Lo, CR->Lo), std::max(R->Hi, CR->Hi)};
      else
        R = CR;
    }
    return R;
  }

  const Value *Base = nullptr;
  std::optional<int64_t> Addend;
  const APInt *C;
  if (auto *GEP = dyn_cast<GetElementPtrInst>(I)) {
    APInt Offset(DL.getIndexTypeSizeInBits(GEP->getType()), 0);
    if (!GEP->accumulateConstantOffset(DL, Offset))
      return std::nullopt;
    Base = GEP->getPointerOperand();
    Addend = Offset.trySExtValue();
  } else if (match(I, m_c_Add(m_Value(Base), m_APInt(C))) &&
             (!NoSignedWrap || I->hasNoSignedWrap())) {
    Addend = C->trySExtValue();
  }
  if (isTooFar(Addend))
    return std::nullopt;
  std::optional<Interval> R =
      offsetFromPhi(L, Phi, Base, NoSignedWrap, DL, Depth + 1);
  if (!R)
    return std::nullopt;
  return Interval{R->Lo + *Addend, R->Hi + *Addend};
}

std::optional<AddressEvolution>
RISCVBranchConditionPipelining::getTermEvolution(const LoopPlan &P,
                                                 const SCEV *Term) {
  if (SE->isLoopInvariant(Term, P.L))
    return AddressEvolution{Term, 0, 0};

  if (auto *AR = dyn_cast<SCEVAddRecExpr>(Term)) {
    auto *Step = AR->getLoop() == P.L && AR->isAffine()
                     ? dyn_cast<SCEVConstant>(AR->getStepRecurrence(*SE))
                     : nullptr;
    std::optional<int64_t> V =
        Step ? Step->getAPInt().trySExtValue() : std::nullopt;
    if (isTooFar(V))
      return std::nullopt;
    return AddressEvolution{AR->getStart(), *V, *V};
  }

  // Otherwise the term must be Scale * K or Scale * sext(K), where K is a
  // header phi that each iteration changes by an amount within known bounds,
  // such as a counter that only some iterations increment.
  int64_t Scale = 1;
  const SCEV *X = Term;
  if (auto *Mul = dyn_cast<SCEVMulExpr>(X); Mul && Mul->getNumOperands() == 2) {
    auto *C = dyn_cast<SCEVConstant>(Mul->getOperand(0));
    std::optional<int64_t> V = C ? C->getAPInt().trySExtValue() : std::nullopt;
    if (isTooFar(V))
      return std::nullopt;
    Scale = *V;
    X = Mul->getOperand(1);
  }
  // The bounds survive sign extension only if K never wraps. Unextended, K
  // is as wide as the address, which wraps along with it.
  auto *Ext = dyn_cast<SCEVSignExtendExpr>(X);
  if (Ext)
    X = Ext->getOperand();
  auto *U = dyn_cast<SCEVUnknown>(X);
  auto *Phi = U ? dyn_cast<PHINode>(U->getValue()) : nullptr;
  if (!Phi || Phi->getParent() != P.Header)
    return std::nullopt;
  std::optional<Interval> Change =
      offsetFromPhi(*P.L, Phi, Phi->getIncomingValueForBlock(P.Latch),
                    /*NoSignedWrap=*/Ext != nullptr, *DL);
  if (!Change)
    return std::nullopt;
  std::optional<int64_t> MinStep = checkedMul(Scale, Change->Lo);
  std::optional<int64_t> MaxStep = checkedMul(Scale, Change->Hi);
  if (isTooFar(MinStep) || isTooFar(MaxStep))
    return std::nullopt;
  if (Scale < 0)
    std::swap(MinStep, MaxStep);
  // In iteration 0, K holds its value from the preheader.
  ValueToSCEVMapTy Initial;
  Initial[Phi] = SE->getSCEV(Phi->getIncomingValueForBlock(P.Preheader));
  return AddressEvolution{SCEVParameterRewriter::rewrite(Term, *SE, Initial),
                          *MinStep, *MaxStep};
}

std::optional<AddressEvolution>
RISCVBranchConditionPipelining::getAddressEvolution(const LoopPlan &P,
                                                    Value *Ptr) {
  // Each term of a sum moves on its own.
  const SCEV *S = SE->getSCEV(Ptr);
  ArrayRef<const SCEV *> Terms = S;
  if (auto *Add = dyn_cast<SCEVAddExpr>(S))
    Terms = Add->operands();
  SmallVector<const SCEV *, 4> Starts;
  int64_t MinStep = 0, MaxStep = 0;
  for (const SCEV *Term : Terms) {
    std::optional<AddressEvolution> TermEv = getTermEvolution(P, Term);
    if (!TermEv)
      return std::nullopt;
    Starts.push_back(TermEv->Start);
    MinStep += TermEv->MinStep;
    MaxStep += TermEv->MaxStep;
  }
  if (isTooFar(MinStep) || isTooFar(MaxStep))
    return std::nullopt;
  return AddressEvolution{SE->getAddExpr(Starts), MinStep, MaxStep};
}

bool RISCVBranchConditionPipelining::isLoadMovableAcross(
    const LoopPlan &P, const PipelinedBranch &PB, LoadInst *Load,
    StoreInst *Store, unsigned Distance) {
  // Scoped noalias metadata only speaks about one iteration, while TBAA
  // holds across all of them.
  auto TBAAOnly = [](const Instruction *I) {
    AAMDNodes Tags = I->getAAMetadata();
    Tags.Scope = nullptr;
    Tags.NoAlias = nullptr;
    return Tags;
  };
  if (AA->isNoAlias(
          MemoryLocation::getBeforeOrAfter(Load->getPointerOperand(),
                                           TBAAOnly(Load)),
          MemoryLocation::getBeforeOrAfter(Store->getPointerOperand(),
                                           TBAAOnly(Store))))
    return true;

  // Otherwise both addresses must move predictably from a known distance
  // apart. The load's advances by the same amount every iteration, while the
  // store's may advance by another amount, or by one that varies within
  // bounds.
  std::optional<AddressEvolution> LoadEv =
      getAddressEvolution(P, Load->getPointerOperand());
  std::optional<AddressEvolution> StoreEv =
      getAddressEvolution(P, Store->getPointerOperand());
  if (!LoadEv || !StoreEv || LoadEv->MinStep != LoadEv->MaxStep)
    return false;
  auto *Start =
      dyn_cast<SCEVConstant>(SE->getMinusSCEV(LoadEv->Start, StoreEv->Start));
  if (!Start)
    return false;
  TypeSize LoadSize = DL->getTypeStoreSize(Load->getType());
  TypeSize StoreSize = DL->getTypeStoreSize(Store->getValueOperand()->getType());
  if (LoadSize.isScalable() || StoreSize.isScalable())
    return false;
  int64_t Step = LoadEv->MinStep;
  std::optional<int64_t> Offset = Start->getAPInt().trySExtValue();
  if (isTooFar(Offset))
    return false;

  // From iteration 0 to the store's iteration t, the load's address gains
  // between (Step - MaxStep) * t and (Step - MinStep) * t bytes on the
  // store's. Unless the two always advance alike, that needs a bound on t.
  int64_t MinGain = 0, MaxGain = 0;
  if (StoreEv->MinStep != Step || StoreEv->MaxStep != Step) {
    auto *MaxBTC =
        dyn_cast<SCEVConstant>(SE->getConstantMaxBackedgeTakenCount(P.L));
    if (!MaxBTC || MaxBTC->getAPInt().getActiveBits() >= 64)
      return false;
    int64_t MaxT = MaxBTC->getAPInt().getZExtValue();
    std::optional<int64_t> Lo = checkedMul(Step - StoreEv->MaxStep, MaxT);
    std::optional<int64_t> Hi = checkedMul(Step - StoreEv->MinStep, MaxT);
    if (!Lo || !Hi)
      return false;
    MinGain = std::min<int64_t>(*Lo, 0);
    MaxGain = std::max<int64_t>(*Hi, 0);
  }

  // The load of iteration J now runs at the end of the branch's block in
  // iteration J - Distance, so it moves across the store of iteration
  // J - T for each T in [0, Distance]: always if 0 < T < Distance; for
  // T = 0 if the store can run before the load; and for T = Distance if the
  // store can run after the branch's block.
  BasicBlock *BrBB = PB.Br->getParent();
  BasicBlock *LoadBB = Load->getParent();
  BasicBlock *StoreBB = Store->getParent();
  bool StorePrecedesLoad = StoreBB == LoadBB
                               ? Store->comesBefore(Load)
                               : reachesInIteration(*P.L, StoreBB, LoadBB);
  bool StoreFollowsBranch =
      StoreBB != BrBB && reachesInIteration(*P.L, BrBB, StoreBB);
  for (unsigned T = 0; T <= Distance; ++T) {
    if ((T == 0 && !StorePrecedesLoad) ||
        (T == Distance && !StoreFollowsBranch))
      continue;
    // The load's address less the store's, computed without wrapping, lies
    // in [Lo, Hi]. As long as that range fits in 64 bits, the accesses can
    // only overlap if the difference is in (-LoadSize, StoreSize).
    int64_t Delta = *Offset + Step * int64_t(T);
    std::optional<int64_t> Lo = checkedAdd(Delta, MinGain);
    std::optional<int64_t> Hi = checkedAdd(Delta, MaxGain);
    if (!Lo || !Hi ||
        (*Lo < int64_t(StoreSize.getFixedValue()) &&
         *Hi > -int64_t(LoadSize.getFixedValue())))
      return false;
  }
  return true;
}

/// Returns the largest distance up to \p Distance at which every load of the
/// condition can move ahead of the stores of the iterations it skips, or 0.
unsigned RISCVBranchConditionPipelining::findSafeDistance(
    const LoopPlan &P, const PipelinedBranch &PB, unsigned Distance) {
  if (P.Settings.Force)
    return Distance;
  SmallVector<LoadInst *, 4> Loads;
  for (Instruction *I : PB.Slice)
    if (auto *Load = dyn_cast<LoadInst>(I))
      Loads.push_back(Load);
  // A chase's run-ahead copy also loads ahead, through its next pointers.
  for (unsigned Idx : PB.IVs)
    if (P.IVs[Idx].isChase() && !is_contained(Loads, P.IVs[Idx].ChaseLoad))
      Loads.push_back(P.IVs[Idx].ChaseLoad);
  if (Loads.empty())
    return Distance;

  SmallVector<StoreInst *, 8> Stores;
  for (BasicBlock *BB : P.Blocks)
    for (Instruction &I : *BB)
      if (auto *Store = dyn_cast<StoreInst>(&I))
        Stores.push_back(Store);

  for (; Distance > 0; --Distance) {
    bool Safe = all_of(Loads, [&](LoadInst *Load) {
      return all_of(Stores, [&](StoreInst *Store) {
        return isLoadMovableAcross(P, PB, Load, Store, Distance);
      });
    });
    if (Safe)
      break;
  }
  return Distance;
}

/// Whether \p P runs exactly while the chase \p IV loads a non-null pointer:
/// its latch, its only exit, continues if and only if the chase load of the
/// iteration gave a non-null pointer. Then, as iteration 0 always runs, the
/// chase's value in iteration J > 0 is non-null only if iteration J runs.
bool RISCVBranchConditionPipelining::isNonNullExit(const LoopPlan &P,
                                                   const InductionVar &IV) {
  auto *Br = cast<BranchInst>(P.Latch->getTerminator());
  CmpPredicate Pred;
  if (!match(Br->getCondition(),
             m_c_ICmp(Pred, m_Specific(IV.ChaseLoad), m_Zero())) ||
      !ICmpInst::isEquality(Pred))
    return false;
  bool ContinuesOnTrue = Br->getSuccessor(0) == P.Header;
  return (Pred == ICmpInst::ICMP_NE) == ContinuesOnTrue;
}

/// Decides how a speculative loop computes ahead the conditions that load or
/// chase a pointer: every such load becomes a predicated load (Xnspload)
/// that is on only if its iteration runs, and then reads what that iteration
/// reads. Drops, with a remark, the branches it cannot make safe this way.
///  - NonNull: in a loop that runs exactly while a chase is non-null, a load
///    is on in iteration J if the pointer it loads through is non-null there:
///    the chase, which is then iteration J's, or the result of another load
///    of the same condition, which an off load would have left null.
///  - Valid: otherwise each load is predicated on iteration J's validity bit,
///    v(0) = 1 and v(J+1) = v(J) & (the latch continues in iteration J). That
///    needs the latch's condition computed ahead too, by its own pipelined
///    branch. Only loops that chase a pointer are pipelined this way: in a
///    loop that scans memory, the bit would chain loads that are independent
///    today (those need their own design).
void RISCVBranchConditionPipelining::planPredicatedLoads(LoopPlan &P) {
  if (!P.Speculative || P.Settings.Force)
    return;
  auto IsChase = [&](unsigned Idx) { return P.IVs[Idx].isChase(); };
  auto NeedsPred = [&](const PipelinedBranch &PB) {
    return any_of(PB.IVs, IsChase) ||
           any_of(PB.Slice, [](Instruction *I) { return isa<LoadInst>(I); });
  };
  if (none_of(P.Branches, NeedsPred))
    return;

  // The types llvm.riscv.ns.pred.load returns.
  auto IsSupported = [&](Type *Ty) {
    if (Ty->isPointerTy())
      return Ty->getPointerAddressSpace() == 0 &&
             DL->getPointerSizeInBits(0) == XLenTy->getBitWidth();
    return Ty->isIntegerTy(8) || Ty->isIntegerTy(16) || Ty->isIntegerTy(32) ||
           Ty == XLenTy;
  };
  auto UnsupportedLoad = [&](const PipelinedBranch &PB) -> LoadInst * {
    for (Instruction *I : PB.Slice)
      if (auto *Load = dyn_cast<LoadInst>(I);
          Load && !IsSupported(Load->getType()))
        return Load;
    return nullptr;
  };

  std::optional<unsigned> Exit;
  for (auto [Idx, IV] : enumerate(P.IVs))
    if (IV.isChase() && isNonNullExit(P, IV))
      Exit = Idx;
  PipelinedBranch *LatchPB = nullptr;
  for (PipelinedBranch &PB : P.Branches)
    if (PB.Br == P.Latch->getTerminator())
      LatchPB = &PB;
  LoopPlan::PredKind Kind = LoopPlan::PredKind::None;
  if (Exit)
    Kind = LoopPlan::PredKind::NonNull;
  else if (LatchPB && any_of(LatchPB->IVs, IsChase) &&
           !UnsupportedLoad(*LatchPB))
    Kind = LoopPlan::PredKind::Valid;

  SmallVector<PipelinedBranch, 2> Kept;
  unsigned ChaseDistance =
      std::clamp<unsigned>(PredLoadDistance, 1, MaxDistance);
  for (PipelinedBranch &PB : P.Branches) {
    if (!NeedsPred(PB)) {
      Kept.push_back(std::move(PB));
      continue;
    }
    std::string Problem;
    if (Kind == LoopPlan::PredKind::None)
      Problem =
          none_of(P.IVs, [](const InductionVar &IV) { return IV.isChase(); })
              ? "it loads memory, but the loop chases no pointer (loops "
                "that scan memory are not pipelined yet)"
              : "the loop does not run exactly while its chased pointer "
                "is non-null, and its latch's condition, which a "
                "validity bit needs, cannot be computed ahead";
    else if (LoadInst *Load = UnsupportedLoad(PB))
      Problem = "it loads a type predicated loads do not support (" +
                describe(*Load) + ")";
    else if (Kind == LoopPlan::PredKind::NonNull) {
      if (any_of(PB.IVs,
                 [&](unsigned Idx) { return IsChase(Idx) && Idx != *Exit; }))
        Problem = "it chases a second pointer";
      SmallPtrSet<const Value *, 8> Roots = {P.IVs[*Exit].Phi};
      for (Instruction *I : PB.Slice) {
        auto *Load = dyn_cast<LoadInst>(I);
        if (!Problem.empty() || !Load)
          continue;
        APInt Offset(DL->getIndexTypeSizeInBits(Load->getPointerOperandType()),
                     0);
        const Value *Root =
            Load->getPointerOperand()->stripAndAccumulateConstantOffsets(
                *DL, Offset, /*AllowNonInbounds=*/true);
        if (!Roots.contains(Root))
          Problem = "it loads through a pointer other than the chased one (" +
                    describe(*Load) + ")";
        else if (Load->getType()->isPointerTy())
          Roots.insert(Load);
      }
    }
    if (!Problem.empty()) {
      missedBranch(PB.Br, "PredLoadsUnsafe",
                   "its condition cannot be computed ahead with predicated "
                   "loads: " +
                       Problem);
      continue;
    }
    ChaseDistance = std::min(ChaseDistance, PB.Distance);
    Kept.push_back(std::move(PB));
  }
  P.Branches = std::move(Kept);
  if (none_of(P.Branches, NeedsPred))
    return;

  // One run-ahead copy per chase (and one validity bit): every branch that
  // needs them computes its condition the same distance ahead, at most
  // -riscv-ns-swp-pred-load-distance.
  P.Pred = Kind;
  if (Exit)
    P.PredChase = *Exit;
  for (PipelinedBranch &PB : P.Branches)
    if (NeedsPred(PB))
      PB.Distance = ChaseDistance;
  ORE->emit([&]() {
    OptimizationRemarkAnalysis R(DEBUG_TYPE, "PredicatedLoads",
                                 P.L->getStartLoc(), P.Header);
    R << "loop " << ore::NV("Loop", loopName(*P.L))
      << ": computing ahead with predicated loads the conditions that load or "
         "chase pointers, ";
    if (Kind == LoopPlan::PredKind::NonNull)
      R << "each on the pointer it loads through (l*.nz; the loop runs while "
        << ore::NV("Chase", P.IVs[*Exit].Phi->getName()) << " is non-null), ";
    else
      R << "each on a validity bit carried from the latch's condition, ";
    R << ore::NV("Distance", ChaseDistance) << " iterations ahead";
    return R;
  });
}

/// Whether every way out of \p L but its latch is undefined behavior, such as
/// the default of a switch that covers every value: if taken, it would leave
/// conditions evaluated for iterations that never run. The kernel shares
/// those exits, so they must also have no phis to update.
static bool exitsOnlyAtLatch(const Loop &L, bool Force) {
  SmallVector<BasicBlock *, 4> Exiting;
  L.getExitingBlocks(Exiting);
  for (BasicBlock *BB : Exiting) {
    if (BB == L.getLoopLatch())
      continue;
    for (BasicBlock *Succ : successors(BB))
      if (!L.contains(Succ) &&
          (!Succ->phis().empty() ||
           (!Force &&
            !isa<UnreachableInst>(Succ->getFirstNonPHIOrDbgOrLifetime()))))
        return false;
  }
  return true;
}

std::optional<LoopPlan> RISCVBranchConditionPipelining::analyzeLoop(
    Loop *L, RISCVNS::SWPSettings Settings, bool Annotated) {
  LLVM_DEBUG(dbgs() << "Loop " << L->getHeader()->getName() << ":\n");

  LoopPlan P;
  P.Settings = Settings;
  P.Annotated = Annotated;
  FailureReason = "unsupported loop shape: requires an innermost simplified "
                  "loop with a latch exit and mappable exit values";
  P.L = L;
  P.Preheader = L->getLoopPreheader();
  P.Header = L->getHeader();
  P.Latch = L->getLoopLatch();
  if (!L->isInnermost() || !L->isLoopSimplifyForm() || !P.Latch ||
      !L->isLoopExiting(P.Latch) || !exitsOnlyAtLatch(*L, Settings.Force) ||
      (Settings.Force && !exitsOnlyAtLatch(*L, false) &&
       !L->isLCSSAForm(*DT))) {
    LLVM_DEBUG(dbgs() << "  not an innermost loop exiting at its latch\n");
    if (!L->isInnermost())
      missedLoop(L, "NotInnermost", "the loop contains another loop");
    else if (!L->isLoopSimplifyForm() || !P.Latch)
      missedLoop(L, "NotSimplified",
                 "the loop has no preheader or no single latch");
    else
      missedLoop(L, "EarlyExit",
                 "the loop can exit other than at its latch (a break, a "
                 "return, or a call that does not return)");
    return std::nullopt;
  }
  auto *LatchBr = dyn_cast<BranchInst>(P.Latch->getTerminator());
  if (!LatchBr || !LatchBr->isConditional() ||
      !isa<BranchInst>(P.Preheader->getTerminator())) {
    missedLoop(L, "NotPlainBranches",
               "the latch or the preheader does not end in a plain branch");
    return std::nullopt;
  }

  LoopBlocksRPO RPOT(L);
  RPOT.perform(LI);
  P.Blocks.assign(RPOT.begin(), RPOT.end());
  FailureReason = "loop body cannot be cloned with valid control flow and "
                  "queue push/pop structure";
  if (!canPipelineLoopBody(P)) {
    LLVM_DEBUG(dbgs() << "  loop body cannot be pipelined\n");
    missedLoop(L, "BodyNotPipelinable", Why);
    return std::nullopt;
  }

  const SCEV *BTC = SE->getExitCount(L, P.Latch);
  if (isa<SCEVCouldNotCompute>(BTC) || !BTC->getType()->isIntegerTy() ||
      BTC->getType()->getIntegerBitWidth() > XLenTy->getBitWidth()) {
    if (!P.Settings.Speculative) {
      FailureReason = "trip count is not computable and speculative pipelining "
                      "is disabled";
      LLVM_DEBUG(dbgs() << "  trip count is not computable\n");
      missedLoop(L, "NoTripCount",
                 "the trip count cannot be computed, and speculative "
                 "pipelining is disabled for this loop "
                 "(-riscv-ns-disable-swp-speculative or its metadata)");
      return std::nullopt;
    }
    // Without a trip count, the loop is pipelined in place: its conditions
    // are computed until it exits, also for iterations that never run.
    LLVM_DEBUG(dbgs() << "  trip count is not computable, pipelining "
                         "speculatively\n");
    P.Speculative = true;
  } else {
    // tc wraps to 0 for a loop of 2^XLen iterations, which only makes the
    // guard send it to the original loop.
    P.TripCount = SE->getAddExpr(SE->getNoopOrZeroExtend(BTC, XLenTy),
                                 SE->getOne(XLenTy));
    SCEVExpander Expander(*SE, *DL, "swp");
    if (!(P.Settings.Force ? SE->dominates(P.TripCount, P.Preheader)
                           : Expander.isSafeToExpandAt(
                                 P.TripCount, P.Preheader->getTerminator()))) {
      FailureReason = "cannot materialize the trip count in the preheader";
      missedLoop(L, "TripCountNotExpandable",
                 "the trip count cannot be computed before the loop");
      return std::nullopt;
    }
  }

  unsigned RequestedDistance =
      P.Speculative ? P.Settings.SpeculativeDistance : P.Settings.Distance;
  unsigned Distance = std::min(RequestedDistance, MaxDistance);
  if (P.Annotated && Distance < RequestedDistance)
    ORE->emit([&]() {
      return OptimizationRemarkAnalysis(DEBUG_TYPE, "QueueBound",
                                        L->getStartLoc(), P.Header)
             << "loop " << ore::NV("Loop", loopName(*P.L))
             << ": requested distance "
             << ore::NV("Requested", RequestedDistance)
             << ", effective distance capped at "
             << ore::NV("Effective", Distance) << " by the hardware queue bound";
    });
  unsigned MaxTripCount = SE->getSmallConstantMaxTripCount(L);
  if (MaxTripCount && MaxTripCount <= Distance && !P.Settings.Force) {
    FailureReason = "short trip count profitability filter";
    LLVM_DEBUG(dbgs() << "  never runs more than " << MaxTripCount
                      << " iterations\n");
    missedLoop(L, "TooFewIterations",
               "the loop never runs more than " + Twine(MaxTripCount) +
                   " iterations, no more than the distance (" +
                   Twine(Distance) + ")");
    return std::nullopt;
  }

  uint64_t PrologueSize = 0;
  FailureReason = "no branch with the execution structure needed to pair "
                  "queue pushes and pops";
  for (BasicBlock *BB : P.Blocks) {
    // With a trip count, the kernel counts its iterations in place of the
    // latch's condition. Without one, the latch's condition decides when the
    // loop exits, and it can be pipelined like any other.
    if (BB == P.Latch && !P.Speculative)
      continue;
    auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
    // The branch must run exactly once per iteration, to pop the condition
    // its iteration pushed. Blocks run at most once per iteration, and one
    // that dominates the latch runs at least once.
    if (!Br || !Br->isConditional() ||
        Br->getSuccessor(0) == Br->getSuccessor(1))
      continue;
    if (!DT->dominates(BB, P.Latch)) {
      missedBranch(Br, "NotEveryIteration",
                   "the branch does not run in every iteration (it is inside "
                   "an if); only branches that do are pipelined");
      continue;
    }

    PipelinedBranch PB;
    PB.Br = Br;
    if (!buildSlice(P, PB)) {
      LLVM_DEBUG(dbgs() << "  cannot compute ahead: " << *Br << "\n");
      missedBranch(Br, "ConditionNotComputable",
                   "its condition cannot be computed ahead: " + Why);
      continue;
    }
    // Each condition the prologue queues costs a copy of the slice and a
    // push.
    unsigned PushSize = PB.Slice.size() + 1;
    unsigned Fit =
        P.Settings.Force
            ? Distance
            : std::min<uint64_t>(
                  Distance, (P.Settings.MaxPrologueSize -
                             std::min<uint64_t>(PrologueSize,
                                                P.Settings.MaxPrologueSize)) /
                                PushSize);
    PB.Distance = findSafeDistance(P, PB, Fit);
    if (P.Annotated && PB.Distance < Distance) {
      StringRef Reason =
          Fit < Distance ? "prologue size limit" : "memory dependence";
      ORE->emit([&]() {
        return OptimizationRemarkAnalysis(DEBUG_TYPE, "DistanceReduced",
                                          Br->getDebugLoc(), BB)
               << "loop " << ore::NV("Loop", loopName(*P.L))
               << ": requested distance " << ore::NV("Requested", Distance)
               << ", effective distance " << ore::NV("Effective", PB.Distance)
               << " (" << ore::NV("Reason", Reason) << ")";
      });
    }
    if (!PB.Distance) {
      FailureReason = Fit == 0 ? "prologue size limit or zero in-place distance"
                               : "memory dependence";
      LLVM_DEBUG(dbgs() << "  a store could clobber what the condition of "
                        << *Br << " reads\n");
      missedBranch(Br, "StoreMayClobber",
                   "a store in the loop may change what its condition reads "
                   "in a later iteration (no distance is safe)");
      continue;
    }
    PrologueSize += PB.Distance * PushSize;
    LLVM_DEBUG(dbgs() << "  pipelining " << *Br << " " << PB.Distance
                      << " iterations ahead\n");
    P.Branches.push_back(std::move(PB));
  }

  planPredicatedLoads(P);
  if (P.Branches.empty()) {
    missedLoop(L, "NoBranchPipelinable",
               "no branch condition in the loop can be pipelined (see the "
               "remarks on its branches)");
    return std::nullopt;
  }

  // A toggle repeats every two iterations whether or not they run, so a
  // counted loop whose conditions read nothing else needs no kernel that
  // stops early: it is pipelined in place, like a loop without a trip count
  // and at the same distance. Its latch was skipped above and stays a
  // counted exit.
  unsigned InPlaceDistance =
      std::min<unsigned>(P.Settings.SpeculativeDistance, MaxDistance);
  if (!P.Speculative && InPlaceDistance &&
      all_of(P.Branches, [&](const PipelinedBranch &PB) {
        return !PB.IVs.empty() && all_of(PB.IVs, [&](unsigned Idx) {
          return P.IVs[Idx].isToggle();
        }) && all_of(PB.Slice, [&](const Instruction *I) {
          return P.Settings.Force ||
                 (!isa<LoadInst>(I) && isSafeToSpeculativelyExecute(I));
        });
      })) {
    P.Speculative = true;
    for (PipelinedBranch &PB : P.Branches) {
      PB.Distance = std::min(PB.Distance, InPlaceDistance);
      if (P.Annotated && PB.Distance < P.Settings.SpeculativeDistance)
        ORE->emit([&]() {
          return OptimizationRemarkAnalysis(DEBUG_TYPE, "ToggleDistance",
                                            PB.Br->getDebugLoc(),
                                            PB.Br->getParent())
                 << "loop " << ore::NV("Loop", loopName(*P.L))
                 << ": requested in-place distance "
                 << ore::NV("Requested", P.Settings.SpeculativeDistance)
                 << ", effective distance " << ore::NV("Effective", PB.Distance)
                 << "; counted toggle lookahead also respects the counted "
                    "distance and earlier distance bounds";
        });
    }
    LLVM_DEBUG(dbgs() << "  every condition reads only toggles, pipelining "
                         "in place "
                      << P.maxDistance() << " iterations ahead\n");
  }
  return P;
}

/// An upper bound on the branch registers \p F needs, if every control
/// transfer were a PB with a register of its own.
static unsigned estimateBranchRegisters(const Function &F) {
  unsigned N = 0;
  for (const BasicBlock &BB : F) {
    const Instruction *Term = BB.getTerminator();
    if (auto *SI = dyn_cast<SwitchInst>(Term))
      N += SI->getNumCases() + 1;
    else if (Term)
      N += Term->getNumSuccessors() > 0 || isa<ReturnInst>(Term);
    for (const Instruction &I : BB)
      if (auto *CB = dyn_cast<CallBase>(&I))
        if (!isa<IntrinsicInst>(CB) && !CB->isTerminator())
          ++N;
  }
  return N;
}

void RISCVBranchConditionPipelining::materializeValues(LoopPlan &P) {
  SCEVExpander Expander(*SE, *DL, "swp");
  Instruction *InsertPt = P.Preheader->getTerminator();
  if (!P.Speculative)
    P.TripCountV = Expander.expandCodeFor(P.TripCount, XLenTy, InsertPt);
  // Rejected branches may have found induction variables nothing uses.
  SmallSet<unsigned, 4> Used;
  for (const PipelinedBranch &PB : P.Branches)
    Used.insert(PB.IVs.begin(), PB.IVs.end());
  for (auto [Idx, IV] : enumerate(P.IVs)) {
    // A shift recurrence, a toggle or a chase has no step to materialize.
    if (!Used.contains(Idx) || IV.isShift() || IV.isToggle() || IV.isChase())
      continue;
    if (auto *C = dyn_cast<SCEVConstant>(IV.Step))
      IV.StepV = C->getValue();
    else
      IV.StepV = Expander.expandCodeFor(IV.Step, IV.Step->getType(), InsertPt);
  }
}

#ifndef NDEBUG
static APInt applyShift(Instruction::BinaryOps Op, const APInt &X,
                        uint64_t Amount) {
  switch (Op) {
  case Instruction::LShr:
    return X.lshr(Amount);
  case Instruction::AShr:
    return X.ashr(Amount);
  case Instruction::Shl:
    return X.shl(Amount);
  default:
    llvm_unreachable("not a shift recurrence");
  }
}

/// Checks that \p Result, emitted for a shift recurrence \p Iterations
/// iterations after \p Base, equals shifting \p Base by the recurrence's
/// amount \p Iterations times, one shift at a time. It reads back what was
/// emitted, a constant or one shift of \p Base by a constant, and compares on
/// sample values, or on \p Base itself when it is a constant.
static void checkShiftAdvance(const InductionVar &IV, Value *Base,
                              unsigned Iterations, Value *Result) {
  unsigned Width = Base->getType()->getScalarSizeInBits();
  SmallVector<APInt, 8> Samples;
  if (auto *C = dyn_cast<ConstantInt>(Base))
    Samples.push_back(C->getValue());
  else if (isa<Constant>(Base))
    return;
  else
    Samples = {APInt::getZero(Width),
               APInt::getOneBitSet(Width, 0),
               APInt::getAllOnes(Width),
               APInt::getSignedMinValue(Width),
               APInt::getSignedMaxValue(Width),
               APInt(64, 0x5a5a5a5a5a5a5a5aULL).zextOrTrunc(Width),
               APInt(64, 0x8badf00ddeadbeefULL).zextOrTrunc(Width)};
  auto *ResultC = dyn_cast<ConstantInt>(Result);
  auto *ResultShift = dyn_cast<BinaryOperator>(Result);
  assert((ResultC || (ResultShift && ResultShift->getOperand(0) == Base &&
                      isa<ConstantInt>(ResultShift->getOperand(1)))) &&
         "advanced shift recurrence is neither a constant nor one shift");
  for (const APInt &X : Samples) {
    APInt Expected = X;
    for (unsigned K = 0; K < Iterations; ++K)
      Expected = applyShift(IV.ShiftOp, Expected, IV.ShiftAmount);
    APInt Got =
        ResultC ? ResultC->getValue()
                : applyShift(
                      ResultShift->getOpcode(), X,
                      cast<ConstantInt>(ResultShift->getOperand(1))
                          ->getZExtValue());
    assert(Got == Expected &&
           "advanced shift recurrence differs from shifting once per "
           "iteration");
    (void)Got;
  }
}
#endif

/// Returns the value \p IV has \p Iterations iterations after it has
/// \p Base.
static Value *advanceInductionVar(IRBuilder<> &B, const InductionVar &IV,
                                  Value *Base, unsigned Iterations,
                                  const Twine &Name) {
  if (Iterations == 0)
    return Base;
  // Flipping the same bits twice restores them.
  if (IV.isToggle())
    return Iterations % 2 ? B.CreateXor(Base, IV.ToggleMask, Name) : Base;
  if (IV.isShift()) {
    // Shifting by a then by b is shifting by a + b, and a shift by the width
    // or more leaves nothing of a logical shift and only the sign of an
    // arithmetic one. The shift emitted is therefore always less than the
    // width, which keeps it safe to compute for any iteration.
    Type *Ty = Base->getType();
    unsigned Width = Ty->getScalarSizeInBits();
    uint64_t Total = uint64_t(IV.ShiftAmount) * Iterations;
    Value *Result;
    if (Total >= Width && IV.ShiftOp != Instruction::AShr) {
      Result = Constant::getNullValue(Ty);
    } else {
      Total = std::min<uint64_t>(Total, Width - 1);
      assert(Total > 0 && Total < Width && "shift out of range");
      Result =
          B.CreateBinOp(IV.ShiftOp, Base, ConstantInt::get(Ty, Total), Name);
    }
#ifndef NDEBUG
    checkShiftAdvance(IV, Base, Iterations, Result);
#endif
    return Result;
  }
  assert(IV.StepV && "affine induction variable without a materialized step");
  Value *Offset = B.CreateMul(
      IV.StepV, ConstantInt::get(IV.StepV->getType(), Iterations));
  if (Base->getType()->isPointerTy())
    return B.CreatePtrAdd(Base, Offset, Name);
  return B.CreateAdd(Base, Offset, Name);
}

/// Emits llvm.riscv.ns.pred.load in place of \p Orig: a load of the same type
/// and alignment from \p Ptr, which happens only if \p Pred is non-zero.
Value *RISCVBranchConditionPipelining::emitPredLoad(IRBuilder<> &B,
                                                    LoadInst *Orig, Value *Ptr,
                                                    Value *Pred,
                                                    const Twine &Name) {
  CallInst *C = B.CreateIntrinsic(Intrinsic::riscv_ns_pred_load,
                                  {Orig->getType(), Pred->getType()},
                                  {Ptr, Pred}, nullptr, Name);
  C->addParamAttr(
      0, Attribute::getWithAlignment(C->getContext(), Orig->getAlign()));
  return C;
}

/// One step of the chase \p IV from its value \p Base: the next pointer,
/// loaded through Base, predicated on Base itself (NonNull: it stays null
/// once Base is null, l*.nz) or on the validity bit \p Valid of Base's
/// iteration.
Value *RISCVBranchConditionPipelining::emitChaseStep(IRBuilder<> &B,
                                                     const LoopPlan &P,
                                                     const InductionVar &IV,
                                                     Value *Base, Value *Valid,
                                                     const Twine &Name) {
  assert(P.Pred != LoopPlan::PredKind::None && "chase without predicate");
  Value *Addr =
      B.CreatePtrAdd(Base, ConstantInt::get(DL->getIndexType(Base->getType()),
                                            IV.ChaseOffset));
  Value *Pred = P.Pred == LoopPlan::PredKind::NonNull
                    ? B.CreatePtrToInt(Base, XLenTy)
                    : Valid;
  assert(Pred && "chase step without its validity bit");
  return emitPredLoad(B, IV.ChaseLoad, Addr, Pred, Name);
}

Value *RISCVBranchConditionPipelining::cloneCondition(
    IRBuilder<> &B, const PipelinedBranch &PB, ValueToValueMapTy &Map,
    const Twine &Suffix, bool Speculative, bool Force, LoopPlan::PredKind Pred,
    Value *Valid) {
  for (Instruction *I : PB.Slice) {
    // A load computed ahead becomes a predicated load, on only if its
    // iteration runs (planPredicatedLoads): on the validity bit of the
    // iteration Map describes, or (NonNull) on the pointer it loads through,
    // the chase or another load of the condition, as computed for the same
    // iteration.
    auto *Load = dyn_cast<LoadInst>(I);
    if (Load && Pred == LoopPlan::PredKind::Valid) {
      assert(Valid && "predicated load without its validity bit");
      Value *Ptr = Load->getPointerOperand();
      if (Value *M = Map.lookup(Ptr))
        Ptr = M;
      Map[I] = emitPredLoad(B, Load, Ptr, Valid,
                            I->hasName() ? I->getName() + Suffix : Twine(""));
      continue;
    }
    if (Load && Pred == LoopPlan::PredKind::NonNull) {
      Value *Ptr = Load->getPointerOperand();
      if (Value *M = Map.lookup(Ptr))
        Ptr = M;
      APInt Offset(DL->getIndexTypeSizeInBits(Load->getPointerOperandType()),
                   0);
      Value *Root =
          Load->getPointerOperand()->stripAndAccumulateConstantOffsets(
              *DL, Offset, /*AllowNonInbounds=*/true);
      Value *RootNow = Map.lookup(Root);
      assert(RootNow && "predicated load through a pointer of another "
                        "iteration");
      Map[I] = emitPredLoad(B, Load, Ptr, B.CreatePtrToInt(RootNow, XLenTy),
                            I->hasName() ? I->getName() + Suffix : Twine(""));
      continue;
    }
    Instruction *C = I->clone();
    // These describe the accesses of the iteration I belongs to, and the
    // clone belongs to a different one.
    C->setMetadata(LLVMContext::MD_alias_scope, nullptr);
    C->setMetadata(LLVMContext::MD_noalias, nullptr);
    C->setMetadata(LLVMContext::MD_access_group, nullptr);
    // In an iteration that never runs, an operation may overflow where the
    // original, in an iteration that runs, cannot. Without these flags the
    // clone computes the same value in every iteration that runs.
    if (Speculative)
      C->dropPoisonGeneratingAnnotations();
    RemapInstruction(C, Map,
                     RF_NoModuleLevelChanges | RF_IgnoreMissingLocals);
    B.Insert(C, I->hasName() ? I->getName() + Suffix : "");
    // The clone, with its operands and flags as emitted, may run for an
    // iteration that never does, so it must be safe to execute anywhere.
    assert((Force || !Speculative ||
            (!isa<LoadInst>(C) && isSafeToSpeculativelyExecute(C))) &&
           "speculative condition clone is not safe to execute anywhere");
    Map[I] = C;
  }
  // A condition that is a toggle itself has no slice: it is the toggle's
  // value in the iteration Map describes.
  Value *Condition = Map.lookup(PB.Br->getCondition());
  return Condition ? Condition : PB.Br->getCondition();
}

void RISCVBranchConditionPipelining::emitPush(IRBuilder<> &B, unsigned Queue,
                                              Value *Cond) {
  // Fold an integer comparison into the push, so that it becomes one
  // BMOVC_*. Sign extension keeps both the signed and the unsigned order of
  // narrower integers.
  auto ToXLen = [&](Value *V) -> Value * {
    Type *Ty = V->getType();
    if (Ty->isPointerTy())
      return DL->getPointerSizeInBits(Ty->getPointerAddressSpace()) ==
                     XLenTy->getBitWidth()
                 ? B.CreatePtrToInt(V, XLenTy)
                 : nullptr;
    if (!Ty->isIntegerTy() || Ty->getIntegerBitWidth() > XLenTy->getBitWidth())
      return nullptr;
    return B.CreateSExtOrBitCast(V, XLenTy);
  };

  CmpInst::Predicate Pred = CmpInst::ICMP_NE;
  Value *LHS = nullptr, *RHS = nullptr;
  auto *Cmp = dyn_cast<ICmpInst>(Cond);
  if (Cmp && Cmp->getOperand(0)->getType()->isIntOrPtrTy()) {
    LHS = ToXLen(Cmp->getOperand(0));
    RHS = LHS ? ToXLen(Cmp->getOperand(1)) : nullptr;
    Pred = Cmp->getPredicate();
  }
  if (!LHS || !RHS) {
    Pred = CmpInst::ICMP_NE;
    LHS = B.CreateZExt(Cond, XLenTy);
    RHS = ConstantInt::get(XLenTy, 0);
    Cmp = nullptr;
  }
  B.CreateIntrinsic(Intrinsic::riscv_ns_cond_push, {XLenTy},
                    {B.getInt32(Queue), B.getInt32(Pred), LHS, RHS});
  if (Cmp)
    RecursivelyDeleteTriviallyDeadInstructions(Cmp);
}

/// Pipelines a loop where it is, when its conditions can be computed for
/// iterations that never run: the preheader queues each branch's conditions
/// for its first iterations, and each branch consumes the condition queued
/// Distance iterations ago and queues the one for Distance iterations ahead.
/// The loop runs until it exits as before, so up to Distance conditions per
/// branch are left queued for iterations that never run; init empties the
/// queue the next time the loop is entered. No block is added or removed.
void RISCVBranchConditionPipelining::transformLoopInPlace(LoopPlan &P) {
  assert(P.Speculative && !P.TripCountV && "loop has a kernel to count");
  unsigned Distance = P.maxDistance();

  // The preheader runs once each time the loop is entered.
  IRBuilder<> B(P.Preheader->getTerminator());
  for (const PipelinedBranch &PB : P.Branches)
    B.CreateIntrinsic(Intrinsic::riscv_ns_cond_init, {},
                      {B.getInt32(PB.Queue)});

  // A chase's values in iterations 0, 1, ...: each loaded through the one
  // before. A step a condition already loads is not loaded again.
  MapVector<unsigned, SmallVector<WeakTrackingVH, 8>> Chase;
  unsigned ChaseDistance = 0;
  for (const PipelinedBranch &PB : P.Branches)
    for (unsigned Idx : PB.IVs)
      if (P.IVs[Idx].isChase()) {
        Chase[Idx] = {WeakTrackingVH(P.IVs[Idx].Start)};
        ChaseDistance = PB.Distance;
      }
  // With a validity bit, Valids[J] is iteration J's: iteration 0 always runs,
  // and iteration J + 1 runs if iteration J does and its latch continues. The
  // bit is an XLen integer, 0 or 1, so that it is a predicate as it is: an i1
  // carried around the loop would be zero-extended at every load.
  const bool UseValid = P.Pred == LoopPlan::PredKind::Valid;
  BranchInst *LatchBr = cast<BranchInst>(P.Latch->getTerminator());
  const bool ContinuesOnTrue = LatchBr->getSuccessor(0) == P.Header;
  SmallVector<WeakTrackingVH, 8> Valids = {
      WeakTrackingVH(ConstantInt::get(XLenTy, 1))};
  auto NextValid = [&](Value *V, Value *Cond, const Twine &Name) {
    Value *Continues = ContinuesOnTrue ? Cond : B.CreateNot(Cond);
    return B.CreateAnd(V, B.CreateZExt(Continues, XLenTy), Name);
  };
  auto ValidOf = [&](unsigned J) -> Value * {
    if (!UseValid || J >= Valids.size())
      return nullptr;
    assert(Valids[J] && "validity bit deleted");
    return Valids[J];
  };
  auto ChaseValue = [&](unsigned Idx, unsigned K) -> Value * {
    SmallVector<WeakTrackingVH, 8> &Values = Chase[Idx];
    const InductionVar &IV = P.IVs[Idx];
    while (Values.size() <= K)
      Values.push_back(
          emitChaseStep(B, P, IV, Values.back(), ValidOf(Values.size() - 1),
                        IV.Phi->getName() + ".swp" + Twine(Values.size())));
    assert(Values[K] && "chase value deleted");
    return Values[K];
  };

  for (unsigned K = 0; K < Distance; ++K) {
    Value *NextV = nullptr;
    for (const PipelinedBranch &PB : P.Branches) {
      if (K >= PB.Distance)
        continue;
      ValueToValueMapTy Map;
      for (unsigned Idx : PB.IVs) {
        const InductionVar &IV = P.IVs[Idx];
        Map[IV.Phi] =
            IV.isChase()
                ? ChaseValue(Idx, K)
                : advanceInductionVar(B, IV, IV.Start, K,
                                      IV.Phi->getName() + ".swp" + Twine(K));
      }
      Value *Cond = cloneCondition(B, PB, Map, ".swp" + Twine(K),
                                   /*Speculative=*/true, P.Settings.Force,
                                   P.Pred, ValidOf(K));
      if (UseValid && PB.Br == LatchBr)
        NextV = NextValid(ValidOf(K), Cond, "valid.swp" + Twine(K + 1));
      for (unsigned Idx : PB.IVs)
        if (P.IVs[Idx].isChase() && Chase[Idx].size() == K + 1)
          if (Value *Next = Map.lookup(P.IVs[Idx].ChaseLoad))
            Chase[Idx].push_back(Next);
      emitPush(B, PB.Queue, Cond);
    }
    if (NextV)
      Valids.push_back(NextV);
  }

  // Each chase gets a run-ahead copy: a header phi holding its value
  // ChaseDistance iterations ahead, from which the conditions are computed,
  // and so does the validity bit of that iteration.
  MapVector<unsigned, PHINode *> Ahead;
  DenseMap<unsigned, WeakTrackingVH> AheadNext;
  for (auto &[Idx, Values] : Chase) {
    const InductionVar &IV = P.IVs[Idx];
    Value *Init = ChaseValue(Idx, ChaseDistance);
    PHINode *A =
        PHINode::Create(IV.Phi->getType(), 2, IV.Phi->getName() + ".ahead");
    A->insertBefore(P.Header->begin());
    A->addIncoming(Init, P.Preheader);
    Ahead[Idx] = A;
  }
  PHINode *ValidAhead = nullptr;
  if (UseValid) {
    ValidAhead = PHINode::Create(XLenTy, 2, "valid.ahead");
    ValidAhead->insertBefore(P.Header->begin());
    ValidAhead->addIncoming(ValidOf(ChaseDistance), P.Preheader);
  }
  Value *ValidNext = nullptr;

  // The slices still compute the other branches' conditions, so the old
  // conditions are only deleted once every branch is rewritten. Two branches
  // may share one, which the handles track once it is deleted.
  SmallVector<WeakTrackingVH, 2> OldConds;
  for (const PipelinedBranch &PB : P.Branches) {
    B.SetInsertPoint(PB.Br);
    B.SetCurrentDebugLocation(PB.Br->getDebugLoc());
    ValueToValueMapTy Map;
    for (unsigned Idx : PB.IVs) {
      const InductionVar &IV = P.IVs[Idx];
      Map[IV.Phi] = IV.isChase()
                        ? static_cast<Value *>(Ahead[Idx])
                        : advanceInductionVar(B, IV, IV.Phi, PB.Distance,
                                              IV.Phi->getName() + ".ahead");
    }
    Value *Cond = cloneCondition(B, PB, Map, ".ahead", /*Speculative=*/true,
                                 P.Settings.Force, P.Pred, ValidAhead);
    if (UseValid && PB.Br == LatchBr)
      ValidNext = NextValid(ValidAhead, Cond, "valid.next");
    for (unsigned Idx : PB.IVs)
      if (P.IVs[Idx].isChase() && !AheadNext.count(Idx))
        if (Value *Next = Map.lookup(P.IVs[Idx].ChaseLoad))
          AheadNext[Idx] = Next;
    emitPush(B, PB.Queue, Cond);
    OldConds.push_back(PB.Br->getCondition());
    PB.Br->setCondition(B.CreateIntrinsic(Intrinsic::riscv_ns_cond_pop, {},
                                          {B.getInt32(PB.Queue)}));
  }
  // Each run-ahead copy takes one step per iteration: the load a condition
  // made, whose block runs in every iteration, or one at the latch.
  B.SetInsertPoint(P.Latch->getTerminator());
  for (auto &[Idx, A] : Ahead) {
    Value *Next = AheadNext.lookup(Idx);
    if (!Next)
      Next = emitChaseStep(B, P, P.IVs[Idx], A, ValidAhead,
                           A->getName() + ".next");
    assert(Next && "run-ahead step deleted");
    A->addIncoming(Next, P.Latch);
  }
  if (ValidAhead) {
    assert(ValidNext && "validity bit without the latch's condition");
    ValidAhead->addIncoming(ValidNext, P.Latch);
  }
  // At distance 1, the program's own step loads, in iteration J, what the
  // run-ahead copy loaded in iteration J - 1 (or the preheader): the same
  // address, which no store of the loop changes in between
  // (findSafeDistance), and a load that was on, as iteration J runs. So the
  // program's chase takes the run-ahead copy's value and its own load goes,
  // which costs at most a register copy. At a larger distance the value would
  // have to be carried through more phis, each a copy, so the load stays.
  if (ChaseDistance == 1)
    for (auto &[Idx, A] : Ahead) {
      LoadInst *Step = P.IVs[Idx].ChaseLoad;
      Step->replaceAllUsesWith(A);
      RecursivelyDeleteTriviallyDeadInstructions(Step);
    }
  // A condition the loop still uses elsewhere is left in place.
  RecursivelyDeleteTriviallyDeadInstructionsPermissive(OldConds);
  P.Latch->getTerminator()->setMetadata(
      LLVMContext::MD_loop,
      RISCVNS::makeLoopID(P.Header->getContext(), P.L->getLoopID(),
                          RISCVNS::LoopRole::InPlace));
}

void RISCVBranchConditionPipelining::transformLoop(LoopPlan &P) {
  Function *F = P.Header->getParent();
  LLVMContext &Ctx = F->getContext();
  MDNode *OldLoopID = P.L->getLoopID();
  unsigned Distance = P.maxDistance();

  // The kernel: a copy of the loop.
  ValueToValueMapTy VMap;
  SmallVector<BasicBlock *, 8> Kernel;
  for (BasicBlock *BB : P.Blocks) {
    BasicBlock *NewBB = CloneBasicBlock(BB, VMap, ".swp", F);
    VMap[BB] = NewBB;
    Kernel.push_back(NewBB);
  }
  remapInstructionsInBlocks(Kernel, VMap);

  BasicBlock *PipePH = BasicBlock::Create(Ctx, "swp.ph", F, P.Header);
  for (BasicBlock *BB : Kernel)
    BB->moveBefore(P.Header);
  BasicBlock *KernelExit =
      BasicBlock::Create(Ctx, "swp.kernel.exit", F, P.Header);
  BasicBlock *DrainPH = BasicBlock::Create(Ctx, "swp.drain.ph", F, P.Header);
  auto *KHeader = cast<BasicBlock>(VMap[P.Header]);
  auto *KLatch = cast<BasicBlock>(VMap[P.Latch]);

  // The prologue queues each branch's conditions for its first iterations.
  IRBuilder<> B(PipePH);
  B.SetCurrentDebugLocation(P.Preheader->getTerminator()->getDebugLoc());
  for (const PipelinedBranch &PB : P.Branches)
    B.CreateIntrinsic(Intrinsic::riscv_ns_cond_init, {},
                      {B.getInt32(PB.Queue)});
  for (unsigned K = 0; K < Distance; ++K) {
    for (const PipelinedBranch &PB : P.Branches) {
      if (K >= PB.Distance)
        continue;
      ValueToValueMapTy Map;
      for (unsigned Idx : PB.IVs) {
        const InductionVar &IV = P.IVs[Idx];
        Map[IV.Phi] = advanceInductionVar(B, IV, IV.Start, K,
                                          IV.Phi->getName() + ".swp" + Twine(K));
      }
      emitPush(B, PB.Queue,
               cloneCondition(B, PB, Map, ".swp" + Twine(K),
                              /*Speculative=*/false, P.Settings.Force));
    }
  }
  // The kernel stops Distance iterations early: its last iteration queues
  // the condition of the original loop's last.
  Value *KernelCount = B.CreateSub(P.TripCountV,
                                   ConstantInt::get(XLenTy, Distance),
                                   "swp.kernel.count", /*HasNUW=*/true);
  B.CreateBr(KHeader);

  for (PHINode &Phi : KHeader->phis())
    Phi.setIncomingBlock(Phi.getBasicBlockIndex(P.Preheader), PipePH);

  // Count the kernel's iterations in place of the original exit condition.
  PHINode *Counter = PHINode::Create(XLenTy, 2, "swp.kernel.iv");
  Counter->insertBefore(KHeader->begin());
  auto *OldLatchBr = cast<BranchInst>(KLatch->getTerminator());
  B.SetInsertPoint(OldLatchBr);
  Value *CounterNext =
      B.CreateAdd(Counter, ConstantInt::get(XLenTy, 1), "swp.kernel.iv.next",
                  /*HasNUW=*/true);
  Value *Done = B.CreateICmpEQ(CounterNext, KernelCount, "swp.kernel.done");
  BranchInst *KernelLatch = B.CreateCondBr(Done, KernelExit, KHeader);
  KernelLatch->setMetadata(
      LLVMContext::MD_loop,
      RISCVNS::makeLoopID(Ctx, OldLoopID, RISCVNS::LoopRole::Kernel));
  Counter->addIncoming(ConstantInt::get(XLenTy, 0), PipePH);
  Counter->addIncoming(CounterNext, KLatch);
  Value *OldExitCond = OldLatchBr->getCondition();
  OldLatchBr->eraseFromParent();
  RecursivelyDeleteTriviallyDeadInstructions(OldExitCond);

  // Each kernel branch consumes the condition queued Distance iterations
  // ago and queues the one for Distance iterations ahead.
  for (const PipelinedBranch &PB : P.Branches) {
    auto *KBr = cast<BranchInst>(VMap[PB.Br]);
    B.SetInsertPoint(KBr);
    B.SetCurrentDebugLocation(KBr->getDebugLoc());
    ValueToValueMapTy Map;
    for (unsigned Idx : PB.IVs) {
      const InductionVar &IV = P.IVs[Idx];
      Map[IV.Phi] = advanceInductionVar(B, IV, VMap[IV.Phi], PB.Distance,
                                        IV.Phi->getName() + ".ahead");
    }
    emitPush(B, PB.Queue,
             cloneCondition(B, PB, Map, ".ahead", /*Speculative=*/false,
                            P.Settings.Force));
    Value *OldCond = KBr->getCondition();
    KBr->setCondition(B.CreateIntrinsic(Intrinsic::riscv_ns_cond_pop, {},
                                        {B.getInt32(PB.Queue)}));
    RecursivelyDeleteTriviallyDeadInstructions(OldCond);
  }

  // The original loop picks up where the kernel left off, or runs every
  // iteration if the loop is too short to pipeline.
  BranchInst::Create(DrainPH, KernelExit);
  B.SetInsertPoint(DrainPH);
  B.SetCurrentDebugLocation(P.Preheader->getTerminator()->getDebugLoc());
  for (PHINode &Phi : P.Header->phis()) {
    int PHIdx = Phi.getBasicBlockIndex(P.Preheader);
    Value *Next = Phi.getIncomingValueForBlock(P.Latch);
    Value *KernelNext = VMap.lookup(Next);
    PHINode *Resume =
        B.CreatePHI(Phi.getType(), 2, Phi.getName() + ".swp.resume");
    Resume->addIncoming(Phi.getIncomingValue(PHIdx), P.Preheader);
    Resume->addIncoming(KernelNext ? KernelNext : Next, KernelExit);
    Phi.setIncomingBlock(PHIdx, DrainPH);
    Phi.setIncomingValue(PHIdx, Resume);
  }
  B.CreateBr(P.Header);

  auto *PreheaderBr = cast<BranchInst>(P.Preheader->getTerminator());
  B.SetInsertPoint(PreheaderBr);
  Value *LongEnough = B.CreateICmpUGT(
      P.TripCountV, ConstantInt::get(XLenTy, Distance), "swp.long.enough");
  B.CreateCondBr(LongEnough, PipePH, DrainPH);
  PreheaderBr->eraseFromParent();
  P.Latch->getTerminator()->setMetadata(
      LLVMContext::MD_loop,
      RISCVNS::makeLoopID(Ctx, OldLoopID, RISCVNS::LoopRole::Drain));
}

void RISCVBranchConditionPipelining::missed(Loop *L, StringRef Name,
                                            StringRef Reason) {
  ORE->emit([&]() {
    return OptimizationRemarkMissed(DEBUG_TYPE, Name, L->getStartLoc(),
                                    L->getHeader())
           << "not pipelining branch conditions in function "
           << ore::NV("Function", L->getHeader()->getParent()->getName())
           << ", loop " << ore::NV("Loop", loopName(*L)) << ": "
           << ore::NV("Reason", Reason);
  });
}

//===----------------------------------------------------------------------===//
// The survey (-riscv-ns-swp-survey). For every loop and every conditional
// branch in it, records all the reasons it would not be pipelined, evaluated
// as if speculative pipelining, shift recurrences and toggles were all on,
// even where disabled, and no failed check stopped the analysis. It reads the
// IR and the analyses only, so the pass's decisions and output are the same
// with or without it.
// The records and tags are described in ns-docs/swp-survey.md.
//===----------------------------------------------------------------------===//

static std::string surveyLoc(const DebugLoc &Loc) {
  if (!Loc)
    return "-\t0\t0";
  return (Loc->getFilename() + "\t" + Twine(Loc.getLine()) + "\t" +
          Twine(Loc.getCol()))
      .str();
}

static std::string surveyJoin(const std::set<std::string> &Tags) {
  std::string S;
  for (const std::string &T : Tags) {
    if (!S.empty())
      S += ',';
    S += T;
  }
  return S.empty() ? "-" : S;
}

/// Whether \p V is computed in \p L from \p Phi, following operands through
/// loads and phis of other blocks, but not through other header phis.
static bool surveyDependsOn(const Loop &L, Value *V, const PHINode *Phi) {
  SmallPtrSet<Value *, 16> Seen;
  SmallVector<Value *, 16> Work{V};
  while (!Work.empty()) {
    auto *I = dyn_cast<Instruction>(Work.pop_back_val());
    if (!I || !L.contains(I) || !Seen.insert(I).second)
      continue;
    if (I == Phi)
      return true;
    if (isa<PHINode>(I) && I->getParent() == L.getHeader())
      continue;
    append_range(Work, I->operands());
  }
  return false;
}

/// The header phis and the loads of \p L that \p V is computed from.
static void surveySources(const Loop &L, Value *V,
                          SmallPtrSetImpl<PHINode *> &Phis,
                          SmallPtrSetImpl<LoadInst *> &Loads) {
  SmallPtrSet<Value *, 16> Seen;
  SmallVector<Value *, 16> Work{V};
  while (!Work.empty()) {
    auto *I = dyn_cast<Instruction>(Work.pop_back_val());
    if (!I || !L.contains(I) || !Seen.insert(I).second)
      continue;
    if (auto *Phi = dyn_cast<PHINode>(I);
        Phi && Phi->getParent() == L.getHeader()) {
      Phis.insert(Phi);
      continue;
    }
    if (auto *Ld = dyn_cast<LoadInst>(I))
      Loads.insert(Ld);
    append_range(Work, I->operands());
  }
}

/// Whether \p Load reads inside one object for any value its address can take
/// in any iteration, including iterations that never run: the object's size
/// is known and the offset does not move with the loop's iterations.
bool RISCVBranchConditionPipelining::surveyAlwaysInBounds(const Loop &L,
                                                          LoadInst *Load) {
  Value *Ptr = Load->getPointerOperand();
  const Value *Obj = getUnderlyingObject(Ptr);
  uint64_t ObjSize = 0;
  if (auto *GV = dyn_cast<GlobalVariable>(Obj)) {
    if (GV->getValueType()->isSized())
      ObjSize = DL->getTypeAllocSize(GV->getValueType()).getKnownMinValue();
  } else if (auto *AI = dyn_cast<AllocaInst>(Obj)) {
    if (std::optional<TypeSize> S = AI->getAllocationSize(*DL);
        S && !S->isScalable())
      ObjSize = S->getFixedValue();
  } else if (auto *Arg = dyn_cast<Argument>(Obj)) {
    ObjSize = Arg->getDereferenceableBytes();
  }
  if (!ObjSize || !SE->isSCEVable(Ptr->getType()))
    return false;
  const SCEV *Off = SE->getMinusSCEV(SE->getSCEV(Ptr),
                                     SE->getSCEV(const_cast<Value *>(Obj)));
  if (isa<SCEVCouldNotCompute>(Off) ||
      SCEVExprContains(Off,
                       [](const SCEV *S) { return isa<SCEVAddRecExpr>(S); }))
    return false;
  ConstantRange R = SE->getSignedRange(Off);
  TypeSize Size = DL->getTypeStoreSize(Load->getType());
  if (R.isFullSet() || Size.isScalable() || R.getBitWidth() > 64)
    return false;
  int64_t Lo = R.getSignedMin().getSExtValue();
  int64_t Hi = R.getSignedMax().getSExtValue();
  return Lo >= 0 && Hi <= int64_t(ObjSize) - int64_t(Size.getFixedValue());
}

/// Classifies a header phi that is not an induction variable by how its next
/// value is computed, adds the tags to \p Tags and its loads to \p Loads.
void RISCVBranchConditionPipelining::surveyRecurrence(
    LoopPlan &P, PHINode *Phi, std::set<std::string> &Tags,
    SmallVectorImpl<LoadInst *> &Loads) {
  if (Phi->getNumIncomingValues() != 2) {
    SurveyRecKind[Phi] = "rec-multi-entry";
    Tags.insert("rec-multi-entry");
    return;
  }
  bool Conditional = false, NonClonable = false, Unsafe = false,
       Coupled = false, Chase = false;
  SmallPtrSet<Value *, 16> Seen;
  SmallVector<Value *, 16> Work{Phi->getIncomingValueForBlock(P.Latch)};
  while (!Work.empty()) {
    auto *I = dyn_cast<Instruction>(Work.pop_back_val());
    if (!I || !P.L->contains(I) || !Seen.insert(I).second)
      continue;
    if (auto *PN = dyn_cast<PHINode>(I)) {
      if (PN->getParent() == P.Header) {
        if (PN != Phi && !findInductionVar(P, PN))
          Coupled = true;
        continue;
      }
      // The next value depends on the path taken through the iteration.
      Conditional = true;
      append_range(Work, PN->incoming_values());
      continue;
    }
    if (!isClonableIntoCondition(*I, false)) {
      NonClonable = true;
      continue;
    }
    if (auto *Ld = dyn_cast<LoadInst>(I)) {
      Loads.push_back(Ld);
      if (surveyDependsOn(*P.L, Ld->getPointerOperand(), Phi))
        Chase = true;
    } else if (!isSafeToSpeculativelyExecute(I)) {
      Unsafe = true;
    }
    append_range(Work, I->operands());
  }
  std::string Kind = NonClonable       ? "rec-blocked"
                     : Chase           ? "rec-chase"
                     : !Loads.empty()  ? "rec-load"
                                       : "rec-pure";
  SurveyRecKind[Phi] = Kind;
  Tags.insert(Kind);
  if (Conditional)
    Tags.insert("rec-conditional");
  if (Coupled)
    Tags.insert("rec-coupled");
  if (Unsafe)
    Tags.insert("rec-unsafe-op");
}

/// What it would take to compute \p Load for an iteration that never runs.
std::string RISCVBranchConditionPipelining::surveyLoad(LoopPlan &P,
                                                       LoadInst *Load) {
  Value *Ptr = Load->getPointerOperand();
  if (P.L->isLoopInvariant(Ptr) ||
      (SE->isSCEVable(Ptr->getType()) &&
       SE->isLoopInvariant(SE->getSCEV(Ptr), P.L)))
    return "ld-invariant";
  if (surveyAlwaysInBounds(*P.L, Load))
    return "ld-inbounds";
  SmallPtrSet<PHINode *, 4> Phis;
  SmallPtrSet<LoadInst *, 4> Loads;
  surveySources(*P.L, Ptr, Phis, Loads);
  for (PHINode *Phi : Phis)
    if (SurveyRecKind.lookup(Phi) == "rec-chase")
      return "ld-chase";
  if (SE->isSCEVable(Ptr->getType()))
    if (auto *AR = dyn_cast<SCEVAddRecExpr>(SE->getSCEV(Ptr));
        AR && AR->getLoop() == P.L)
      return "ld-affine";
  if (!Loads.empty())
    return "ld-indirect";
  for (PHINode *Phi : Phis)
    if (SurveyRecKind.count(Phi))
      return "ld-recurrence";
  return "ld-other";
}

void RISCVBranchConditionPipelining::surveyLoop(
    Loop *L, unsigned FnBranches, StringRef Status,
    const SmallPtrSetImpl<const BranchInst *> &Pipelined, raw_ostream &OS) {
  Function &F = *L->getHeader()->getParent();
  std::string Prefix = (F.getParent()->getSourceFileName() + "\t" +
                        F.getName() + "\t" + loopName(*L))
                           .str();
  std::set<std::string> T;
  auto Tag = [&](const Twine &S) { T.insert(S.str()); };
  auto EmitLoop = [&]() {
    OS << "L\t" << Prefix << "\t" << surveyLoc(L->getStartLoc()) << "\t"
       << surveyJoin(T) << "\n";
  };
  // A loop the analysis cannot go into still gets a line per branch of its
  // own blocks (not its subloops'), so profiles can be matched to it.
  auto EmitLoopAndOwnBranches = [&]() {
    EmitLoop();
    for (BasicBlock *BB : L->blocks()) {
      if (LI->getLoopFor(BB) != L)
        continue;
      auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
      if (!Br || !Br->isConditional() ||
          Br->getSuccessor(0) == Br->getSuccessor(1))
        continue;
      OS << "B\t" << Prefix << "\t" << surveyLoc(Br->getDebugLoc())
         << "\tunanalyzed" << (BB == L->getLoopLatch() ? ",latch" : "")
         << "\n";
    }
  };
  Tag("status=" + Status);
  Tag("depth=" + Twine(L->getLoopDepth()));

  LoopPlan P;
  P.Settings = {true,          false,        PipelineDistance,
                SpeculativePipelineDistance, true, true,
                true,          MaxSliceSize, MaxLoopSize,
                MaxPrologueSize};
  P.L = L;
  P.Preheader = L->getLoopPreheader();
  P.Header = L->getHeader();
  P.Latch = L->getLoopLatch();
  if (!L->isInnermost())
    Tag("not-innermost");
  if (!L->isLoopSimplifyForm() || !P.Latch || !P.Preheader) {
    Tag("not-simplified");
    return EmitLoopAndOwnBranches();
  }
  if (!L->isLoopExiting(P.Latch)) {
    Tag("latch-not-exiting");
    return EmitLoopAndOwnBranches();
  }
  if (!L->isInnermost())
    return EmitLoopAndOwnBranches();

  BasicBlock *LatchExit = nullptr;
  for (BasicBlock *S : successors(P.Latch))
    if (!L->contains(S))
      LatchExit = S;
  unsigned Early = 0, EarlySame = 0, Unreachable = 0;
  SmallVector<BasicBlock *, 4> Exiting;
  L->getExitingBlocks(Exiting);
  for (BasicBlock *BB : Exiting) {
    if (BB == P.Latch)
      continue;
    for (BasicBlock *S : successors(BB)) {
      if (L->contains(S))
        continue;
      if (S->phis().empty() &&
          isa<UnreachableInst>(S->getFirstNonPHIOrDbgOrLifetime())) {
        ++Unreachable;
        continue;
      }
      ++Early;
      EarlySame += S == LatchExit;
    }
  }
  if (Early)
    Tag("early-exits=" + Twine(Early));
  if (Early && EarlySame == Early)
    Tag("early-exits-same-dest");
  if (Unreachable)
    Tag("unreachable-exits");
  auto *LatchBr = dyn_cast<BranchInst>(P.Latch->getTerminator());
  if (!LatchBr || !LatchBr->isConditional())
    Tag("latch-not-cond-br");
  if (!isa<BranchInst>(P.Preheader->getTerminator()))
    Tag("preheader-not-br");

  LoopBlocksRPO RPOT(L);
  RPOT.perform(LI);
  P.Blocks.assign(RPOT.begin(), RPOT.end());
  unsigned Size = 0, Stores = 0;
  for (BasicBlock *BB : P.Blocks) {
    if (BB->isEHPad() || BB->hasAddressTaken())
      Tag("eh-or-address-taken");
    if (isa<SwitchInst>(BB->getTerminator()))
      Tag("switch");
    for (Instruction &I : *BB) {
      if (I.isDebugOrPseudoInst())
        continue;
      ++Size;
      if (I.getType()->isTokenTy())
        Tag("token");
      if (I.isTerminator() && !isa<BranchInst>(I) && !isa<SwitchInst>(I))
        Tag(Twine("terminator:") + I.getOpcodeName());
      if (isa<AllocaInst>(I))
        Tag("alloca");
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        auto *II = dyn_cast<IntrinsicInst>(CB);
        if (II && (II->getIntrinsicID() == Intrinsic::riscv_ns_cond_init ||
                   II->getIntrinsicID() == Intrinsic::riscv_ns_cond_push ||
                   II->getIntrinsicID() == Intrinsic::riscv_ns_cond_pop)) {
          Tag("uses-queue");
          continue;
        }
        if (!II || II->isConvergent() || II->cannotDuplicate()) {
          if (const Function *Callee = CB->getCalledFunction())
            Tag("call:" + Callee->getName());
          else
            Tag("call:indirect");
          continue;
        }
        if (II->isLifetimeStartOrEnd()) {
          Tag("lifetime");
          continue;
        }
        if (isa<DbgInfoIntrinsic>(II) || II->isAssumeLikeIntrinsic())
          continue;
        if (!II->doesNotAccessMemory() || II->mayHaveSideEffects())
          Tag("intrinsic:" + II->getCalledFunction()->getName());
        continue;
      }
      if (auto *St = dyn_cast<StoreInst>(&I)) {
        ++Stores;
        if (!St->isSimple())
          Tag("volatile-store");
        continue;
      }
      if (auto *Ld = dyn_cast<LoadInst>(&I)) {
        if (!Ld->isSimple())
          Tag("volatile-load");
        continue;
      }
      if (I.mayReadOrWriteMemory() || I.mayHaveSideEffects())
        Tag(Twine("side-effect:") + I.getOpcodeName());
    }
  }
  Tag("size=" + Twine(Size));
  if (Size > MaxLoopSize)
    Tag("loop-too-large");
  if (Stores)
    Tag("stores=" + Twine(Stores));
  DenseMap<BasicBlock *, unsigned> Order;
  for (auto [Idx, BB] : enumerate(P.Blocks))
    Order[BB] = Idx;
  for (BasicBlock *BB : P.Blocks)
    for (BasicBlock *Succ : successors(BB))
      if (L->contains(Succ) && Succ != P.Header && Order[Succ] <= Order[BB])
        Tag("irreducible");

  const SCEV *BTC = SE->getExitCount(L, P.Latch);
  bool Counted = !isa<SCEVCouldNotCompute>(BTC) &&
                 BTC->getType()->isIntegerTy() &&
                 BTC->getType()->getIntegerBitWidth() <= XLenTy->getBitWidth();
  if (Counted) {
    P.TripCount = SE->getAddExpr(SE->getNoopOrZeroExtend(BTC, XLenTy),
                                 SE->getOne(XLenTy));
    SCEVExpander Expander(*SE, *DL, "swp");
    Tag(Expander.isSafeToExpandAt(P.TripCount, P.Preheader->getTerminator())
            ? "tc"
            : "tc-not-expandable");
  } else {
    Tag("no-tc");
    P.Speculative = true;
  }
  unsigned D = std::min<unsigned>(
      Counted ? PipelineDistance : SpeculativePipelineDistance, MaxDistance);
  if (unsigned MaxTC = SE->getSmallConstantMaxTripCount(L); MaxTC && MaxTC <= D)
    Tag("short-trip");
  unsigned Added = 3;
  for (BasicBlock *BB : P.Blocks)
    if (BB->getTerminator()->getNumSuccessors() > 0)
      ++Added;
  if (FnBranches + Added > MaxFunctionBranches)
    Tag("fn-branch-budget");

  // Classify every header phi that is not an induction variable first: a
  // load's class depends on the recurrence its address comes from.
  SurveyRecKind.clear();
  DenseMap<const PHINode *, SmallVector<LoadInst *, 4>> RecLoads;
  DenseMap<const PHINode *, std::set<std::string>> RecTags;
  for (PHINode &Phi : P.Header->phis())
    if (!findInductionVar(P, &Phi))
      surveyRecurrence(P, &Phi, RecTags[&Phi], RecLoads[&Phi]);
  EmitLoop();

  for (BasicBlock *BB : P.Blocks) {
    auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
    if (!Br || !Br->isConditional() ||
        Br->getSuccessor(0) == Br->getSuccessor(1))
      continue;
    std::set<std::string> BT;
    auto BTag = [&](const Twine &S) { BT.insert(S.str()); };
    if (BB == P.Latch)
      BTag(Counted ? "latch-counted" : "latch");
    else if (any_of(successors(BB),
                    [&](BasicBlock *S) { return !L->contains(S); }))
      BTag("exiting");
    if (!DT->dominates(BB, P.Latch))
      BTag("not-every-iteration");
    if (Pipelined.contains(Br))
      BTag("pipelined");

    SmallPtrSet<Instruction *, 16> InSlice;
    SmallVector<Instruction *, 16> Work;
    SmallVector<LoadInst *, 4> Loads;
    SmallPtrSet<const PHINode *, 4> Recs;
    bool Toggle = false, UsesIV = false;
    auto Visit = [&](Value *V) {
      auto *I = dyn_cast<Instruction>(V);
      if (!I || !L->contains(I) || InSlice.contains(I))
        return;
      if (auto *Phi = dyn_cast<PHINode>(I)) {
        if (Phi->getParent() != P.Header) {
          BTag("merge-phi");
          InSlice.insert(I);
          Work.push_back(I);
          return;
        }
        if (std::optional<unsigned> IV = findInductionVar(P, Phi)) {
          UsesIV = true;
          if (P.IVs[*IV].isShift())
            BTag("iv-shift");
          if (P.IVs[*IV].isToggle()) {
            BTag("iv-toggle");
            Toggle = true;
          }
          return;
        }
        if (Recs.insert(Phi).second)
          for (const std::string &RT : RecTags[Phi])
            BT.insert(RT);
        return;
      }
      if (!isClonableIntoCondition(*I, false)) {
        BTag(isa<CallBase>(I) ? Twine("nonclonable:call")
                              : Twine("nonclonable:") + I->getOpcodeName());
        return;
      }
      if (auto *Ld = dyn_cast<LoadInst>(I))
        Loads.push_back(Ld);
      else if (!isSafeToSpeculativelyExecute(I))
        BTag(Twine("unsafe-op:") + I->getOpcodeName());
      InSlice.insert(I);
      Work.push_back(I);
    };
    Visit(Br->getCondition());
    while (!Work.empty()) {
      Instruction *I = Work.pop_back_val();
      if (auto *PN = dyn_cast<PHINode>(I))
        for (Value *Op : PN->incoming_values())
          Visit(Op);
      else
        for (Value *Op : I->operands())
          Visit(Op);
    }
    BTag("slice=" + Twine(InSlice.size()));
    if (InSlice.size() > MaxSliceSize)
      BTag("slice-too-large");
    if (InSlice.empty() && Recs.empty() && !Toggle)
      BTag(UsesIV ? "cond-is-iv" : "cond-invariant");

    PipelinedBranch PB;
    PB.Br = Br;
    for (LoadInst *Ld : Loads) {
      BTag(surveyLoad(P, Ld));
      PB.Slice.push_back(Ld);
    }
    for (const PHINode *Phi : Recs)
      for (LoadInst *Ld : RecLoads[Phi]) {
        BTag("recld" + surveyLoad(P, Ld).substr(2)); // e.g. recld-chase
        PB.Slice.push_back(Ld);
      }
    if (!PB.Slice.empty()) {
      unsigned Safe = findSafeDistance(P, PB, D);
      if (!Safe)
        BTag("store-clobber");
      else if (Safe < D)
        BTag("distance-reduced");
    }
    OS << "B\t" << Prefix << "\t" << surveyLoc(Br->getDebugLoc()) << "\t"
       << surveyJoin(BT) << "\n";
  }
}

void RISCVBranchConditionPipelining::surveyFunction(
    Function &F, const DenseMap<const Loop *, std::string> &Status,
    const SmallPtrSetImpl<const BranchInst *> &Pipelined) {
  if (LI->empty())
    return;
  std::string Out;
  raw_string_ostream OS(Out);
  unsigned FnBranches = estimateBranchRegisters(F);
  OS << "F\t" << F.getParent()->getSourceFileName() << "\t" << F.getName()
     << "\t" << FnBranches << "\n";
  for (Loop *L : LI->getLoopsInPreorder()) {
    auto It = Status.find(L);
    StringRef LoopStatus =
        It == Status.end() ? StringRef("unknown") : StringRef(It->second);
    surveyLoop(L, FnBranches, LoopStatus, Pipelined, OS);
  }
  OS.flush();
  std::error_code EC;
  raw_fd_ostream File(SurveyFile, EC, sys::fs::OF_Append);
  if (EC)
    report_fatal_error(Twine("cannot open the survey file: ") + EC.message());
  // One write per function, so parallel compiles do not interleave lines.
  File.SetUnbuffered();
  File << Out;
}

bool RISCVBranchConditionPipelining::runOnFunction(Function &F) {
  if (!RISCVNS::validateLoopOptions(F))
    return false;
  const bool Survey = !SurveyFile.empty();
  DenseMap<const Loop *, std::string> SurveyStatus;

  // Only SelectionDAG knows how to select the queue intrinsics.
  auto &TM = getAnalysis<TargetPassConfig>().getTM<RISCVTargetMachine>();
  const RISCVSubtarget &ST = TM.getSubtarget<RISCVSubtarget>(F);
  DL = &F.getDataLayout();
  XLenTy = IntegerType::get(F.getContext(), ST.getXLen());
  PredLoads = ST.hasVendorXnspload() && !DisablePredLoads;
  DT = &getAnalysis<DominatorTreeWrapperPass>().getDomTree();
  LI = &getAnalysis<LoopInfoWrapperPass>().getLoopInfo();
  SE = &getAnalysis<ScalarEvolutionWrapperPass>().getSE();
  AA = &getAnalysis<AAResultsWrapperPass>().getAAResults();
  ORE = &getAnalysis<OptimizationRemarkEmitterWrapperPass>().getORE();

  // Plan every loop before changing any: the analyses describe the function
  // as it was.
  unsigned Branches = estimateBranchRegisters(F);
  unsigned NextQueue = 0;
  for (Instruction &I : instructions(F))
    if (auto *II = dyn_cast<IntrinsicInst>(&I))
      if (II->getIntrinsicID() == Intrinsic::riscv_ns_cond_init ||
          II->getIntrinsicID() == Intrinsic::riscv_ns_cond_push) {
        auto *Queue = dyn_cast<ConstantInt>(II->getArgOperand(0));
        if (Queue)
          NextQueue = std::max(
              NextQueue, static_cast<unsigned>(Queue->getZExtValue() + 1));
      }
  SmallVector<LoopPlan, 4> Plans;
  for (Loop *L : LI->getLoopsInPreorder()) {
    auto Options = RISCVNS::parseLoopOptions(L->getLoopID(),
                                             *L->getHeader()->getTerminator());
    if (!Options) {
      if (Survey)
        SurveyStatus[L] = "invalid-options";
      continue;
    }
    const RISCVNS::SWPSettings Settings = Options->resolveSWP(
        {true, false, PipelineDistance, SpeculativePipelineDistance,
         !DisableSpeculativePipelining, !DisableShiftRecurrences,
         !DisableToggles, MaxSliceSize, MaxLoopSize, MaxPrologueSize},
        DisableSoftwarePipelining);
    bool Annotated = Options->hasRequests();
    if (Annotated) {
      ORE->emit([&]() {
        std::string Description;
        raw_string_ostream OS(Description);
        auto Add = [&](StringRef Name, unsigned Value, bool Local) {
          OS << ", " << Name << '=' << Value
             << (Local ? " (metadata)" : " (default)");
        };
        OS << "Non-Spec settings for function " << F.getName() << ", loop ";
        L->getHeader()->printAsOperand(OS, false);
        Add("swp", Settings.Enable, Options->SWPEnable.has_value());
        Add("distance", Settings.Distance, Options->Distance.has_value());
        Add("speculative_distance", Settings.SpeculativeDistance,
            Options->SpeculativeDistance.has_value());
        Add("speculative", Settings.Speculative,
            Options->Speculative.has_value());
        Add("shift_recurrences", Settings.ShiftRecurrences,
            Options->ShiftRecurrences.has_value());
        Add("toggles", Settings.Toggles, Options->Toggles.has_value());
        Add("max_slice_size", Settings.MaxSliceSize,
            Options->MaxSliceSize.has_value());
        Add("max_loop_size", Settings.MaxLoopSize,
            Options->MaxLoopSize.has_value());
        Add("max_prologue_size", Settings.MaxPrologueSize,
            Options->MaxPrologueSize.has_value());
        Add("force", Settings.Force, Options->Force.has_value());
        return OptimizationRemarkAnalysis(DEBUG_TYPE, "LoopSettings",
                                          L->getStartLoc(), L->getHeader())
               << Description;
      });
    }
    StringRef Blocked;
    if (skipFunction(F))
      Blocked = "function is unavailable for optimization (optnone)";
    else if (TM.Options.EnableGlobalISel)
      Blocked = "queue lowering is unavailable with GlobalISel";
    else if (DisableSoftwarePipelining)
      Blocked = "global software pipelining disable";
    else if (!Settings.Enable)
      Blocked = "loop software pipelining disable or inherited zero distance";
    else if (F.hasOptSize() && !Settings.Force)
      Blocked = "optsize exclusion";
    else if (RISCVNS::isIRFissioned(L->getLoopID()) ||
             !RISCVNS::getSWPApplied(L->getLoopID()).empty())
      Blocked = "loop already transformed";
    if (!Blocked.empty()) {
      if (Annotated)
        missed(L, "RequestBlocked", Blocked);
      if (Survey)
        SurveyStatus[L] = ("blocked:" + Blocked).str();
      continue;
    }
    if (Annotated && Settings.Force)
      ORE->emit([&]() {
        return OptimizationRemarkAnalysis(DEBUG_TYPE, "Force", L->getStartLoc(),
                                          L->getHeader())
               << "force active for loop "
               << ore::NV("Loop", loopName(*L))
               << ": bypassing size, profitability, optsize and function "
                  "branch "
                  "budgets, memory dependence and speculative safety proofs";
      });
    std::optional<LoopPlan> P = analyzeLoop(L, Settings, Annotated);
    if (!P) {
      if (Annotated)
        missed(L, "RequestBlocked", FailureReason);
      if (Survey)
        SurveyStatus[L] = "rejected";
      continue;
    }

    // The kernel duplicates the loop's branches, and the guard and the
    // kernel exit add some.
    unsigned Added = 3;
    for (BasicBlock *BB : P->Blocks)
      if (BB->getTerminator()->getNumSuccessors() > 0)
        ++Added;
    if (Branches + Added > MaxFunctionBranches && !Settings.Force) {
      missed(L, "TooManyBranches",
             "function branch budget: the function could run out of branch "
             "registers");
      if (Survey)
        SurveyStatus[L] = "fn-branch-budget";
      continue;
    }
    Branches += Added;

    for (PipelinedBranch &PB : P->Branches)
      PB.Queue = NextQueue++;
    ORE->emit([&]() {
      OptimizationRemark R(DEBUG_TYPE, "Pipelined", L->getStartLoc(),
                           L->getHeader());
      R << "computing " << ore::NV("Branches", unsigned(P->Branches.size()))
        << " branch condition(s) up to "
        << ore::NV("Distance", P->maxDistance()) << " iterations ahead";
      if (Annotated)
        R << " in function " << ore::NV("Function", F.getName())
          << ", loop " << ore::NV("Loop", loopName(*L))
          << "; requested distance "
          << ore::NV("RequestedDistance", P->Speculative
                                              ? Settings.SpeculativeDistance
                                              : Settings.Distance)
          << ", effective distance "
          << ore::NV("EffectiveDistance", P->maxDistance())
          << ", force=" << ore::NV("Force", Settings.Force);
      return R;
    });
    if (Survey)
      SurveyStatus[L] = P->Speculative ? "pipelined-inplace" : "pipelined";
    Plans.push_back(std::move(*P));
  }
  if (Survey) {
    SmallPtrSet<const BranchInst *, 16> Pipelined;
    for (const LoopPlan &P : Plans)
      for (const PipelinedBranch &PB : P.Branches)
        Pipelined.insert(PB.Br);
    surveyFunction(F, SurveyStatus, Pipelined);
  }
  if (Plans.empty())
    return false;

  for (LoopPlan &P : Plans)
    materializeValues(P);
  for (LoopPlan &P : Plans) {
    if (P.Speculative) {
#ifndef NDEBUG
      size_t NumBlocks = F.size();
#endif
      transformLoopInPlace(P);
      // Pipelining in place adds and removes no block, so the dominator
      // tree and loop info the other plans rely on stay valid.
      assert(F.size() == NumBlocks &&
             "speculative pipelining changed the control flow");
      if (P.TripCount)
        ++NumToggleLoopsPipelined;
      else
        ++NumLoopsPipelinedSpeculatively;
    } else {
      transformLoop(P);
    }
    ++NumLoopsPipelined;
    NumBranchesPipelined += P.Branches.size();
    if (P.Pred != LoopPlan::PredKind::None)
      ++NumLoopsPipelinedWithPredLoads;
  }
#ifndef NDEBUG
  if (verifyFunction(F, &errs()))
    report_fatal_error("RISC-V branch condition pipelining produced invalid IR");
#endif
  return true;
}

INITIALIZE_PASS_BEGIN(RISCVBranchConditionPipelining, DEBUG_TYPE, PASS_NAME,
                      false, false)
INITIALIZE_PASS_DEPENDENCY(TargetPassConfig)
INITIALIZE_PASS_DEPENDENCY(DominatorTreeWrapperPass)
INITIALIZE_PASS_DEPENDENCY(LoopInfoWrapperPass)
INITIALIZE_PASS_DEPENDENCY(ScalarEvolutionWrapperPass)
INITIALIZE_PASS_DEPENDENCY(AAResultsWrapperPass)
INITIALIZE_PASS_DEPENDENCY(OptimizationRemarkEmitterWrapperPass)
INITIALIZE_PASS_END(RISCVBranchConditionPipelining, DEBUG_TYPE, PASS_NAME,
                    false, false)

FunctionPass *llvm::createRISCVBranchConditionPipeliningPass() {
  return new RISCVBranchConditionPipelining();
}
