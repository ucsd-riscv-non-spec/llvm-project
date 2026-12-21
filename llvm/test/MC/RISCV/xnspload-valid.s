# Xnspload (non-spec predicated loads): encoding, printing and round trip.
# Every word below was executed by gem5 in M2 with the expected result, so
# these encodings are checked against the hardware model too.
# The spec: ns-docs/predicated-loads.md.
#
# RUN: llvm-mc %s -triple=riscv64 -mattr=+xnspload -show-encoding \
# RUN:     | FileCheck -check-prefixes=CHECK-ASM,CHECK-ALIAS %s
# RUN: llvm-mc %s -triple=riscv64 -mattr=+xnspload -M no-aliases -show-encoding \
# RUN:     | FileCheck -check-prefixes=CHECK-ASM,CHECK-NOALIAS %s
# RUN: llvm-mc -filetype=obj -triple=riscv64 -mattr=+xnspload < %s \
# RUN:     | llvm-objdump --mattr=+xnspload --no-print-imm-hex -d - \
# RUN:     | FileCheck -check-prefixes=CHECK-OBJ,CHECK-ALIAS %s
# RUN: llvm-mc -filetype=obj -triple=riscv64 -mattr=+xnspload < %s \
# RUN:     | llvm-objdump --mattr=+xnspload --no-print-imm-hex -M no-aliases -d - \
# RUN:     | FileCheck -check-prefixes=CHECK-OBJ,CHECK-NOALIAS %s

# The gem5-checked words, in their printed form.

# CHECK-OBJ: 00a4866b
# CHECK-ALIAS: lb.p a2, 0(s1), a0
# CHECK-NOALIAS: lb.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa4,0x00]
lb.p a2, 0(s1), a0

# CHECK-OBJ: 00a5066b
# CHECK-ALIAS: lb.nz a2, 0(a0)
# CHECK-NOALIAS: lb.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x06,0xa5,0x00]
lb.nz a2, 0(a0)

# CHECK-OBJ: 00a5066b
# CHECK-ALIAS: lb.nz a2, 0(a0)
# CHECK-NOALIAS: lb.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x06,0xa5,0x00]
lb.p a2, 0(a0), a0

# CHECK-OBJ: 00a5866b
# CHECK-ALIAS: lb.p a2, 0(a1), a0
# CHECK-NOALIAS: lb.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa5,0x00]
lb.p a2, 0(a1), a0

# CHECK-OBJ: 02a4866b
# CHECK-ALIAS: lb.p a2, 1(s1), a0
# CHECK-NOALIAS: lb.p a2, 1(s1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa4,0x02]
lb.p a2, 1(s1), a0

# CHECK-OBJ: 02a9066b
# CHECK-ALIAS: lb.p a2, 1(s2), a0
# CHECK-NOALIAS: lb.p a2, 1(s2), a0
# CHECK-ASM: encoding: [0x6b,0x06,0xa9,0x02]
lb.p a2, 1(s2), a0

# CHECK-OBJ: 06a5866b
# CHECK-ALIAS: lb.p a2, 3(a1), a0
# CHECK-NOALIAS: lb.p a2, 3(a1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa5,0x06]
lb.p a2, 3(a1), a0

# CHECK-OBJ: 80a4866b
# CHECK-ALIAS: lb.p a2, 64(s1), a0
# CHECK-NOALIAS: lb.p a2, 64(s1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa4,0x80]
lb.p a2, 64(s1), a0

# CHECK-OBJ: fea4866b
# CHECK-ALIAS: lb.p a2, 127(s1), a0
# CHECK-NOALIAS: lb.p a2, 127(s1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa4,0xfe]
lb.p a2, 127(s1), a0

# CHECK-OBJ: fea5066b
# CHECK-ALIAS: lb.nz a2, 127(a0)
# CHECK-NOALIAS: lb.p a2, 127(a0), a0
# CHECK-ASM: encoding: [0x6b,0x06,0xa5,0xfe]
lb.nz a2, 127(a0)

# CHECK-OBJ: fea5066b
# CHECK-ALIAS: lb.nz a2, 127(a0)
# CHECK-NOALIAS: lb.p a2, 127(a0), a0
# CHECK-ASM: encoding: [0x6b,0x06,0xa5,0xfe]
lb.p a2, 127(a0), a0

# CHECK-OBJ: fea5866b
# CHECK-ALIAS: lb.p a2, 127(a1), a0
# CHECK-NOALIAS: lb.p a2, 127(a1), a0
# CHECK-ASM: encoding: [0x6b,0x86,0xa5,0xfe]
lb.p a2, 127(a1), a0

