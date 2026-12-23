; RUN: llc -mtriple=riscv64 -O2 -verify-machineinstrs < %s | FileCheck %s

; A hardware loop's exit falls through to the next block. analyzeBranch gives
; up on PseudoLoopEnd followed by PseudoBR, so block placement leaves the
; PseudoBR in place even when its target is the next block. RISCVExpandPseudo
; removes it instead of expanding it into a setup pair and a PB that only
; jumps to the next instruction.

define void @two_loops(ptr %p, ptr %q, i64 %n, i64 %m) {
; CHECK-LABEL: two_loops:
; CHECK-NOT:     .Lns_j_
; Both loops' count pushes are hoisted to the entry with their setups
; (-riscv-ns-hoist-push-after-target).
; CHECK:         bmovc_loop [[L1:b[0-9]+]], -1(a2)
; CHECK:         bmovc_loop [[L2:b[0-9]+]], -1(a3)
; CHECK:       .Lns_loop_{{[0-9]+}}:
; CHECK-NEXT:    pb [[L1]]
; The first loop's exit falls through to %mid, with no jump in between.
; CHECK-NEXT:  # %mid
; CHECK-NEXT:  .Lns_bge_{{[0-9]+}}:
; CHECK-NEXT:    pb
; CHECK:       .Lns_loop_{{[0-9]+}}:
; CHECK-NEXT:    pb [[L2]]
; CHECK-NOT:     .Lns_j_
; CHECK:       .Lfunc_end0:
entry:
  %g1 = icmp sgt i64 %n, 0
  br i1 %g1, label %loop1, label %mid
loop1:
  %i = phi i64 [ 0, %entry ], [ %i.next, %loop1 ]
  %a = getelementptr inbounds i64, ptr %p, i64 %i
  store i64 %i, ptr %a
  %i.next = add nuw nsw i64 %i, 1
  %c1 = icmp eq i64 %i.next, %n
  br i1 %c1, label %mid, label %loop1
mid:
  %g2 = icmp sgt i64 %m, 0
  br i1 %g2, label %loop2, label %exit
loop2:
  %j = phi i64 [ 0, %mid ], [ %j.next, %loop2 ]
  %b = getelementptr inbounds i64, ptr %q, i64 %j
  store i64 %j, ptr %b
  %j.next = add nuw nsw i64 %j, 1
  %c2 = icmp eq i64 %j.next, %m
  br i1 %c2, label %exit, label %loop2
exit:
  ret void
}
