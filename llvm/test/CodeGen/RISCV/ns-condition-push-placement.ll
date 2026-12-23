; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,DEFAULT
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-hoist-paired-push=false \
; RUN:     -riscv-ns-hoist-push-after-target=false \
; RUN:     -riscv-ns-branch-cond-lead=0 \
; RUN:   | FileCheck %s --check-prefixes=CHECK,OFF
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-hoist-paired-push=false \
; RUN:   | FileCheck %s --check-prefixes=CHECK,NOPAIRED
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-branch-cond-lead=0 \
; RUN:   | FileCheck %s --check-prefixes=CHECK,NOLEAD
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-hoist-push-after-target=false \
; RUN:   | FileCheck %s --check-prefixes=CHECK,NOAFTER
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-branch-cond-lead-weak-edges=false \
; RUN:   | FileCheck %s --check-prefixes=CHECK,NOWEAK
; RUN: llc -mtriple=riscv64 -mattr=+m -O2 -verify-machineinstrs < %s \
; RUN:     -riscv-ns-branch-cond-lead-skip-constants=false \
; RUN:   | FileCheck %s --check-prefixes=CHECK,CONSTS

; Where a conditional pb's condition push (BMOVC) ends up, and how early the
; instructions it reads are computed (ns-docs/condition-push-placement.md).
; All three options are on by default (DEFAULT); OFF turns all three off.
; - -riscv-ns-hoist-paired-push: a loop branch's paired push moves up within
;   its own block (it stays right before its pb in NOPAIRED);
; - -riscv-ns-branch-cond-lead=8: the pre-RA scheduler computes the branch's
;   operands early in the block (at the end in NOLEAD), with weak edges so that
;   it also does under an out-of-order model such as pbtb-o3 (NOWEAK), and not
;   for operands that are constants (CONSTS);
; - -riscv-ns-hoist-push-after-target: a push is hoisted after its target
;   setup, so it can follow its operand up, into an earlier block too
;   (in NOAFTER only a paired push moves).

; while ((d = *s - '0') < 10) { n = 10 * n + d; s++; }
define i64 @digits(ptr %s) {
; CHECK-LABEL: digits:
; CHECK:       # %loop{{$}}
; CHECK-NEXT:    # =>This Inner Loop Header
; The load and the condition first (step 2), the push right after them
; (step 1), then the rest of the body.
; DEFAULT-NEXT:    lbu [[C:a[0-9]+]], 0(a1)
; DEFAULT-NEXT:    sext.w
; DEFAULT-NEXT:    addi [[D:a[0-9]+]], [[C]], -48
; DEFAULT-NEXT:    bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; DEFAULT-NEXT:    slli
; DEFAULT-NEXT:    slli
; DEFAULT-NEXT:    add
; DEFAULT-NEXT:    add
; DEFAULT-NEXT:    addi a1, a1, 1
; DEFAULT-NEXT:  .Lns_bltu_{{[0-9]+}}:
; DEFAULT-NEXT:    pb [[B]]
; The condition is still first, but the push stays at its pb.
; NOPAIRED-NEXT:   lbu [[C:a[0-9]+]], 0(a1)
; NOPAIRED-NEXT:   sext.w
; NOPAIRED-NEXT:   addi [[D:a[0-9]+]], [[C]], -48
; NOPAIRED-NEXT:   slli
; NOPAIRED-NEXT:   slli
; NOPAIRED-NEXT:   add
; NOPAIRED-NEXT:   add
; NOPAIRED-NEXT:   addi a1, a1, 1
; NOPAIRED-NEXT:   bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; NOPAIRED-NEXT: .Lns_bltu_{{[0-9]+}}:
; NOPAIRED-NEXT:   pb [[B]]
; The condition is computed at the end; the push moves above the increment.
; NOLEAD-NEXT:     slli
; NOLEAD-NEXT:     slli
; NOLEAD-NEXT:     lbu [[C:a[0-9]+]], 0(a1)
; NOLEAD-NEXT:     add
; NOLEAD-NEXT:     sext.w
; NOLEAD-NEXT:     add
; NOLEAD-NEXT:     addi [[D:a[0-9]+]], [[C]], -48
; NOLEAD-NEXT:     bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; NOLEAD-NEXT:     addi a1, a1, 1
; NOLEAD-NEXT:   .Lns_bltu_{{[0-9]+}}:
; NOLEAD-NEXT:     pb [[B]]
; Both at the end.
; OFF-NEXT:        slli
; OFF-NEXT:        slli
; OFF-NEXT:        lbu [[C:a[0-9]+]], 0(a1)
; OFF-NEXT:        add
; OFF-NEXT:        sext.w
; OFF-NEXT:        add
; OFF-NEXT:        addi [[D:a[0-9]+]], [[C]], -48
; OFF-NEXT:        addi a1, a1, 1
; OFF-NEXT:        bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; OFF-NEXT:      .Lns_bltu_{{[0-9]+}}:
; OFF-NEXT:        pb [[B]]
entry:
  %c0 = load i8, ptr %s, align 1
  %z0 = zext i8 %c0 to i32
  %d0 = add nsw i32 %z0, -48
  %in0 = icmp ult i32 %d0, 10
  br i1 %in0, label %loop, label %exit

loop:
  %d = phi i32 [ %d.next, %loop ], [ %d0, %entry ]
  %p = phi ptr [ %p.next, %loop ], [ %s, %entry ]
  %n = phi i64 [ %n.next, %loop ], [ 0, %entry ]
  %n10 = mul nsw i64 %n, 10
  %dz = zext nneg i32 %d to i64
  %n.next = add nsw i64 %n10, %dz
  %p.next = getelementptr inbounds nuw i8, ptr %p, i64 1
  %c = load i8, ptr %p.next, align 1
  %z = zext i8 %c to i32
  %d.next = add nsw i32 %z, -48
  %in = icmp ult i32 %d.next, 10
  br i1 %in, label %loop, label %exit

exit:
  %r = phi i64 [ 0, %entry ], [ %n.next, %loop ]
  ret i64 %r
}