# CHECK-OBJ: 00a4966b
# CHECK-ALIAS: lh.p a2, 0(s1), a0
# CHECK-NOALIAS: lh.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa4,0x00]
lh.p a2, 0(s1), a0

# CHECK-OBJ: 00a5166b
# CHECK-ALIAS: lh.nz a2, 0(a0)
# CHECK-NOALIAS: lh.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x16,0xa5,0x00]
lh.nz a2, 0(a0)

# CHECK-OBJ: 00a5166b
# CHECK-ALIAS: lh.nz a2, 0(a0)
# CHECK-NOALIAS: lh.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x16,0xa5,0x00]
lh.p a2, 0(a0), a0

# CHECK-OBJ: 00a5966b
# CHECK-ALIAS: lh.p a2, 0(a1), a0
# CHECK-NOALIAS: lh.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa5,0x00]
lh.p a2, 0(a1), a0

# CHECK-OBJ: 02a4966b
# CHECK-ALIAS: lh.p a2, 2(s1), a0
# CHECK-NOALIAS: lh.p a2, 2(s1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa4,0x02]
lh.p a2, 2(s1), a0

# CHECK-OBJ: 02a9166b
# CHECK-ALIAS: lh.p a2, 2(s2), a0
# CHECK-NOALIAS: lh.p a2, 2(s2), a0
# CHECK-ASM: encoding: [0x6b,0x16,0xa9,0x02]
lh.p a2, 2(s2), a0

# CHECK-OBJ: 06a5966b
# CHECK-ALIAS: lh.p a2, 6(a1), a0
# CHECK-NOALIAS: lh.p a2, 6(a1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa5,0x06]
lh.p a2, 6(a1), a0

# CHECK-OBJ: 80a4966b
# CHECK-ALIAS: lh.p a2, 128(s1), a0
# CHECK-NOALIAS: lh.p a2, 128(s1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa4,0x80]
lh.p a2, 128(s1), a0

# CHECK-OBJ: fea4966b
# CHECK-ALIAS: lh.p a2, 254(s1), a0
# CHECK-NOALIAS: lh.p a2, 254(s1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa4,0xfe]
lh.p a2, 254(s1), a0

# CHECK-OBJ: fea5166b
# CHECK-ALIAS: lh.nz a2, 254(a0)
# CHECK-NOALIAS: lh.p a2, 254(a0), a0
# CHECK-ASM: encoding: [0x6b,0x16,0xa5,0xfe]
lh.nz a2, 254(a0)

# CHECK-OBJ: fea5166b
# CHECK-ALIAS: lh.nz a2, 254(a0)
# CHECK-NOALIAS: lh.p a2, 254(a0), a0
# CHECK-ASM: encoding: [0x6b,0x16,0xa5,0xfe]
lh.p a2, 254(a0), a0

# CHECK-OBJ: fea5966b
# CHECK-ALIAS: lh.p a2, 254(a1), a0
# CHECK-NOALIAS: lh.p a2, 254(a1), a0
# CHECK-ASM: encoding: [0x6b,0x96,0xa5,0xfe]
lh.p a2, 254(a1), a0

# CHECK-OBJ: 00a4a66b
# CHECK-ALIAS: lw.p a2, 0(s1), a0
# CHECK-NOALIAS: lw.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa4,0x00]
lw.p a2, 0(s1), a0

# CHECK-OBJ: 00a5266b
# CHECK-ALIAS: lw.nz a2, 0(a0)
# CHECK-NOALIAS: lw.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x26,0xa5,0x00]
lw.nz a2, 0(a0)

# CHECK-OBJ: 00a5266b
# CHECK-ALIAS: lw.nz a2, 0(a0)
# CHECK-NOALIAS: lw.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x26,0xa5,0x00]
lw.p a2, 0(a0), a0

# CHECK-OBJ: 00a5a66b
# CHECK-ALIAS: lw.p a2, 0(a1), a0
# CHECK-NOALIAS: lw.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa5,0x00]
lw.p a2, 0(a1), a0

# CHECK-OBJ: 02a4a66b
# CHECK-ALIAS: lw.p a2, 4(s1), a0
# CHECK-NOALIAS: lw.p a2, 4(s1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa4,0x02]
lw.p a2, 4(s1), a0

