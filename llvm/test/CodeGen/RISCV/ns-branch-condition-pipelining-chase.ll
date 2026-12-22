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
; RUN: llc -mtriple=riscv64 -O2 -riscv-ns-swp-speculative-distance=2 \
; RUN:   -stop-after=riscv-branch-condition-pipelining < %s \
; RUN:   | FileCheck %s --check-prefix=OFF
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -riscv-ns-swp-speculative-distance=2 -riscv-ns-swp-pred-load-distance=2 \
; RUN:   < %s | FileCheck %s --check-prefix=ASM
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 \
; RUN:   -stop-after=riscv-branch-condition-pipelining < %s \
; RUN:   | FileCheck %s --check-prefix=DEFAULT
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O2 < %s \
; RUN:   | FileCheck %s --check-prefix=DEFASM

; [Non-Spec] Chase recurrences (p = p->next) in loops without a trip count,
; computed ahead with predicated loads (Xnspload). A run-ahead copy of the
; chased pointer runs D steps ahead: D steps in the preheader, then one per
; iteration. D is 1 by default (-riscv-ns-swp-pred-load-distance, DEFAULT and
; DEFASM below); most checks use 2 to show the chain of steps. In a loop that runs exactly while the chased pointer is non-null,
; every load is predicated on the pointer it loads through (l*.nz); other
; chase loops are not pipelined yet (@child, @continues_on_null).
; Without Xnspload, or with -riscv-ns-disable-pred-loads, nothing changes (OFF).

; OFF-NOT: llvm.riscv.ns.pred.load
; OFF-NOT: llvm.riscv.ns.cond
; Only @mixed's counter compare, which loads nothing, is still pipelined.
; OFF-LABEL: define i32 @mixed(
; OFF-NOT: llvm.riscv.ns.pred.load

; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on the pointer it loads through (l*.nz; the loop runs while q is non-null), 2 iterations ahead
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on the pointer it loads through (l*.nz; the loop runs while q is non-null), 2 iterations ahead
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: it loads memory, but the loop chases no pointer (loops that scan memory are not pipelined yet)
; REMARK: remark: {{.*}}a store in the loop may change what its condition reads in a later iteration (no distance is safe)
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: it loads a type predicated loads do not support ('load')
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on the pointer it loads through (l*.nz; the loop runs while q is non-null), 2 iterations ahead
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: it loads through a pointer other than the chased one ('load')
; REMARK: remark: {{.*}}loop loop: computing ahead with predicated loads the conditions that load or chase pointers, each on the pointer it loads through (l*.nz; the loop runs while q is non-null), 2 iterations ahead
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: the loop does not run exactly while its chased pointer is non-null
; REMARK: remark: {{.*}}its condition cannot be computed ahead with predicated loads: the loop does not run exactly while its chased pointer is non-null
; Both of @store_on_chase_only's branches (only the full pipeline, not
; -stop-after, gives the pass the TBAA that separates the header's load):
; REMARK: remark: {{.*}}a store in the loop may change what its condition reads in a later iteration (no distance is safe)
; REMARK: remark: {{.*}}a store in the loop may change what its condition reads in a later iteration (no distance is safe)

; Two .nz steps in the preheader, each queuing a condition; the second one is
; the run-ahead copy's start. In the loop, one step, which is also the load of
; the condition two iterations ahead.
; CHECK-LABEL: define ptr @tail(
; CHECK:       entry:
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.init(i32 0)
; CHECK-NEXT:    %a.swp0 = getelementptr i8, ptr %head, i64 16
; CHECK-NEXT:    %0 = ptrtoint ptr %head to i64
; CHECK-NEXT:    %next.swp0 = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr align 8 %a.swp0, i64 %0)
; CHECK-NEXT:    %1 = ptrtoint ptr %next.swp0 to i64
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 32, i64 %1, i64 0)
; CHECK-NEXT:    %a.swp1 = getelementptr i8, ptr %next.swp0, i64 16
; CHECK-NEXT:    %2 = ptrtoint ptr %next.swp0 to i64
; CHECK-NEXT:    %next.swp1 = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr align 8 %a.swp1, i64 %2)
; CHECK-NEXT:    %3 = ptrtoint ptr %next.swp1 to i64
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 32, i64 %3, i64 0)
; CHECK-NEXT:    br label %loop
; CHECK:       loop:
; CHECK-NEXT:    %q.ahead = phi ptr [ %next.swp1, %entry ], [ %next.ahead, %loop ]
; CHECK-NEXT:    %q = phi ptr [ %head, %entry ], [ %next, %loop ]
; CHECK-NEXT:    %a = getelementptr inbounds i8, ptr %q, i64 16
; CHECK-NEXT:    %next = load ptr, ptr %a, align 8
; CHECK-NEXT:    %a.ahead = getelementptr i8, ptr %q.ahead, i64 16
; CHECK-NEXT:    %4 = ptrtoint ptr %q.ahead to i64
; CHECK-NEXT:    %next.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr align 8 %a.ahead, i64 %4)
; CHECK-NEXT:    %5 = ptrtoint ptr %next.ahead to i64
; CHECK-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 32, i64 %5, i64 0)
; CHECK-NEXT:    %6 = call i1 @llvm.riscv.ns.cond.pop(i32 0)
; CHECK-NEXT:    br i1 %6, label %exit, label %loop

