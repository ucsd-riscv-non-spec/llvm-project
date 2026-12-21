# Xnspload (non-spec predicated loads): operands the assembler must reject.
# RUN: not llvm-mc -triple=riscv64 -mattr=+xnspload < %s 2>&1 | FileCheck %s

# rs2 = x0 is reserved (a load that never runs), so .nz needs a non-zero base.
ld.p a0, 16(a1), zero
# CHECK: :[[@LINE-1]]:18: error: register must be a GPR excluding zero (x0)
lwu.p a0, 4(a1), x0
# CHECK: :[[@LINE-1]]:18: error: register must be a GPR excluding zero (x0)
lb.p a0, 0(a1), zero
# CHECK: :[[@LINE-1]]:17: error: register must be a GPR excluding zero (x0)
ld.nz a0, 16(zero)
# CHECK: :[[@LINE-1]]:14: error: register must be a GPR excluding zero (x0)
lbu.nz a0, 0(x0)
# CHECK: :[[@LINE-1]]:14: error: register must be a GPR excluding zero (x0)

# Offsets: unsigned, at most 127 times the size, and a multiple of the size.
lb.p a0, 128(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be an integer in the range [0, 127]
lb.p a0, -1(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be an integer in the range [0, 127]
lbu.p a0, 128(a1), a2
# CHECK: :[[@LINE-1]]:11: error: immediate must be an integer in the range [0, 127]
lh.p a0, 256(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 2 bytes in the range [0, 254]
lh.p a0, 255(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 2 bytes in the range [0, 254]
lhu.p a0, -2(a1), a2
# CHECK: :[[@LINE-1]]:11: error: immediate must be a multiple of 2 bytes in the range [0, 254]
lw.p a0, 512(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 4 bytes in the range [0, 508]
lw.p a0, 510(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 4 bytes in the range [0, 508]
lwu.p a0, 6(a1), a2
# CHECK: :[[@LINE-1]]:11: error: immediate must be a multiple of 4 bytes in the range [0, 508]
ld.p a0, 1024(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 8 bytes in the range [0, 1016]
ld.p a0, 12(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 8 bytes in the range [0, 1016]
ld.p a0, -8(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 8 bytes in the range [0, 1016]
lh.nz a0, 1(a1)
# CHECK: :[[@LINE-1]]:11: error: immediate must be a multiple of 2 bytes in the range [0, 254]
ld.nz a0, 1020(a1)
# CHECK: :[[@LINE-1]]:11: error: immediate must be a multiple of 8 bytes in the range [0, 1016]

# The offset must be a constant, and is not optional.
ld.p a0, sym(a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 8 bytes in the range [0, 1016]
ld.p a0, (a1), a2
# CHECK: :[[@LINE-1]]:10: error: immediate must be a multiple of 8 bytes in the range [0, 1016]

# Operand counts.
ld.p a0, 16(a1)
# CHECK: :[[@LINE-1]]:1: error: too few operands for instruction
ld.nz a0, 16(a1), a2
# CHECK: :[[@LINE-1]]:19: error: invalid operand for instruction
ld.p a0, 16(a1), a2, a3
# CHECK: :[[@LINE-1]]:22: error: invalid operand for instruction