# CHECK-OBJ: 02a9266b
# CHECK-ALIAS: lw.p a2, 4(s2), a0
# CHECK-NOALIAS: lw.p a2, 4(s2), a0
# CHECK-ASM: encoding: [0x6b,0x26,0xa9,0x02]
lw.p a2, 4(s2), a0

# CHECK-OBJ: 06a5a66b
# CHECK-ALIAS: lw.p a2, 12(a1), a0
# CHECK-NOALIAS: lw.p a2, 12(a1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa5,0x06]
lw.p a2, 12(a1), a0

# CHECK-OBJ: 0749a66b
# CHECK-ALIAS: lw.p a2, 12(s3), s4
# CHECK-NOALIAS: lw.p a2, 12(s3), s4
# CHECK-ASM: encoding: [0x6b,0xa6,0x49,0x07]
lw.p a2, 12(s3), s4

# CHECK-OBJ: 80a4a66b
# CHECK-ALIAS: lw.p a2, 256(s1), a0
# CHECK-NOALIAS: lw.p a2, 256(s1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa4,0x80]
lw.p a2, 256(s1), a0

# CHECK-OBJ: fea4a66b
# CHECK-ALIAS: lw.p a2, 508(s1), a0
# CHECK-NOALIAS: lw.p a2, 508(s1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa4,0xfe]
lw.p a2, 508(s1), a0

# CHECK-OBJ: fea5266b
# CHECK-ALIAS: lw.nz a2, 508(a0)
# CHECK-NOALIAS: lw.p a2, 508(a0), a0
# CHECK-ASM: encoding: [0x6b,0x26,0xa5,0xfe]
lw.nz a2, 508(a0)

# CHECK-OBJ: fea5266b
# CHECK-ALIAS: lw.nz a2, 508(a0)
# CHECK-NOALIAS: lw.p a2, 508(a0), a0
# CHECK-ASM: encoding: [0x6b,0x26,0xa5,0xfe]
lw.p a2, 508(a0), a0

# CHECK-OBJ: fea5a66b
# CHECK-ALIAS: lw.p a2, 508(a1), a0
# CHECK-NOALIAS: lw.p a2, 508(a1), a0
# CHECK-ASM: encoding: [0x6b,0xa6,0xa5,0xfe]
lw.p a2, 508(a1), a0

# CHECK-OBJ: 00763e6b
# CHECK-ALIAS: ld.p t3, 0(a2), t2
# CHECK-NOALIAS: ld.p t3, 0(a2), t2
# CHECK-ASM: encoding: [0x6b,0x3e,0x76,0x00]
ld.p t3, 0(a2), t2

# CHECK-OBJ: 00a4b66b
# CHECK-ALIAS: ld.p a2, 0(s1), a0
# CHECK-NOALIAS: ld.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa4,0x00]
ld.p a2, 0(s1), a0

# CHECK-OBJ: 00a5366b
# CHECK-ALIAS: ld.nz a2, 0(a0)
# CHECK-NOALIAS: ld.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa5,0x00]
ld.nz a2, 0(a0)

# CHECK-OBJ: 00a5366b
# CHECK-ALIAS: ld.nz a2, 0(a0)
# CHECK-NOALIAS: ld.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa5,0x00]
ld.p a2, 0(a0), a0

# CHECK-OBJ: 00a5b66b
# CHECK-ALIAS: ld.p a2, 0(a1), a0
# CHECK-NOALIAS: ld.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa5,0x00]
ld.p a2, 0(a1), a0

# CHECK-OBJ: 00a7366b
# CHECK-ALIAS: ld.p a2, 0(a4), a0
# CHECK-NOALIAS: ld.p a2, 0(a4), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa7,0x00]
ld.p a2, 0(a4), a0

# CHECK-OBJ: 00a9b66b
# CHECK-ALIAS: ld.p a2, 0(s3), a0
# CHECK-NOALIAS: ld.p a2, 0(s3), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa9,0x00]
ld.p a2, 0(s3), a0

# CHECK-OBJ: 00aa306b
# CHECK-ALIAS: ld.p zero, 0(s4), a0
# CHECK-NOALIAS: ld.p zero, 0(s4), a0
# CHECK-ASM: encoding: [0x6b,0x30,0xaa,0x00]
ld.p zero, 0(s4), a0

# CHECK-OBJ: 00b5306b
# CHECK-ALIAS: ld.p zero, 0(a0), a1
# CHECK-NOALIAS: ld.p zero, 0(a0), a1
# CHECK-ASM: encoding: [0x6b,0x30,0xb5,0x00]
ld.p zero, 0(a0), a1

