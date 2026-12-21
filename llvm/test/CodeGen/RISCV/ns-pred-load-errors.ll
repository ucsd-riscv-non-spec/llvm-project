; RUN: split-file %s %t
; RUN: not llc -mtriple=riscv64 < %t/no-feature.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=FEATURE
; RUN: not llc -mtriple=riscv64 -mattr=+xnspload < %t/float.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=TYPE
; RUN: not llc -mtriple=riscv32 -mattr=+xnspload < %t/i64-on-rv32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=TYPE
; RUN: not llc -mtriple=riscv64 -mattr=+xnspload < %t/wide-predicate.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=WIDE

; [Non-Spec] What llvm.riscv.ns.pred.load does not accept. Without the
; feature there is no instruction to select, and an ordinary load in its place
; could fault where the predicated one may not.

; FEATURE: LLVM ERROR: llvm.riscv.ns.pred.load needs the xnspload feature
; TYPE: LLVM ERROR: llvm.riscv.ns.pred.load: the result must be i8, i16, i32, an XLen integer or a pointer
; WIDE: LLVM ERROR: llvm.riscv.ns.pred.load: the predicate must not be wider than XLen

;--- no-feature.ll
define i64 @f(ptr %p, i64 %c) {
  %v = call i64 @llvm.riscv.ns.pred.load.i64.i64(ptr %p, i64 %c)
  ret i64 %v
}
declare i64 @llvm.riscv.ns.pred.load.i64.i64(ptr, i64)

;--- float.ll
define float @f(ptr %p, i64 %c) {
  %v = call float @llvm.riscv.ns.pred.load.f32.i64(ptr %p, i64 %c)
  ret float %v
}
declare float @llvm.riscv.ns.pred.load.f32.i64(ptr, i64)

;--- i64-on-rv32.ll
define i64 @f(ptr %p, i32 %c) {
  %v = call i64 @llvm.riscv.ns.pred.load.i64.i32(ptr %p, i32 %c)
  ret i64 %v
}
declare i64 @llvm.riscv.ns.pred.load.i64.i32(ptr, i32)

;--- wide-predicate.ll
define i64 @f(ptr %p, i128 %c) {
  %v = call i64 @llvm.riscv.ns.pred.load.i64.i128(ptr %p, i128 %c)
  ret i64 %v
}
declare i64 @llvm.riscv.ns.pred.load.i64.i128(ptr, i128)
