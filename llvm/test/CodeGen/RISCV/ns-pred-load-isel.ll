; RUN: llc -mtriple=riscv64 -mattr=+xnspload -stop-after=finalize-isel < %s \
; RUN:   | FileCheck %s
; RUN: llc -mtriple=riscv64 -mattr=+xnspload -O0 -stop-after=finalize-isel < %s \
; RUN:   | FileCheck %s

; [Non-Spec] llvm.riscv.ns.pred.load is selected with a memory operand: the
; loaded type's size, and the alignment of an `align` attribute on the pointer
; (otherwise the type's ABI alignment). The predicate gets the GPRNoX0 class
; (rs2 = x0 is reserved). Also at -O0.

declare i64 @llvm.riscv.ns.pred.load.i64.i64(ptr, i64)
declare ptr @llvm.riscv.ns.pred.load.p0.i64(ptr, i64)
declare i8 @llvm.riscv.ns.pred.load.i8.i64(ptr, i64)

define i64 @aligned4(ptr %p, i64 %c) {
; CHECK-LABEL: name: aligned4
; CHECK:       [[C:%[0-9]+]]:gprnox0 = COPY $x11
; CHECK:       [[P:%[0-9]+]]:gpr = COPY $x10
; CHECK-NEXT:  {{%[0-9]+}}:gpr = LD_P [[P]], 16, [[C]] :: (load (s64) from %ir.a, align 4)
  %a = getelementptr i8, ptr %p, i64 16
  %v = call i64 @llvm.riscv.ns.pred.load.i64.i64(ptr align 4 %a, i64 %c)
  ret i64 %v
}

; The base is the predicate: one register for both (printed as ld.nz).
define ptr @chase(ptr %p) {
; CHECK-LABEL: name: chase
; CHECK:       [[P:%[0-9]+]]:gprnox0 = COPY $x10
; CHECK-NEXT:  {{%[0-9]+}}:gpr = LD_P [[P]], 16, [[P]] :: (load (s64) from %ir.a)
  %a = getelementptr i8, ptr %p, i64 16
  %c = ptrtoint ptr %p to i64
  %v = call ptr @llvm.riscv.ns.pred.load.p0.i64(ptr %a, i64 %c)
  ret ptr %v
}

define i8 @byte(ptr %p, i64 %c) {
; CHECK-LABEL: name: byte
; CHECK:       [[C:%[0-9]+]]:gprnox0 = COPY $x11
; CHECK:       [[P:%[0-9]+]]:gpr = COPY $x10
; CHECK-NEXT:  {{%[0-9]+}}:gpr = LBU_P [[P]], 0, [[C]] :: (load (s8) from %ir.p)
  %v = call i8 @llvm.riscv.ns.pred.load.i8.i64(ptr %p, i64 %c)
  ret i8 %v
}