; At the default distance, 1, one step in the preheader: the hand-pipelined
; tail_p1 of the gem5 tests.
; DEFAULT-LABEL: define ptr @tail(
; DEFAULT:       entry:
; DEFAULT-NEXT:    call void @llvm.riscv.ns.cond.init(i32 0)
; DEFAULT-NEXT:    %a.swp0 = getelementptr i8, ptr %head, i64 16
; DEFAULT-NEXT:    %0 = ptrtoint ptr %head to i64
; DEFAULT-NEXT:    %next.swp0 = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr align 8 %a.swp0, i64 %0)
; DEFAULT-NEXT:    %1 = ptrtoint ptr %next.swp0 to i64
; DEFAULT-NEXT:    call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 32, i64 %1, i64 0)
; DEFAULT-NEXT:    br label %loop
; DEFAULT:       loop:
; DEFAULT-NEXT:    %q.ahead = phi ptr [ %next.swp0, %entry ], [ %next.ahead, %loop ]
; DEFASM-LABEL: tail:
; DEFASM:         ld.nz [[A:a[0-9]]], 16(a0)
; DEFASM-NEXT:    bmovc_bne [[B:b[0-9]+]], [[A]], zero
; DEFASM-NEXT:  .LBB0_1:
; DEFASM-NEXT:    # =>This Inner Loop Header: Depth=1
; DEFASM-NEXT:    mv {{a[0-9]}}, a0
; DEFASM-NEXT:    ld.nz [[A]], 16([[A]])
; DEFASM-NEXT:    ld a0, 16(a0)
; DEFASM-NEXT:    bmovc_bne [[B]], [[A]], zero
; DEFASM-NEXT:  .Lns_q_0:
; DEFASM-NEXT:    pb [[B]]

; The assembly is the hand-pipelined tail_p2 of the gem5 tests.
; ASM-LABEL: tail:
; ASM:         ld.nz [[A1:a[0-9]]], 16(a0)
; ASM-NEXT:    bmovc_bne [[B:b[0-9]+]], [[A1]], zero
; ASM-NEXT:    ld.nz [[A:a[0-9]]], 16([[A1]])
; ASM-NEXT:    bmovc_bne [[B]], [[A]], zero
; ASM-NEXT:  .LBB0_1:
; ASM-NEXT:    # =>This Inner Loop Header: Depth=1
; ASM-NEXT:    mv [[Q:a[0-9]]], a0
; ASM-NEXT:    ld.nz [[A]], 16([[A]])
; ASM-NEXT:    ld a0, 16(a0)
; ASM-NEXT:    bmovc_bne [[B]], [[A]], zero
; ASM-NEXT:  .Lns_q_0:
; ASM-NEXT:    pb [[B]]
; dijkstra's walk to the end of a list.
define ptr @tail(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret ptr %q
}