# CHECK-OBJ: 00b5366b
# CHECK-ALIAS: ld.p a2, 0(a0), a1
# CHECK-NOALIAS: ld.p a2, 0(a0), a1
# CHECK-ASM: encoding: [0x6b,0x36,0xb5,0x00]
ld.p a2, 0(a0), a1

# CHECK-OBJ: 00b5b06b
# CHECK-ALIAS: ld.nz zero, 0(a1)
# CHECK-NOALIAS: ld.p zero, 0(a1), a1
# CHECK-ASM: encoding: [0x6b,0xb0,0xb5,0x00]
ld.nz zero, 0(a1)

# CHECK-OBJ: 00b5b06b
# CHECK-ALIAS: ld.nz zero, 0(a1)
# CHECK-NOALIAS: ld.p zero, 0(a1), a1
# CHECK-ASM: encoding: [0x6b,0xb0,0xb5,0x00]
ld.p zero, 0(a1), a1

# CHECK-OBJ: 00c5b36b
# CHECK-ALIAS: ld.p t1, 0(a1), a2
# CHECK-NOALIAS: ld.p t1, 0(a1), a2
# CHECK-ASM: encoding: [0x6b,0xb3,0xc5,0x00]
ld.p t1, 0(a1), a2

# CHECK-OBJ: 01c032eb
# CHECK-ALIAS: ld.p t0, 0(zero), t3
# CHECK-NOALIAS: ld.p t0, 0(zero), t3
# CHECK-ASM: encoding: [0xeb,0x32,0xc0,0x01]
ld.p t0, 0(zero), t3

# CHECK-OBJ: 01c5b2eb
# CHECK-ALIAS: ld.p t0, 0(a1), t3
# CHECK-NOALIAS: ld.p t0, 0(a1), t3
# CHECK-ASM: encoding: [0xeb,0xb2,0xc5,0x01]
ld.p t0, 0(a1), t3

# CHECK-OBJ: 01c6beeb
# CHECK-ALIAS: ld.p t4, 0(a3), t3
# CHECK-NOALIAS: ld.p t4, 0(a3), t3
# CHECK-ASM: encoding: [0xeb,0xbe,0xc6,0x01]
ld.p t4, 0(a3), t3

# CHECK-OBJ: 02a4b66b
# CHECK-ALIAS: ld.p a2, 8(s1), a0
# CHECK-NOALIAS: ld.p a2, 8(s1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa4,0x02]
ld.p a2, 8(s1), a0

# CHECK-OBJ: 02a735eb
# CHECK-ALIAS: ld.p a1, 8(a4), a0
# CHECK-NOALIAS: ld.p a1, 8(a4), a0
# CHECK-ASM: encoding: [0xeb,0x35,0xa7,0x02]
ld.p a1, 8(a4), a0

# CHECK-OBJ: 02a9366b
# CHECK-ALIAS: ld.p a2, 8(s2), a0
# CHECK-NOALIAS: ld.p a2, 8(s2), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa9,0x02]
ld.p a2, 8(s2), a0

# CHECK-OBJ: 02c5366b
# CHECK-ALIAS: ld.p a2, 8(a0), a2
# CHECK-NOALIAS: ld.p a2, 8(a0), a2
# CHECK-ASM: encoding: [0x6b,0x36,0xc5,0x02]
ld.p a2, 8(a0), a2

# CHECK-OBJ: 02c5b6eb
# CHECK-ALIAS: ld.p a3, 8(a1), a2
# CHECK-NOALIAS: ld.p a3, 8(a1), a2
# CHECK-ASM: encoding: [0xeb,0xb6,0xc5,0x02]
ld.p a3, 8(a1), a2

# CHECK-OBJ: 02e6b7eb
# CHECK-ALIAS: ld.p a5, 8(a3), a4
# CHECK-NOALIAS: ld.p a5, 8(a3), a4
# CHECK-ASM: encoding: [0xeb,0xb7,0xe6,0x02]
ld.p a5, 8(a3), a4

# CHECK-OBJ: 03c5b36b
# CHECK-ALIAS: ld.p t1, 8(a1), t3
# CHECK-NOALIAS: ld.p t1, 8(a1), t3
# CHECK-ASM: encoding: [0x6b,0xb3,0xc5,0x03]
ld.p t1, 8(a1), t3

# CHECK-OBJ: 03c733eb
# CHECK-ALIAS: ld.p t2, 8(a4), t3
# CHECK-NOALIAS: ld.p t2, 8(a4), t3
# CHECK-ASM: encoding: [0xeb,0x33,0xc7,0x03]
ld.p t2, 8(a4), t3

