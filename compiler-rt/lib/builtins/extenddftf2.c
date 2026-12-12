//===-- lib/extenddftf2.c - double -> quad conversion -------------*- C -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#define QUAD_PRECISION
#include "fp_lib.h"

#if defined(CRT_HAS_TF_MODE)
#define SRC_DOUBLE
#define DST_QUAD
#include "fp_extend_impl.inc"

#if defined(CRT_NS_RISCV) && defined(CRT_HAS_IEEE_TF)

// Denormal operands.
static __attribute__((noinline)) dst_t extenddftf2_special(src_t a) {
  return __extendXfYf2__(a);
}

// Normal numbers, zeros, infinities and NaNs without branching. The only
// branch tests for a denormal operand, and comes after the arithmetic.
COMPILER_RT_ABI dst_t __extenddftf2(src_t a) {
  const src_rep_t aRep = srcToRep(a);
  const src_rep_t srcExp = aRep >> 52 & 0x7ff;
  const src_rep_t srcSigFrac = aRep & ((UINT64_C(1) << 52) - 1);
  // A zero exponent stays zero and an infinite exponent becomes infinite.
  const uint64_t dstExp =
      ((srcExp + (0x3fff - 0x3ff)) & -(uint64_t)(srcExp != 0)) |
      (0x7fff & -(uint64_t)(srcExp == 0x7ff));
  uint64_t resultHi = (aRep >> 63) << 63 | dstExp << 48 | srcSigFrac >> 4;
  uint64_t resultLo = srcSigFrac << 60;
  unsigned isSpecial = (srcExp == 0) & (srcSigFrac != 0);
  __asm__ __volatile__("" : "+r"(resultHi), "+r"(resultLo), "+r"(isSpecial));
  if (isSpecial)
    return extenddftf2_special(a);
  return dstFromRep((dst_rep_t)resultHi << 64 | resultLo);
}

#else
COMPILER_RT_ABI dst_t __extenddftf2(src_t a) { return __extendXfYf2__(a); }
#endif

#endif