; The same loop tuned for pbtb-o3, whose model is out of order: there the
; lead's latency alone does nothing, and the weak edges do the work.
define i64 @digits_o3(ptr %s) #0 {
; CHECK-LABEL: digits_o3:
; CHECK:       # %loop{{$}}
; CHECK-NEXT:    # =>This Inner Loop Header
; DEFAULT-NEXT:    sext.w
; DEFAULT-NEXT:    lbu [[C:a[0-9]+]], 0(a1)
; DEFAULT-NEXT:    addi [[D:a[0-9]+]], [[C]], -48
; DEFAULT-NEXT:    bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; DEFAULT-NEXT:    slli
; DEFAULT-NEXT:    slli
; DEFAULT-NEXT:    add
; DEFAULT-NEXT:    add
; DEFAULT-NEXT:    addi a1, a1, 1
; DEFAULT-NEXT:  .Lns_bltu_{{[0-9]+}}:
; DEFAULT-NEXT:    pb [[B]]
; NOWEAK-NEXT:     slli
; NOWEAK-NEXT:     slli
; NOWEAK-NEXT:     add
; NOWEAK-NEXT:     sext.w
; NOWEAK-NEXT:     add
; NOWEAK-NEXT:     lbu [[C:a[0-9]+]], 0(a1)
; NOWEAK-NEXT:     addi [[D:a[0-9]+]], [[C]], -48
; NOWEAK-NEXT:     bmovc_bltu [[B:b[0-9]+]], [[D]], {{a[0-9]+}}
; NOWEAK-NEXT:     addi a1, a1, 1
; NOWEAK-NEXT:   .Lns_bltu_{{[0-9]+}}:
; NOWEAK-NEXT:     pb [[B]]
entry:
  %c0 = load i8, ptr %s, align 1
  %z0 = zext i8 %c0 to i32
  %d0 = add nsw i32 %z0, -48
  %in0 = icmp ult i32 %d0, 10
  br i1 %in0, label %loop, label %exit

loop:
  %d = phi i32 [ %d.next, %loop ], [ %d0, %entry ]
  %p = phi ptr [ %p.next, %loop ], [ %s, %entry ]
  %n = phi i64 [ %n.next, %loop ], [ 0, %entry ]
  %n10 = mul nsw i64 %n, 10
  %dz = zext nneg i32 %d to i64
  %n.next = add nsw i64 %n10, %dz
  %p.next = getelementptr inbounds nuw i8, ptr %p, i64 1
  %c = load i8, ptr %p.next, align 1
  %z = zext i8 %c to i32
  %d.next = add nsw i32 %z, -48
  %in = icmp ult i32 %d.next, 10
  br i1 %in, label %loop, label %exit

exit:
  %r = phi i64 [ 0, %entry ], [ %n.next, %loop ]
  ret i64 %r
}

