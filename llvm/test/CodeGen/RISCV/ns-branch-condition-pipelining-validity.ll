; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -riscv-ns-swp-speculative-distance=2 -riscv-ns-swp-pred-load-distance=2 \
; RUN:   -stop-after=riscv-branch-condition-pipelining < %s | FileCheck %s
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -riscv-ns-swp-speculative-distance=2 -riscv-ns-swp-pred-load-distance=2 \
; RUN:   -pass-remarks-missed=riscv-branch-condition-pipelining \
; RUN:   -pass-remarks-analysis=riscv-branch-condition-pipelining \
; RUN:   -o /dev/null < %s 2>&1 | FileCheck %s --check-prefix=REMARK
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -riscv-ns-swp-speculative-distance=2 -riscv-ns-disable-pred-loads \
; RUN:   -stop-after=riscv-branch-condition-pipelining < %s \
; RUN:   | FileCheck %s --check-prefix=OFF
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -stop-after=riscv-branch-condition-pipelining < %s \
; RUN:   | FileCheck %s --check-prefix=DEFAULT

; [Non-Spec] Chase loops that do not run exactly while the chased pointer is
; non-null: every load computed ahead is predicated on a validity bit,
; v(0) = 1 and v(J+1) = v(J) & (the latch continues in iteration J), carried
; by a run-ahead phi next to the chase's, from the latch's condition computed
; ahead. Iteration 0 always runs, so its loads are predicated on true. The
; distance is 1 by default (DEFAULT below); most checks use 2 to show the bit
; carried through the preheader.

; OFF-NOT: llvm.riscv.ns.pred.load
; OFF-NOT: llvm.riscv.ns.cond

; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on a validity bit carried from the latch's condition, 2 iterations ahead
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on a validity bit carried from the latch's condition, 2 iterations ahead
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on a validity bit carried from the latch's condition, 2 iterations ahead
; REMARK: remark: {{.*}}its condition cannot be computed ahead: it depends on 'freeze', which cannot be computed again for a later iteration
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: the loop does not run exactly while its chased pointer is non-null, and its latch's condition, which a validity bit needs, cannot be computed ahead
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: the loop does not run exactly while its chased pointer is non-null, and its latch's condition, which a validity bit needs, cannot be computed ahead
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on a validity bit carried from the latch's condition, 2 iterations ahead
; REMARK: remark: {{.*}}a store in the loop may change what its condition reads in a later iteration (no distance is safe)
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on a validity bit carried from the latch's condition, 2 iterations ahead

; The loop exits when the latch's condition is true, so it continues while
; it is false.
; CHECK-LABEL: define i64 @circular(
; CHECK:       loop.preheader:
; CHECK:         %next.swp0 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.swp0, i1 true)
; CHECK-NEXT:    %done.swp0 = icmp eq ptr %next.swp0, %sentinel
; CHECK-NEXT:    [[C0:%.*]] = xor i1 %done.swp0, true
; CHECK-NEXT:    %valid.swp1 = and i1 true, [[C0]]
; CHECK:         %next.swp1 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.swp1, i1 %valid.swp1)
; CHECK-NEXT:    %done.swp1 = icmp eq ptr %next.swp1, %sentinel
; CHECK-NEXT:    [[C1:%.*]] = xor i1 %done.swp1, true
; CHECK-NEXT:    %valid.swp2 = and i1 %valid.swp1, [[C1]]
; CHECK:       loop:
; CHECK-NEXT:    %valid.ahead = phi i1 [ %valid.swp2, %loop.preheader ], [ %valid.next, %loop ]
; CHECK-NEXT:    %l.ahead = phi ptr [ %next.swp1, %loop.preheader ], [ %next.ahead, %loop ]
; CHECK:         %na.ahead = getelementptr i8, ptr %l.ahead, i64 32
; CHECK-NEXT:    %next.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.ahead, i1 %valid.ahead)
; CHECK-NEXT:    %done.ahead = icmp eq ptr %next.ahead, %sentinel
; CHECK-NEXT:    [[C:%.*]] = xor i1 %done.ahead, true
; CHECK-NEXT:    %valid.next = and i1 %valid.ahead, [[C]]
; CHECK:         call i1 @llvm.riscv.ns.cond.pop(i32 0)
; lout's SearchSym shape: a circular list that ends at its sentinel, not at
; NULL, so l->next can be non-null in iterations that never run.
define i64 @circular(ptr %sentinel) {
entry:
  %fa = getelementptr inbounds i8, ptr %sentinel, i64 32
  %first = load ptr, ptr %fa, align 8
  %e0 = icmp eq ptr %first, %sentinel
  br i1 %e0, label %exit, label %loop
loop:
  %l = phi ptr [ %first, %entry ], [ %next, %loop ]
  %s = phi i64 [ 0, %entry ], [ %s.next, %loop ]
  %ca = getelementptr inbounds i8, ptr %l, i64 48
  %c = load ptr, ptr %ca, align 8
  %lena = getelementptr inbounds i8, ptr %c, i64 8
  %len = load i64, ptr %lena, align 8
  %s.next = add i64 %s, %len
  %na = getelementptr inbounds i8, ptr %l, i64 32
  %next = load ptr, ptr %na, align 8
  %done = icmp eq ptr %next, %sentinel
  br i1 %done, label %exit, label %loop
exit:
  %r = phi i64 [ 0, %entry ], [ %s.next, %loop ]
  ret i64 %r
}