# CHECK-OBJ: 04a5356b
# CHECK-ALIAS: ld.nz a0, 16(a0)
# CHECK-NOALIAS: ld.p a0, 16(a0), a0
# CHECK-ASM: encoding: [0x6b,0x35,0xa5,0x04]
ld.nz a0, 16(a0)

# CHECK-OBJ: 04a5356b
# CHECK-ALIAS: ld.nz a0, 16(a0)
# CHECK-NOALIAS: ld.p a0, 16(a0), a0
# CHECK-ASM: encoding: [0x6b,0x35,0xa5,0x04]
ld.p a0, 16(a0), a0

# CHECK-OBJ: 04a535eb
# CHECK-ALIAS: ld.nz a1, 16(a0)
# CHECK-NOALIAS: ld.p a1, 16(a0), a0
# CHECK-ASM: encoding: [0xeb,0x35,0xa5,0x04]
ld.nz a1, 16(a0)

# CHECK-OBJ: 04a535eb
# CHECK-ALIAS: ld.nz a1, 16(a0)
# CHECK-NOALIAS: ld.p a1, 16(a0), a0
# CHECK-ASM: encoding: [0xeb,0x35,0xa5,0x04]
ld.p a1, 16(a0), a0

# CHECK-OBJ: 04c6366b
# CHECK-ALIAS: ld.nz a2, 16(a2)
# CHECK-NOALIAS: ld.p a2, 16(a2), a2
# CHECK-ASM: encoding: [0x6b,0x36,0xc6,0x04]
ld.nz a2, 16(a2)

# CHECK-OBJ: 04c6366b
# CHECK-ALIAS: ld.nz a2, 16(a2)
# CHECK-NOALIAS: ld.p a2, 16(a2), a2
# CHECK-ASM: encoding: [0x6b,0x36,0xc6,0x04]
ld.p a2, 16(a2), a2

# CHECK-OBJ: 04d9366b
# CHECK-ALIAS: ld.p a2, 16(s2), a3
# CHECK-NOALIAS: ld.p a2, 16(s2), a3
# CHECK-ASM: encoding: [0x6b,0x36,0xd9,0x04]
ld.p a2, 16(s2), a3

# CHECK-OBJ: 04e6b66b
# CHECK-ALIAS: ld.p a2, 16(a3), a4
# CHECK-NOALIAS: ld.p a2, 16(a3), a4
# CHECK-ASM: encoding: [0x6b,0xb6,0xe6,0x04]
ld.p a2, 16(a3), a4

# CHECK-OBJ: 05c5b3eb
# CHECK-ALIAS: ld.p t2, 16(a1), t3
# CHECK-NOALIAS: ld.p t2, 16(a1), t3
# CHECK-ASM: encoding: [0xeb,0xb3,0xc5,0x05]
ld.p t2, 16(a1), t3

# CHECK-OBJ: 06a5b66b
# CHECK-ALIAS: ld.p a2, 24(a1), a0
# CHECK-NOALIAS: ld.p a2, 24(a1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa5,0x06]
ld.p a2, 24(a1), a0

# CHECK-OBJ: 06a9b66b
# CHECK-ALIAS: ld.p a2, 24(s3), a0
# CHECK-NOALIAS: ld.p a2, 24(s3), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa9,0x06]
ld.p a2, 24(s3), a0

# CHECK-OBJ: 07c5beeb
# CHECK-ALIAS: ld.p t4, 24(a1), t3
# CHECK-NOALIAS: ld.p t4, 24(a1), t3
# CHECK-ASM: encoding: [0xeb,0xbe,0xc5,0x07]
ld.p t4, 24(a1), t3

# CHECK-OBJ: 08e6b6eb
# CHECK-ALIAS: ld.p a3, 32(a3), a4
# CHECK-NOALIAS: ld.p a3, 32(a3), a4
# CHECK-ASM: encoding: [0xeb,0xb6,0xe6,0x08]
ld.p a3, 32(a3), a4

# CHECK-OBJ: 0aa4b66b
# CHECK-ALIAS: ld.p a2, 40(s1), a0
# CHECK-NOALIAS: ld.p a2, 40(s1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa4,0x0a]
ld.p a2, 40(s1), a0

# CHECK-OBJ: 0ae6b6eb
# CHECK-ALIAS: ld.p a3, 40(a3), a4
# CHECK-NOALIAS: ld.p a3, 40(a3), a4
# CHECK-ASM: encoding: [0xeb,0xb6,0xe6,0x0a]
ld.p a3, 40(a3), a4

