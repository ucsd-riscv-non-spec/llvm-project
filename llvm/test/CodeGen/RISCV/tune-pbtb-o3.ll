; RUN: llc -mtriple=riscv64 -mattr=+c -O2 < %s | FileCheck %s

; -mtune=pbtb-o3 aligns functions and loop headers to the 16-byte blocks the
; gem5 O3 core fetches. Generic tuning leaves both at the minimum.

; CHECK:        .p2align 4
; CHECK-NEXT:   .type tuned,@function
; CHECK-LABEL:  tuned:
; CHECK:        .p2align 4
; CHECK-NEXT: .LBB0_2: # %loop
define i32 @tuned(ptr %a, i32 %n) "tune-cpu"="pbtb-o3" {
entry:
  %cmp = icmp sgt i32 %n, 0
  br i1 %cmp, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %i.next, %loop ]
  %s = phi i32 [ 0, %entry ], [ %s.next, %loop ]
  %p = getelementptr inbounds i32, ptr %a, i32 %i
  %v = load i32, ptr %p
  %s.next = add i32 %s, %v
  %i.next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %i.next, %n
  br i1 %done, label %exit, label %loop
exit:
  %r = phi i32 [ 0, %entry ], [ %s.next, %loop ]
  ret i32 %r
}

; CHECK:        .p2align 1
; CHECK-NEXT:   .type generic,@function
; CHECK-LABEL:  generic:
; CHECK-NOT:    .p2align
; CHECK:      .LBB1_2: # %loop
define i32 @generic(ptr %a, i32 %n) {
entry:
  %cmp = icmp sgt i32 %n, 0
  br i1 %cmp, label %loop, label %exit
loop:
  %i = phi i32 [ 0, %entry ], [ %i.next, %loop ]
  %s = phi i32 [ 0, %entry ], [ %s.next, %loop ]
  %p = getelementptr inbounds i32, ptr %a, i32 %i
  %v = load i32, ptr %p
  %s.next = add i32 %s, %v
  %i.next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %i.next, %n
  br i1 %done, label %exit, label %loop
exit:
  %r = phi i32 [ 0, %entry ], [ %s.next, %loop ]
  ret i32 %r
}