; M2's find_pD: two loads per step (the next node, then its key), both on the
; bit; the loop continues while the latch's condition is true.
; CHECK-LABEL: define ptr @find(
; CHECK:       loop.preheader:
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.init(i32 0)
; CHECK-NEXT:    %na.swp0 = getelementptr i8, ptr %p0, i64 40
; CHECK-NEXT:    %n.swp0 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.swp0, i1 true)
; CHECK-NEXT:    %ka.swp0 = getelementptr i8, ptr %n.swp0, i64 8
; CHECK-NEXT:    %k.swp0 = call i64 @llvm.riscv.ns.pred.load.i64.i1(ptr align 8 %ka.swp0, i1 true)
; CHECK-NEXT:    %more.swp0 = icmp ne i64 %k.swp0, %key
; CHECK-NEXT:    %valid.swp1 = and i1 true, %more.swp0
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 33, i64 %k.swp0, i64 %key)
; CHECK-NEXT:    %na.swp1 = getelementptr i8, ptr %n.swp0, i64 40
; CHECK-NEXT:    %n.swp1 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.swp1, i1 %valid.swp1)
; CHECK-NEXT:    %ka.swp1 = getelementptr i8, ptr %n.swp1, i64 8
; CHECK-NEXT:    %k.swp1 = call i64 @llvm.riscv.ns.pred.load.i64.i1(ptr align 8 %ka.swp1, i1 %valid.swp1)
; CHECK-NEXT:    %more.swp1 = icmp ne i64 %k.swp1, %key
; CHECK-NEXT:    %valid.swp2 = and i1 %valid.swp1, %more.swp1
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 33, i64 %k.swp1, i64 %key)
; CHECK-NEXT:    br label %loop
; CHECK:       loop:
; CHECK-NEXT:    %valid.ahead = phi i1 [ %valid.swp2, %loop.preheader ], [ %valid.next, %loop ]
; CHECK-NEXT:    %p.ahead = phi ptr [ %n.swp1, %loop.preheader ], [ %n.ahead, %loop ]
; CHECK-NEXT:    %p = phi ptr [ %n, %loop ], [ %p0, %loop.preheader ]
; CHECK-NEXT:    %na = getelementptr inbounds i8, ptr %p, i64 40
; CHECK-NEXT:    %n = load ptr, ptr %na, align 8
; CHECK-NEXT:    %na.ahead = getelementptr i8, ptr %p.ahead, i64 40
; CHECK-NEXT:    %n.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.ahead, i1 %valid.ahead)
; CHECK-NEXT:    %ka.ahead = getelementptr i8, ptr %n.ahead, i64 8
; CHECK-NEXT:    %k.ahead = call i64 @llvm.riscv.ns.pred.load.i64.i1(ptr align 8 %ka.ahead, i1 %valid.ahead)
; CHECK-NEXT:    %more.ahead = icmp ne i64 %k.ahead, %key
; CHECK-NEXT:    %valid.next = and i1 %valid.ahead, %more.ahead
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 33, i64 %k.ahead, i64 %key)
; CHECK-NEXT:    [[POP:%.*]] = call i1 @llvm.riscv.ns.cond.pop(i32 0)
; CHECK-NEXT:    br i1 [[POP]], label %loop, label %exit.loopexit
; At the default distance, 1: iteration 0's condition in the preheader, its
; bit the start of the run-ahead one.
; DEFAULT-LABEL: define ptr @find(
; DEFAULT:       loop.preheader:
; DEFAULT-NEXT:    call void @llvm.riscv.ns.cond.init(i32 0)
; DEFAULT-NEXT:    %na.swp0 = getelementptr i8, ptr %p0, i64 40
; DEFAULT-NEXT:    %n.swp0 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.swp0, i1 true)
; DEFAULT-NEXT:    %ka.swp0 = getelementptr i8, ptr %n.swp0, i64 8
; DEFAULT-NEXT:    %k.swp0 = call i64 @llvm.riscv.ns.pred.load.i64.i1(ptr align 8 %ka.swp0, i1 true)
; DEFAULT-NEXT:    %more.swp0 = icmp ne i64 %k.swp0, %key
; DEFAULT-NEXT:    %valid.swp1 = and i1 true, %more.swp0
; DEFAULT-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 33, i64 %k.swp0, i64 %key)
; DEFAULT-NEXT:    br label %loop
; DEFAULT:       loop:
; DEFAULT-NEXT:    %valid.ahead = phi i1 [ %valid.swp1, %loop.preheader ], [ %valid.next, %loop ]
; DEFAULT-NEXT:    %p.ahead = phi ptr [ %n.swp0, %loop.preheader ], [ %n.ahead, %loop ]
; DEFAULT:         %n.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %na.ahead, i1 %valid.ahead)
; DEFAULT:         %k.ahead = call i64 @llvm.riscv.ns.pred.load.i64.i1(ptr align 8 %ka.ahead, i1 %valid.ahead)
; DEFAULT-NEXT:    %more.ahead = icmp ne i64 %k.ahead, %key
; DEFAULT-NEXT:    %valid.next = and i1 %valid.ahead, %more.ahead
; A key search, rotated: each iteration loads the next node and its key.
define ptr @find(ptr %p0, i64 %key) {
entry:
  %k0a = getelementptr inbounds i8, ptr %p0, i64 8
  %k0 = load i64, ptr %k0a, align 8
  %hit0 = icmp eq i64 %k0, %key
  br i1 %hit0, label %exit, label %loop
loop:
  %p = phi ptr [ %p0, %entry ], [ %n, %loop ]
  %na = getelementptr inbounds i8, ptr %p, i64 40
  %n = load ptr, ptr %na, align 8
  %ka = getelementptr inbounds i8, ptr %n, i64 8
  %k = load i64, ptr %ka, align 8
  %more = icmp ne i64 %k, %key
  br i1 %more, label %loop, label %exit
exit:
  %r = phi ptr [ %p0, %entry ], [ %n, %loop ]
  ret ptr %r
}

