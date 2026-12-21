# Xnspload (non-spec predicated loads) needs its feature, and ld.p/lwu.p (and
# their .nz forms) need RV64, as ld/lwu do.
# RUN: not llvm-mc -triple=riscv64 < %s 2>&1 \
# RUN:     | FileCheck %s --check-prefix=NOFEAT
# RUN: not llvm-mc -triple=riscv32 -mattr=+xnspload < %s 2>&1 \
# RUN:     | FileCheck %s --check-prefix=RV32 --implicit-check-not=error:

ld.p a0, 16(a1), a2
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
# RV32: :[[@LINE-2]]:1: error: instruction requires the following: RV64I Base Instruction Set
ld.nz a0, 16(a1)
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
# RV32: :[[@LINE-2]]:1: error: instruction requires the following: RV64I Base Instruction Set
lwu.p a0, 4(a1), a2
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
# RV32: :[[@LINE-2]]:1: error: instruction requires the following: RV64I Base Instruction Set
lwu.nz a0, 4(a1)
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
# RV32: :[[@LINE-2]]:1: error: instruction requires the following: RV64I Base Instruction Set

# The narrower widths exist on RV32 too (no RV32 error expected).
lb.p a0, 1(a1), a2
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
lbu.nz a0, 1(a1)
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
lh.p a0, 2(a1), a2
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
lhu.p a0, 2(a1), a2
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
lw.nz a0, 4(a1)
# NOFEAT: :[[@LINE-1]]:1: error: instruction requires the following: 'Xnspload' (Non-Spec Predicated Loads)