# CHECK-OBJ: 0b24b66b
# CHECK-ALIAS: ld.p a2, 40(s1), s2
# CHECK-NOALIAS: ld.p a2, 40(s1), s2
# CHECK-ASM: encoding: [0x6b,0xb6,0x24,0x0b]
ld.p a2, 40(s1), s2

# CHECK-OBJ: 80a4b66b
# CHECK-ALIAS: ld.p a2, 512(s1), a0
# CHECK-NOALIAS: ld.p a2, 512(s1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa4,0x80]
ld.p a2, 512(s1), a0

# CHECK-OBJ: fea4b66b
# CHECK-ALIAS: ld.p a2, 1016(s1), a0
# CHECK-NOALIAS: ld.p a2, 1016(s1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa4,0xfe]
ld.p a2, 1016(s1), a0

# CHECK-OBJ: fea5366b
# CHECK-ALIAS: ld.nz a2, 1016(a0)
# CHECK-NOALIAS: ld.p a2, 1016(a0), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa5,0xfe]
ld.nz a2, 1016(a0)

# CHECK-OBJ: fea5366b
# CHECK-ALIAS: ld.nz a2, 1016(a0)
# CHECK-NOALIAS: ld.p a2, 1016(a0), a0
# CHECK-ASM: encoding: [0x6b,0x36,0xa5,0xfe]
ld.p a2, 1016(a0), a0

# CHECK-OBJ: fea5b66b
# CHECK-ALIAS: ld.p a2, 1016(a1), a0
# CHECK-NOALIAS: ld.p a2, 1016(a1), a0
# CHECK-ASM: encoding: [0x6b,0xb6,0xa5,0xfe]
ld.p a2, 1016(a1), a0

# CHECK-OBJ: ffc6336b
# CHECK-ALIAS: ld.p t1, 1016(a2), t3
# CHECK-NOALIAS: ld.p t1, 1016(a2), t3
# CHECK-ASM: encoding: [0x6b,0x33,0xc6,0xff]
ld.p t1, 1016(a2), t3

# CHECK-OBJ: 00a4c66b
# CHECK-ALIAS: lbu.p a2, 0(s1), a0
# CHECK-NOALIAS: lbu.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa4,0x00]
lbu.p a2, 0(s1), a0

# CHECK-OBJ: 00a5466b
# CHECK-ALIAS: lbu.nz a2, 0(a0)
# CHECK-NOALIAS: lbu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x46,0xa5,0x00]
lbu.nz a2, 0(a0)

# CHECK-OBJ: 00a5466b
# CHECK-ALIAS: lbu.nz a2, 0(a0)
# CHECK-NOALIAS: lbu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x46,0xa5,0x00]
lbu.p a2, 0(a0), a0

# CHECK-OBJ: 00a5c66b
# CHECK-ALIAS: lbu.p a2, 0(a1), a0
# CHECK-NOALIAS: lbu.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa5,0x00]
lbu.p a2, 0(a1), a0

# CHECK-OBJ: 02a4c66b
# CHECK-ALIAS: lbu.p a2, 1(s1), a0
# CHECK-NOALIAS: lbu.p a2, 1(s1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa4,0x02]
lbu.p a2, 1(s1), a0

# CHECK-OBJ: 02a9466b
# CHECK-ALIAS: lbu.p a2, 1(s2), a0
# CHECK-NOALIAS: lbu.p a2, 1(s2), a0
# CHECK-ASM: encoding: [0x6b,0x46,0xa9,0x02]
lbu.p a2, 1(s2), a0

# CHECK-OBJ: 06a5c66b
# CHECK-ALIAS: lbu.p a2, 3(a1), a0
# CHECK-NOALIAS: lbu.p a2, 3(a1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa5,0x06]
lbu.p a2, 3(a1), a0

# CHECK-OBJ: 80a4c66b
# CHECK-ALIAS: lbu.p a2, 64(s1), a0
# CHECK-NOALIAS: lbu.p a2, 64(s1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa4,0x80]
lbu.p a2, 64(s1), a0

# CHECK-OBJ: fea4c66b
# CHECK-ALIAS: lbu.p a2, 127(s1), a0
# CHECK-NOALIAS: lbu.p a2, 127(s1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa4,0xfe]
lbu.p a2, 127(s1), a0

