; A hardware loop whose header block placement tail-duplicates into both the
; preheader and the latch. The preheader then branches into the loop at two
; blocks: a cycle with two entries, which MachineLoopInfo does not see as a
; loop. RISCVExpandPseudo must still pair the loop end with the setup in the
; preheader; it used to stop with "loop end outside a loop", or "hardware loop
; in ... has no PseudoLoopSetup of its own" inside an outer loop.
; Reduced from MiBench tiff's NeXTDecode (libtiff/tif_next.c).
; REQUIRES: asserts
; RUN: llc -mtriple=riscv64 -O3 -o - %s | FileCheck %s
; RUN: llc -mtriple=riscv64 -O3 -o /dev/null -stats %s 2>&1 \
; RUN:   | FileCheck %s --check-prefix=STATS

define i32 @multi_entry(ptr %p) {
entry:
  br label %header

header:
  %flag = phi i32 [ 1, %entry ], [ 0, %latch ]
  %count = phi i32 [ 0, %entry ], [ 1, %latch ]
  %cond = icmp eq i32 %count, 1
  br i1 %cond, label %sink, label %body

sink:
  br label %body

body:
  %value = phi i8 [ 0, %sink ], [ 1, %header ]
  store i8 %value, ptr %p, align 1
  %done = icmp eq i32 %flag, 0
  br i1 %done, label %exit, label %latch

latch:
  %ignored = load i8, ptr %p, align 1
  br label %header

exit:
  ret i32 0
}

; The setup is in the entry block, ahead of both ways into the loop.
; CHECK-LABEL: multi_entry:
; CHECK:       bmovs [[B:b[0-9]+]], [[END:.Lns_loop_[0-9]+]]
; CHECK-NEXT:  bmovt [[B]], [[TARGET:.LBB0_[0-9]+]]
; CHECK:       bmovc_loop [[B]], -1(
; The loop end branches to the copy of the header's test in the latch.
; CHECK:       [[END]]:
; CHECK-NEXT:  pb [[B]]
; CHECK:       [[TARGET]]:

; STATS: 1 riscv-expand-pseudo - Number of hardware loops with more than one entry