; One run-ahead copy: the header's field load is predicated on it, and the
; latch's condition load is its step.
; CHECK-LABEL: define i32 @two_branches(
; CHECK:       loop:
; CHECK-NEXT:    %q.ahead = phi ptr [ %next.swp1, %entry ], [ %next.ahead, %latch ]
; CHECK-NOT:   .ahead = phi
; CHECK:         %va.ahead = getelementptr i8, ptr %q.ahead, i64 8
; CHECK-NEXT:    [[P:%.*]] = ptrtoint ptr %q.ahead to i64
; CHECK-NEXT:    %v.ahead = call i32 @llvm.riscv.ns.pred.load.i32.i64(ptr align 4 %va.ahead, i64 [[P]])
; CHECK:         call void @llvm.riscv.ns.cond.push.i64(i32 0, i32 38,
; CHECK:       latch:
; CHECK:         %a.ahead = getelementptr i8, ptr %q.ahead, i64 16
; CHECK-NEXT:    [[P2:%.*]] = ptrtoint ptr %q.ahead to i64
; CHECK-NEXT:    %next.ahead = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr align 8 %a.ahead, i64 [[P2]])
; CHECK:         call void @llvm.riscv.ns.cond.push.i64(i32 1, i32 32,
; Two branches read the chase: a field compare in the header and the walk at
; the latch. One run-ahead copy serves both.
define i32 @two_branches(ptr %head, i32 %k) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %n = phi i32 [ 0, %entry ], [ %n.next, %latch ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i32, ptr %va, align 4
  %big = icmp sgt i32 %v, %k
  br i1 %big, label %then, label %latch
then:
  %n1 = add i32 %n, 1
  br label %latch
latch:
  %n.next = phi i32 [ %n1, %then ], [ %n, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret i32 %n.next
}

; A scan: the condition loads, but nothing is chased.
define ptr @scan(ptr %s) {
entry:
  br label %loop
loop:
  %p = phi ptr [ %s, %entry ], [ %p.next, %loop ]
  %c = load i8, ptr %p, align 1
  %p.next = getelementptr inbounds i8, ptr %p, i64 1
  %z = icmp eq i8 %c, 0
  br i1 %z, label %exit, label %loop
exit:
  ret ptr %p
}

; CHECK-LABEL: define ptr @store_may_clobber(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret ptr
; A store in the loop that may write a next pointer the run-ahead copy reads.
define ptr @store_may_clobber(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %loop ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  store i32 0, ptr %va, align 4
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret ptr %q
}

; The float compare is not computed ahead; the walk at the latch is.
; CHECK-LABEL: define i32 @float_field(
; CHECK-NOT:     fcmp {{.*}}.swp
; CHECK:         call ptr @llvm.riscv.ns.pred.load.p0.i64
; CHECK:         ret i32
; A condition on a float field: no predicated load of a float.
define i32 @float_field(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %n = phi i32 [ 0, %entry ], [ %n.next, %latch ]
  %fa = getelementptr inbounds i8, ptr %q, i64 8
  %f = load float, ptr %fa, align 4
  %small = fcmp olt float %f, 1.0
  br i1 %small, label %then, label %latch
then:
  %n1 = add i32 %n, 1
  br label %latch
latch:
  %n.next = phi i32 [ %n1, %then ], [ %n, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret i32 %n.next
}

@g = global i32 0

; The header's compare also loads a global, not through the chased pointer,
; so .nz cannot predicate it; the walk at the latch is still computed ahead.
; CHECK-LABEL: define i32 @other_pointer(
; CHECK-NOT:     icmp sgt {{.*}}.swp
; CHECK:         call ptr @llvm.riscv.ns.pred.load.p0.i64
; CHECK:         ret i32
define i32 @other_pointer(ptr %head) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %n = phi i32 [ 0, %entry ], [ %n.next, %latch ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i32, ptr %va, align 4
  %gv = load i32, ptr @g, align 4
  %big = icmp sgt i32 %v, %gv
  br i1 %big, label %then, label %latch
then:
  %n1 = add i32 %n, 1
  br label %latch
latch:
  %n.next = phi i32 [ %n1, %then ], [ %n, %loop ]
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret i32 %n.next
}

; lout's Child(): up a chain of parent links while the object is a LINK. The
; loop does not stop at a null pointer, so a non-null pointer does not mean
; its iteration runs: not pipelined.
; CHECK-LABEL: define ptr @child(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret ptr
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

; It continues while the next pointer is null, so a null pointer does not
; mean the loop stopped: not pipelined.
; CHECK-LABEL: define ptr @continues_on_null(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret ptr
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

; Only the branches that need predicated loads are limited to their distance:
; the counter's compare is queued 4 iterations ahead (the speculative
; distance), the walk 1.
; DEFAULT-LABEL: define i32 @mixed(
; DEFAULT:         call void @llvm.riscv.ns.cond.push.i64(i32 0,
; DEFAULT:         call void @llvm.riscv.ns.cond.push.i64(i32 1,
; DEFAULT-COUNT-3: call void @llvm.riscv.ns.cond.push.i64(i32 0,
; DEFAULT-NOT:     call void @llvm.riscv.ns.cond.push
; DEFAULT:       loop:
; DEFAULT-NEXT:    %q.ahead = phi ptr [ %next.swp0, %entry ], [ %next.ahead, %latch ]
define i32 @mixed(ptr %head, i32 %n) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %i = phi i32 [ 0, %entry ], [ %i.next, %latch ]
  %c = phi i32 [ 0, %entry ], [ %c.next, %latch ]
  %lt = icmp slt i32 %i, %n
  br i1 %lt, label %then, label %latch
then:
  %c1 = add i32 %c, 1
  br label %latch
latch:
  %c.next = phi i32 [ %c1, %then ], [ %c, %loop ]
  %i.next = add i32 %i, 1
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret i32 %c.next
}

; The store may write the next pointers the run-ahead copy loads (TBAA only
; separates it from the header's field load): neither the walk nor the
; header's condition, which reads the chase, is computed ahead.
; CHECK-LABEL: define i32 @store_on_chase_only(
; CHECK-NOT:     llvm.riscv.ns
; CHECK:         ret i32
define i32 @store_on_chase_only(ptr %head, i32 %k, ptr %other) {
entry:
  br label %loop
loop:
  %q = phi ptr [ %head, %entry ], [ %next, %latch ]
  %n = phi i32 [ 0, %entry ], [ %n.next, %latch ]
  %va = getelementptr inbounds i8, ptr %q, i64 8
  %v = load i32, ptr %va, align 4, !tbaa !2
  %big = icmp sgt i32 %v, %k
  br i1 %big, label %then, label %latch
then:
  %n1 = add i32 %n, 1
  br label %latch
latch:
  %n.next = phi i32 [ %n1, %then ], [ %n, %loop ]
  store ptr null, ptr %other, align 8, !tbaa !4
  %a = getelementptr inbounds i8, ptr %q, i64 16
  %next = load ptr, ptr %a, align 8, !tbaa !4
  %end = icmp eq ptr %next, null
  br i1 %end, label %exit, label %loop
exit:
  ret i32 %n.next
}

!0 = !{!"tbaa root"}
!1 = !{!"int", !0, i64 0}
!2 = !{!1, !1, i64 0}
!3 = !{!"any pointer", !0, i64 0}
!4 = !{!3, !3, i64 0}
