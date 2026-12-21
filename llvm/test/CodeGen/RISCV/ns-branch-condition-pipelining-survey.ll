; RUN: rm -f %t.survey %t.disabled
; RUN: llc -mtriple=riscv64 -O2 -riscv-ns-swp-survey=%t.survey < %s \
; RUN:   -o %t.with.s
; RUN: llc -mtriple=riscv64 -O2 < %s -o %t.without.s
; RUN: diff %t.with.s %t.without.s
; RUN: FileCheck %s --input-file=%t.survey
; A second compile appends to the same file.
; RUN: llc -mtriple=riscv64 -O2 -riscv-ns-swp-max-function-branches=1 \
; RUN:   -riscv-ns-swp-survey=%t.survey < %s -o /dev/null
; RUN: FileCheck %s --input-file=%t.survey --check-prefixes=CHECK,BUDGET
; RUN: llc -mtriple=riscv64 -O2 -riscv-ns-disable-software-pipelining \
; RUN:   -riscv-ns-swp-survey=%t.disabled < %s -o /dev/null
; RUN: FileCheck %s --input-file=%t.disabled --check-prefix=DISABLED

; Tests -riscv-ns-swp-survey: one F record per function with loops, one L
; record per loop and one B record per conditional branch in it, each listing
; every reason found, evaluated as if every opt-in feature were on. The
; generated code must not change. FileCheck matches the tab-separated fields
; with single spaces. ns-docs/swp-survey.md describes the records and tags.

source_filename = "survey.c"

; for (i = 0; i < n; ++i) if (a[i] > 0) a[i] += 1;
; A trip count and a condition on a load: pipelined.
; CHECK:      F survey.c inc_pos {{[0-9]+}}
; CHECK-NEXT: L survey.c inc_pos loop - 0 0 depth=1,size={{[0-9]+}},status=pipelined,stores=1,tc
; CHECK-NEXT: B survey.c inc_pos loop - 0 0 ld-affine,pipelined,slice=3
; CHECK-NEXT: B survey.c inc_pos loop - 0 0 latch-counted,slice=2
define void @inc_pos(ptr %a, i64 %n) {
entry:
  %guard = icmp sgt i64 %n, 0
  br i1 %guard, label %ph, label %exit

ph:
  br label %loop

loop:
  %i = phi i64 [ 0, %ph ], [ %i.next, %latch ]
  %p = getelementptr inbounds i32, ptr %a, i64 %i
  %v = load i32, ptr %p
  %c = icmp sgt i32 %v, 0
  br i1 %c, label %then, label %latch

then:
  %v1 = add i32 %v, 1
  store i32 %v1, ptr %p
  br label %latch

latch:
  %i.next = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i.next, %n
  br i1 %done, label %exit, label %loop

exit:
  ret void
}

; for (; p; p = p->next) c += p->key == k;
; No trip count, and both conditions load through the pointer being chased.
; CHECK:      F survey.c count_key {{[0-9]+}}
; CHECK-NEXT: L survey.c count_key loop - 0 0 depth=1,no-tc,size={{[0-9]+}},status=rejected
; CHECK-NEXT: B survey.c count_key loop - 0 0 ld-chase,rec-chase,recld-chase,slice=3
; CHECK-NEXT: B survey.c count_key loop - 0 0 latch,ld-chase,rec-chase,recld-chase,slice=2
define i64 @count_key(ptr %head, i64 %k) {
entry:
  %empty = icmp eq ptr %head, null
  br i1 %empty, label %exit, label %ph

ph:
  br label %loop

loop:
  %p = phi ptr [ %head, %ph ], [ %next, %latch ]
  %c = phi i64 [ 0, %ph ], [ %c.next, %latch ]
  %kp = getelementptr inbounds i8, ptr %p, i64 8
  %key = load i64, ptr %kp
  %hit = icmp eq i64 %key, %k
  br i1 %hit, label %then, label %latch

then:
  %c1 = add i64 %c, 1
  br label %latch

latch:
  %c.next = phi i64 [ %c1, %then ], [ %c, %loop ]
  %next = load ptr, ptr %p
  %more = icmp ne ptr %next, null
  br i1 %more, label %loop, label %exit

exit:
  %r = phi i64 [ 0, %entry ], [ %c.next, %latch ]
  ret i64 %r
}

; do n++; while ((x &= x - 1) != 0);
; No trip count, and a recurrence without loads. The locations come from the
; debug info.
; CHECK:      F survey.c bit_count {{[0-9]+}}
; CHECK-NEXT: L survey.c bit_count loop survey.c 42 3 depth=1,no-tc,size={{[0-9]+}},status=rejected
; CHECK-NEXT: B survey.c bit_count loop survey.c 43 12 latch,rec-pure,slice=3
define i32 @bit_count(i64 %x) !dbg !3 {
entry:
  %zero = icmp eq i64 %x, 0
  br i1 %zero, label %exit, label %ph

ph:
  br label %loop, !dbg !5

loop:
  %v = phi i64 [ %x, %ph ], [ %v.next, %loop ]
  %n = phi i32 [ 0, %ph ], [ %n.next, %loop ]
  %n.next = add nuw nsw i32 %n, 1
  %m = add i64 %v, -1
  %v.next = and i64 %v, %m
  %more = icmp ne i64 %v.next, 0
  br i1 %more, label %loop, label %exit, !dbg !6

exit:
  %r = phi i32 [ 0, %entry ], [ %n.next, %loop ]
  ret i32 %r
}