; c = a * b; p[0] = c; if (a > 0) p[1] = 1; if (c > 0) p[2] = 2;
; The second branch's condition is known in the entry block, so its push is
; hoisted there, above the first pb.
define void @later(ptr %p, i64 %a, i64 %b) {
; CHECK-LABEL: later:
; Each push right after its target setup, the second one in the entry block,
; right after the MUL it reads.
; DEFAULT:       # %entry
; DEFAULT-NEXT:    bmovs [[B0:b[0-9]+]], .Lns_bge_
; DEFAULT-NEXT:    bmovt [[B0]],
; DEFAULT-NEXT:    bmovc_bge [[B0]], zero, a1
; DEFAULT-NEXT:    bmovs [[B1:b[0-9]+]], .Lns_bge_
; DEFAULT-NEXT:    bmovt [[B1]],
; DEFAULT:         mul [[C:a[0-9]+]], a2, a1
; DEFAULT-NEXT:    bmovc_bge [[B1]], zero, [[C]]
; DEFAULT-NEXT:    sd [[C]], 0(a0)
; DEFAULT-NEXT:  .Lns_bge_{{[0-9]+}}:
; DEFAULT-NEXT:    pb [[B0]]
; DEFAULT:       # %join
; DEFAULT-NEXT:  .Lns_bge_{{[0-9]+}}:
; DEFAULT-NEXT:    pb [[B1]]
; Each push right before its pb.
; NOAFTER:       # %entry
; NOAFTER-NEXT:    bmovs [[B0:b[0-9]+]], .Lns_bge_
; NOAFTER-NEXT:    bmovt [[B0]],
; NOAFTER-NEXT:    bmovs [[B1:b[0-9]+]], .Lns_bge_
; NOAFTER-NEXT:    bmovt [[B1]],
; NOAFTER:         mul [[C:a[0-9]+]], a2, a1
; NOAFTER-NEXT:    sd [[C]], 0(a0)
; NOAFTER-NEXT:    bmovc_bge [[B0]], zero, a1
; NOAFTER-NEXT:  .Lns_bge_{{[0-9]+}}:
; NOAFTER-NEXT:    pb [[B0]]
; NOAFTER:       # %join
; NOAFTER-NEXT:    bmovc_bge [[B1]], zero, [[C]]
; NOAFTER-NEXT:  .Lns_bge_{{[0-9]+}}:
; NOAFTER-NEXT:    pb [[B1]]
entry:
  %c = mul nsw i64 %b, %a
  store i64 %c, ptr %p, align 8
  %pos = icmp sgt i64 %a, 0
  br i1 %pos, label %then1, label %join

then1:
  %p1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  store i64 1, ptr %p1, align 8
  br label %join

join:
  %big = icmp sgt i64 %c, 0
  br i1 %big, label %then2, label %exit

then2:
  %p2 = getelementptr inbounds nuw i8, ptr %p, i64 16
  store i64 2, ptr %p2, align 8
  br label %exit

exit:
  ret void
}

; t = x * y + 7; p[0] = t; if (x > 5000) p[1] = t;
; The bound 5001 needs instructions of its own. They read nothing from
; outside the block, so they get no lead: only CONSTS moves them to the top.
define void @bounded(ptr %p, i64 %x, i64 %y) {
; CHECK-LABEL: bounded:
; CHECK:         bmovtr {{b[0-9]+}}, ra
; DEFAULT-NEXT:  mul
; DEFAULT-NEXT:  addi
; DEFAULT-NEXT:  lui [[K:a[0-9]+]], 1
; DEFAULT-NEXT:  addi [[K]], [[K]], 905
; DEFAULT-NEXT:  bmovc_blt [[B:b[0-9]+]], a1, [[K]]
; DEFAULT-NEXT:  sd
; CONSTS-NEXT:   lui [[K:a[0-9]+]], 1
; CONSTS-NEXT:   addi [[K]], [[K]], 905
; CONSTS-NEXT:   bmovc_blt [[B:b[0-9]+]], a1, [[K]]
; CONSTS-NEXT:   mul
; CONSTS-NEXT:   addi
; CONSTS-NEXT:   sd
entry:
  %m = mul nsw i64 %y, %x
  %t = add nsw i64 %m, 7
  store i64 %t, ptr %p, align 8
  %big = icmp sgt i64 %x, 5000
  br i1 %big, label %then, label %exit

then:
  %p1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  store i64 %t, ptr %p1, align 8
  br label %exit

exit:
  ret void
}

attributes #0 = { "tune-cpu"="pbtb-o3" }