; CHECK-LABEL: define ptr @child(
; CHECK:       loop:
; CHECK-NEXT:    %valid.ahead = phi i1
; CHECK-NEXT:    %y.pn.ahead = phi ptr
; CHECK:         %y.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %ya.ahead, i1 %valid.ahead)
; CHECK:         %t.ahead = call i8 @llvm.riscv.ns.pred.load.i8.i1(ptr align 8 %ta.ahead, i1 %valid.ahead)
; CHECK-NEXT:    %islink.ahead = icmp eq i8 %t.ahead, 0
; CHECK-NEXT:    %valid.next = and i1 %valid.ahead, %islink.ahead
; lout's Child(): up a chain of parent links while the object is a LINK.
define ptr @child(ptr %link) {
entry:
  br label %loop
loop:
  %y.pn = phi ptr [ %link, %entry ], [ %y, %loop ]
  %ya = getelementptr inbounds i8, ptr %y.pn, i64 16
  %y = load ptr, ptr %ya, align 8
  %ta = getelementptr inbounds i8, ptr %y, i64 32
  %t = load i8, ptr %ta, align 8
  %islink = icmp eq i8 %t, 0
  br i1 %islink, label %loop, label %exit
exit:
  ret ptr %y
}

; CHECK-LABEL: define i32 @no_latch(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret i32
; The latch's condition cannot be computed ahead (freeze is not cloned), so
; there is no validity bit for the header's chase condition either.
define i32 @no_latch(ptr %head, i64 %k) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %n = phi i32 [ 0, %entry ], [ %n.next, %latch ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i64, ptr %va, align 8
  %big = icmp sgt i64 %v, %k
  br i1 %big, label %then, label %latch
then:
  %n1 = add i32 %n, 1
  br label %latch
latch:
  %n.next = phi i32 [ %n1, %then ], [ %n, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %f = freeze ptr %next
  %done = icmp eq ptr %f, %head
  br i1 %done, label %exit, label %loop
exit:
  ret i32 %n.next
}

; CHECK-LABEL: define ptr @float_latch(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret ptr
; The latch loads a float: no predicated load of it, so no validity bit.
define ptr @float_latch(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %fa = getelementptr inbounds i8, ptr %next, i64 8
  %f = load float, ptr %fa, align 4
  %more = fcmp olt float %f, 1.0
  br i1 %more, label %loop, label %exit
exit:
  ret ptr %next
}

; The latch tests a field of the current node, so no condition loads the next
; pointer: the run-ahead copy takes its own step at the latch, predicated on
; the bit of the iteration it belongs to (step 1 in the preheader: true).
; CHECK-LABEL: define ptr @next_not_in_slice(
; CHECK:         %q.swp1 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 {{%.*}}, i1 true)
; CHECK:         %q.swp2 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 {{%.*}}, i1 %valid.swp1)
; CHECK:       loop:
; CHECK-NEXT:    %valid.ahead = phi i1 [ %valid.swp2, %entry ], [ %valid.next, %loop ]
; CHECK-NEXT:    %q.ahead = phi ptr [ %q.swp2, %entry ], [ %q.ahead.next, %loop ]
; CHECK:         %v.ahead = call i32 @llvm.riscv.ns.pred.load.i32.i1(ptr align 4 %va.ahead, i1 %valid.ahead)
; CHECK:         [[A:%.*]] = getelementptr i8, ptr %q.ahead, i64 16
; CHECK-NEXT:    %q.ahead.next = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 [[A]], i1 %valid.ahead)
define ptr @next_not_in_slice(ptr %head, i32 %k) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i32, ptr %va, align 4, !tbaa !2
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8, !tbaa !4
  %more = icmp ne i32 %v, %k
  br i1 %more, label %loop, label %exit
exit:
  ret ptr %q
}