declare void @g(i64)

; for (i = 0; i < n; ++i) if (a[i]) g(i);
; A call in the loop.
; CHECK:      F survey.c call_each {{[0-9]+}}
; CHECK-NEXT: L survey.c call_each loop - 0 0 call:g,depth=1,size={{[0-9]+}},status=rejected,tc
; CHECK-NEXT: B survey.c call_each loop - 0 0 ld-affine,slice=3
; CHECK-NEXT: B survey.c call_each loop - 0 0 latch-counted,slice=2
define void @call_each(ptr %a, i64 %n) {
entry:
  %guard = icmp sgt i64 %n, 0
  br i1 %guard, label %ph, label %exit

ph:
  br label %loop

loop:
  %i = phi i64 [ 0, %ph ], [ %i.next, %latch ]
  %p = getelementptr inbounds i32, ptr %a, i64 %i
  %v = load i32, ptr %p
  %c = icmp ne i32 %v, 0
  br i1 %c, label %then, label %latch

then:
  call void @g(i64 %i)
  br label %latch

latch:
  %i.next = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i.next, %n
  br i1 %done, label %exit, label %loop

exit:
  ret void
}

; for (i = 0; i < n; ++i) if (r[i]) for (j = 0; j < m; ++j) a[j] += r[i];
; The outer loop is not analyzed, but its own branches are still recorded.
; CHECK:      F survey.c nested {{[0-9]+}}
; CHECK-NEXT: L survey.c nested outer - 0 0 depth=1,not-innermost,status=rejected
; CHECK-NEXT: B survey.c nested outer - 0 0 unanalyzed
; CHECK-NEXT: B survey.c nested outer - 0 0 unanalyzed,latch
; CHECK-NEXT: L survey.c nested inner - 0 0 depth=2,size={{[0-9]+}},status=rejected,stores=1,tc
; CHECK-NEXT: B survey.c nested inner - 0 0 latch-counted,slice=2
define void @nested(ptr %a, ptr %r, i64 %n, i64 %m) {
entry:
  %guard = icmp sgt i64 %n, 0
  %guard.m = icmp sgt i64 %m, 0
  %both = and i1 %guard, %guard.m
  br i1 %both, label %outer.ph, label %exit

outer.ph:
  br label %outer

outer:
  %i = phi i64 [ 0, %outer.ph ], [ %i.next, %outer.latch ]
  %rp = getelementptr inbounds i32, ptr %r, i64 %i
  %rv = load i32, ptr %rp
  %skip = icmp eq i32 %rv, 0
  br i1 %skip, label %outer.latch, label %inner.ph

inner.ph:
  br label %inner

inner:
  %j = phi i64 [ 0, %inner.ph ], [ %j.next, %inner ]
  %ap = getelementptr inbounds i32, ptr %a, i64 %j
  %av = load i32, ptr %ap
  %sum = add i32 %av, %rv
  store i32 %sum, ptr %ap
  %j.next = add nuw nsw i64 %j, 1
  %inner.done = icmp eq i64 %j.next, %m
  br i1 %inner.done, label %outer.latch.loopexit, label %inner

outer.latch.loopexit:
  br label %outer.latch

outer.latch:
  %i.next = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i.next, %n
  br i1 %done, label %exit.loopexit, label %outer

exit.loopexit:
  br label %exit

exit:
  ret void
}

; The second compile, with a budget of one branch register: each innermost
; loop is tagged, and the one that would have been pipelined says why not.
; BUDGET:      F survey.c inc_pos {{[0-9]+}}
; BUDGET-NEXT: L survey.c inc_pos loop - 0 0 depth=1,fn-branch-budget,size={{[0-9]+}},status=fn-branch-budget,stores=1,tc
; BUDGET:      L survey.c count_key loop - 0 0 depth=1,fn-branch-budget,no-tc,
; BUDGET:      L survey.c nested outer - 0 0 depth=1,not-innermost,status=rejected
; BUDGET:      L survey.c nested inner - 0 0 depth=2,fn-branch-budget,

; With pipelining disabled, the survey still runs and records why.
; DISABLED: L survey.c inc_pos loop - 0 0 depth=1,size={{[0-9]+}},status=blocked:global software pipelining disable,stores=1,tc
; DISABLED: B survey.c inc_pos loop - 0 0 ld-affine,slice=3

!llvm.dbg.cu = !{!0}
!llvm.module.flags = !{!2}

!0 = distinct !DICompileUnit(language: DW_LANG_C11, file: !1, emissionKind: LineTablesOnly)
!1 = !DIFile(filename: "survey.c", directory: "/tmp")
!2 = !{i32 2, !"Debug Info Version", i32 3}
!3 = distinct !DISubprogram(name: "bit_count", scope: !1, file: !1, line: 40, type: !4, spFlags: DISPFlagDefinition, unit: !0)
!4 = !DISubroutineType(types: !{})
!5 = !DILocation(line: 42, column: 3, scope: !3)
!6 = !DILocation(line: 43, column: 12, scope: !3)