# CHECK-OBJ: fea5466b
# CHECK-ALIAS: lbu.nz a2, 127(a0)
# CHECK-NOALIAS: lbu.p a2, 127(a0), a0
# CHECK-ASM: encoding: [0x6b,0x46,0xa5,0xfe]
lbu.nz a2, 127(a0)

# CHECK-OBJ: fea5466b
# CHECK-ALIAS: lbu.nz a2, 127(a0)
# CHECK-NOALIAS: lbu.p a2, 127(a0), a0
# CHECK-ASM: encoding: [0x6b,0x46,0xa5,0xfe]
lbu.p a2, 127(a0), a0

# CHECK-OBJ: fea5c66b
# CHECK-ALIAS: lbu.p a2, 127(a1), a0
# CHECK-NOALIAS: lbu.p a2, 127(a1), a0
# CHECK-ASM: encoding: [0x6b,0xc6,0xa5,0xfe]
lbu.p a2, 127(a1), a0

# CHECK-OBJ: 00a4d66b
# CHECK-ALIAS: lhu.p a2, 0(s1), a0
# CHECK-NOALIAS: lhu.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa4,0x00]
lhu.p a2, 0(s1), a0

# CHECK-OBJ: 00a5566b
# CHECK-ALIAS: lhu.nz a2, 0(a0)
# CHECK-NOALIAS: lhu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x56,0xa5,0x00]
lhu.nz a2, 0(a0)

# CHECK-OBJ: 00a5566b
# CHECK-ALIAS: lhu.nz a2, 0(a0)
# CHECK-NOALIAS: lhu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x56,0xa5,0x00]
lhu.p a2, 0(a0), a0

# CHECK-OBJ: 00a5d66b
# CHECK-ALIAS: lhu.p a2, 0(a1), a0
# CHECK-NOALIAS: lhu.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa5,0x00]
lhu.p a2, 0(a1), a0

# CHECK-OBJ: 02a4d66b
# CHECK-ALIAS: lhu.p a2, 2(s1), a0
# CHECK-NOALIAS: lhu.p a2, 2(s1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa4,0x02]
lhu.p a2, 2(s1), a0

# CHECK-OBJ: 02a9566b
# CHECK-ALIAS: lhu.p a2, 2(s2), a0
# CHECK-NOALIAS: lhu.p a2, 2(s2), a0
# CHECK-ASM: encoding: [0x6b,0x56,0xa9,0x02]
lhu.p a2, 2(s2), a0

# CHECK-OBJ: 06a5d66b
# CHECK-ALIAS: lhu.p a2, 6(a1), a0
# CHECK-NOALIAS: lhu.p a2, 6(a1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa5,0x06]
lhu.p a2, 6(a1), a0

# CHECK-OBJ: 80a4d66b
# CHECK-ALIAS: lhu.p a2, 128(s1), a0
# CHECK-NOALIAS: lhu.p a2, 128(s1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa4,0x80]
lhu.p a2, 128(s1), a0

# CHECK-OBJ: fea4d66b
# CHECK-ALIAS: lhu.p a2, 254(s1), a0
# CHECK-NOALIAS: lhu.p a2, 254(s1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa4,0xfe]
lhu.p a2, 254(s1), a0

# CHECK-OBJ: fea5566b
# CHECK-ALIAS: lhu.nz a2, 254(a0)
# CHECK-NOALIAS: lhu.p a2, 254(a0), a0
# CHECK-ASM: encoding: [0x6b,0x56,0xa5,0xfe]
lhu.nz a2, 254(a0)

# CHECK-OBJ: fea5566b
# CHECK-ALIAS: lhu.nz a2, 254(a0)
# CHECK-NOALIAS: lhu.p a2, 254(a0), a0
# CHECK-ASM: encoding: [0x6b,0x56,0xa5,0xfe]
lhu.p a2, 254(a0), a0

# CHECK-OBJ: fea5d66b
# CHECK-ALIAS: lhu.p a2, 254(a1), a0
# CHECK-NOALIAS: lhu.p a2, 254(a1), a0
# CHECK-ASM: encoding: [0x6b,0xd6,0xa5,0xfe]
lhu.p a2, 254(a1), a0

# CHECK-OBJ: 00a4e66b
# CHECK-ALIAS: lwu.p a2, 0(s1), a0
# CHECK-NOALIAS: lwu.p a2, 0(s1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa4,0x00]
lwu.p a2, 0(s1), a0

# CHECK-OBJ: 00a5666b
# CHECK-ALIAS: lwu.nz a2, 0(a0)
# CHECK-NOALIAS: lwu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x66,0xa5,0x00]
lwu.nz a2, 0(a0)