; The store may write the next pointers the run-ahead copy loads (TBAA only
; separates it from the condition's own load): nothing is computed ahead.
; CHECK-LABEL: define ptr @store_on_chase_only(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret ptr
define ptr @store_on_chase_only(ptr %head, i32 %k, ptr %other) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i32, ptr %va, align 4, !tbaa !2
  store ptr null, ptr %other, align 8, !tbaa !4
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8, !tbaa !4
  %more = icmp ne i32 %v, %k
  br i1 %more, label %loop, label %exit
exit:
  ret ptr %q
}

; It continues while the next pointer is null, so a null pointer does not
; mean the loop stopped: a validity bit, not .nz.
; CHECK-LABEL: define ptr @continues_on_null(
; CHECK:         %next.swp1 = call ptr @llvm.riscv.ns.pred.load.p0.i1(ptr align 8 %a.swp1, i1 %valid.swp1)
; CHECK:         %valid.next = and i1 %valid.ahead, %isnull.ahead
define ptr @continues_on_null(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %isnull = icmp eq ptr %next, null
  br i1 %isnull, label %loop, label %exit
exit:
  ret ptr %next
}

!0 = !{!"tbaa root"}
!1 = !{!"int", !0, i64 0}
!2 = !{!1, !1, i64 0}
!3 = !{!"any pointer", !0, i64 0}
!4 = !{!3, !3, i64 0}
