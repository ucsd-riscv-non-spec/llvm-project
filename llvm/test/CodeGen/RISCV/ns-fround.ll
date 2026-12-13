; RUN: llc -mtriple=riscv64 -mattr=+d -O2 -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=riscv64 -mattr=+d -O2 < %s \
; RUN:   | not grep -E '^[[:space:]]+(beq|bne|blt|bge|bltu|bgeu|beqz|bnez|j|jal|jalr|jr|ret)[[:space:]]'

; Without Zfa, floor, ceil, trunc, round, roundeven and rint are expanded
; after instruction selection into a diamond: a value too large to have a
; fraction skips the conversion through an integer. Its branch has to be a
; pseudo branch like any other. A plain BEQ was not expanded into a PB, and
; splitting the diamond's critical edge for its PHI crashed in
; reverseBranchCondition ("Unknown conditional branch!").

define double @round_d(double %x) {
; CHECK-LABEL: round_d:
; CHECK:         flt.d [[C:a[0-9]+]],
; CHECK:         bmovc_beq [[B:b[0-9]+]], [[C]], zero
; CHECK-NEXT:  .Lns_beq_{{[0-9]+}}:
; CHECK-NEXT:    pb [[B]]
; CHECK:         fcvt.l.d {{a[0-9]+}}, fa0, rmm
  %r = call double @llvm.round.f64(double %x)
  ret double %r
}

define double @floor_d(double %x) {
; CHECK-LABEL: floor_d:
; CHECK:         bmovc_beq
; CHECK:         fcvt.l.d {{a[0-9]+}}, fa0, rdn
  %r = call double @llvm.floor.f64(double %x)
  ret double %r
}

define double @ceil_d(double %x) {
; CHECK-LABEL: ceil_d:
; CHECK:         bmovc_beq
; CHECK:         fcvt.l.d {{a[0-9]+}}, fa0, rup
  %r = call double @llvm.ceil.f64(double %x)
  ret double %r
}

define double @trunc_d(double %x) {
; CHECK-LABEL: trunc_d:
; CHECK:         bmovc_beq
; CHECK:         fcvt.l.d {{a[0-9]+}}, fa0, rtz
  %r = call double @llvm.trunc.f64(double %x)
  ret double %r
}

define float @floor_s(float %x) {
; CHECK-LABEL: floor_s:
; CHECK:         flt.s [[C:a[0-9]+]],
; CHECK:         bmovc_beq {{b[0-9]+}}, [[C]], zero
; CHECK:         fcvt.w.s {{a[0-9]+}}, fa0, rdn
  %r = call float @llvm.floor.f32(float %x)
  ret float %r
}

; The value is used after the diamond, so its PHI needs the critical edge
; from the compare to the join split, as in ghostscript's gs_sin_degrees.
define double @round_then_use(double %x, double %y) {
; CHECK-LABEL: round_then_use:
; CHECK:         bmovc_beq
; CHECK:         fcvt.l.d {{a[0-9]+}}, fa0, rmm
; CHECK:         fmul.d
  %r = call double @llvm.round.f64(double %x)
  %m = fmul double %r, %y
  ret double %m
}