# CHECK-OBJ: 00a5666b
# CHECK-ALIAS: lwu.nz a2, 0(a0)
# CHECK-NOALIAS: lwu.p a2, 0(a0), a0
# CHECK-ASM: encoding: [0x6b,0x66,0xa5,0x00]
lwu.p a2, 0(a0), a0

# CHECK-OBJ: 00a5e66b
# CHECK-ALIAS: lwu.p a2, 0(a1), a0
# CHECK-NOALIAS: lwu.p a2, 0(a1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa5,0x00]
lwu.p a2, 0(a1), a0

# CHECK-OBJ: 02a4e66b
# CHECK-ALIAS: lwu.p a2, 4(s1), a0
# CHECK-NOALIAS: lwu.p a2, 4(s1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa4,0x02]
lwu.p a2, 4(s1), a0

# CHECK-OBJ: 02a9666b
# CHECK-ALIAS: lwu.p a2, 4(s2), a0
# CHECK-NOALIAS: lwu.p a2, 4(s2), a0
# CHECK-ASM: encoding: [0x6b,0x66,0xa9,0x02]
lwu.p a2, 4(s2), a0

# CHECK-OBJ: 02b5666b
# CHECK-ALIAS: lwu.p a2, 4(a0), a1
# CHECK-NOALIAS: lwu.p a2, 4(a0), a1
# CHECK-ASM: encoding: [0x6b,0x66,0xb5,0x02]
lwu.p a2, 4(a0), a1

# CHECK-OBJ: 06a5e66b
# CHECK-ALIAS: lwu.p a2, 12(a1), a0
# CHECK-NOALIAS: lwu.p a2, 12(a1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa5,0x06]
lwu.p a2, 12(a1), a0

# CHECK-OBJ: 0949e66b
# CHECK-ALIAS: lwu.p a2, 16(s3), s4
# CHECK-NOALIAS: lwu.p a2, 16(s3), s4
# CHECK-ASM: encoding: [0x6b,0xe6,0x49,0x09]
lwu.p a2, 16(s3), s4

# CHECK-OBJ: 80a4e66b
# CHECK-ALIAS: lwu.p a2, 256(s1), a0
# CHECK-NOALIAS: lwu.p a2, 256(s1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa4,0x80]
lwu.p a2, 256(s1), a0

# CHECK-OBJ: fea4e66b
# CHECK-ALIAS: lwu.p a2, 508(s1), a0
# CHECK-NOALIAS: lwu.p a2, 508(s1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa4,0xfe]
lwu.p a2, 508(s1), a0

# CHECK-OBJ: fea5666b
# CHECK-ALIAS: lwu.nz a2, 508(a0)
# CHECK-NOALIAS: lwu.p a2, 508(a0), a0
# CHECK-ASM: encoding: [0x6b,0x66,0xa5,0xfe]
lwu.nz a2, 508(a0)

# CHECK-OBJ: fea5666b
# CHECK-ALIAS: lwu.nz a2, 508(a0)
# CHECK-NOALIAS: lwu.p a2, 508(a0), a0
# CHECK-ASM: encoding: [0x6b,0x66,0xa5,0xfe]
lwu.p a2, 508(a0), a0

# CHECK-OBJ: fea5e66b
# CHECK-ALIAS: lwu.p a2, 508(a1), a0
# CHECK-NOALIAS: lwu.p a2, 508(a1), a0
# CHECK-ASM: encoding: [0x6b,0xe6,0xa5,0xfe]
lwu.p a2, 508(a1), a0

# Numeric register names.

# CHECK-OBJ: 04c6366b
# CHECK-ALIAS: ld.nz a2, 16(a2)
# CHECK-NOALIAS: ld.p a2, 16(a2), a2
# CHECK-ASM: encoding: [0x6b,0x36,0xc6,0x04]
ld.p x12, 16(x12), x12

# CHECK-OBJ: 0ae6b6eb
# CHECK-ALIAS: ld.p a3, 40(a3), a4
# CHECK-NOALIAS: ld.p a3, 40(a3), a4
# CHECK-ASM: encoding: [0xeb,0xb6,0xe6,0x0a]
ld.p x13, 40(x13), x14

# CHECK-OBJ: 01c032eb
# CHECK-ALIAS: ld.p t0, 0(zero), t3
# CHECK-NOALIAS: ld.p t0, 0(zero), t3
# CHECK-ASM: encoding: [0xeb,0x32,0xc0,0x01]
ld.p x5, 0(x0), x28
