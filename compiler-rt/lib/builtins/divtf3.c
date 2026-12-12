//===-- lib/divtf3.c - Quad-precision division --------------------*- C -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file implements quad-precision soft-float division
// with the IEEE-754 default rounding (to nearest, ties to even).
//
//===----------------------------------------------------------------------===//

#define QUAD_PRECISION
#include "fp_lib.h"

#if defined(CRT_HAS_TF_MODE)

#define NUMBER_OF_HALF_ITERATIONS 4
#define NUMBER_OF_FULL_ITERATIONS 1

#include "fp_div_impl.inc"

#if defined(CRT_HAS_IEEE_TF) && defined(CRT_NS_RISCV)

// Operands that are not normal numbers, and quotients that may overflow or
// be denormal.
static __attribute__((noinline)) fp_t divtf3_special(fp_t a, fp_t b) {
  return __divXf3__(a, b);
}

// __divXf3__ for normal operands and results, without data-dependent
// branches. The only branch tests the operand exponents, and comes after the
// arithmetic.
COMPILER_RT_ABI fp_t __divtf3(fp_t a, fp_t b) {
  const rep_t aRep = toRep(a);
  const rep_t bRep = toRep(b);
  const unsigned int aExponent = (unsigned)(aRep >> significandBits) & maxExponent;
  const unsigned int bExponent = (unsigned)(bRep >> significandBits) & maxExponent;
  const rep_t quotientSign = (aRep ^ bRep) & signBit;
  rep_t aSignificand = (aRep & significandMask) | implicitBit;
  const rep_t bSignificand = (bRep & significandMask) | implicitBit;

  // The quotient's exponent is writtenExponent, or one or two less. Keep it
  // in [1, maxExponent - 1].
  int writtenExponent = (int)(aExponent - bExponent) + exponentBias;
  const bool special = (aExponent - 1U >= maxExponent - 1U) |
                       (bExponent - 1U >= maxExponent - 1U) |
                       ((unsigned)(writtenExponent - 3) >= maxExponent - 3U);

  // The reciprocal, as in __divXf3__ with four half-width iterations and one
  // emulated full-width iteration.
  const rep_t b_UQ1 = bSignificand << (typeWidth - significandBits - 1);
  const half_rep_t b_UQ1_hw = bSignificand >> (significandBits + 1 - HW);
  const half_rep_t C_hw = HALF_REP_C(0x7504F333) << (HW - 32);
  half_rep_t x_UQ0_hw = C_hw - b_UQ1_hw;
  REPEAT_N_TIMES(NUMBER_OF_HALF_ITERATIONS, {
    half_rep_t corr_UQ1_hw = 0 - ((rep_t)x_UQ0_hw * b_UQ1_hw >> HW);
    x_UQ0_hw = (rep_t)x_UQ0_hw * corr_UQ1_hw >> (HW - 1);
  })
  x_UQ0_hw -= 1U;
  rep_t blo = b_UQ1 & loMask;
  rep_t corr_UQ1 = 0U - ((rep_t)x_UQ0_hw * b_UQ1_hw +
                         ((rep_t)x_UQ0_hw * blo >> HW) - REP_C(1));
  rep_t lo_corr = corr_UQ1 & loMask;
  rep_t hi_corr = corr_UQ1 >> HW;
  rep_t x_UQ0 = ((rep_t)x_UQ0_hw * hi_corr << 1) +
                ((rep_t)x_UQ0_hw * lo_corr >> (HW - 1)) - REP_C(2);
  x_UQ0 -= 1U;
  x_UQ0 -= 2U;
  x_UQ0 -= RECIPROCAL_PRECISION;

  rep_t quotient_UQ1, dummy;
  wideMultiply(x_UQ0, aSignificand << 1, &quotient_UQ1, &dummy);

  // Bring the quotient into [1.0, 2.0) as UQ1.SB with masks, not branches.
  const unsigned small = quotient_UQ1 < (implicitBit << 1);
  const unsigned tiny = small & (quotient_UQ1 < implicitBit);
  const rep_t smallMask = -(rep_t)small;
  quotient_UQ1 = ((quotient_UQ1 << tiny) & smallMask) |
                 ((quotient_UQ1 >> 1) & ~smallMask);
  writtenExponent -= (int)(small + tiny);
  rep_t residualLo = (aSignificand << (significandBits + small)) -
                     quotient_UQ1 * bSignificand;

  rep_t absResult = quotient_UQ1 & significandMask;
  absResult |= (rep_t)writtenExponent << significandBits;
  residualLo <<= 1;
  residualLo += absResult & 1; // tie to even
  absResult += residualLo > bSignificand;
  absResult += (absResult < infRep) & (residualLo > (2 + 1) * bSignificand);
  absResult += (absResult < infRep) & (residualLo > (4 + 1) * bSignificand);
  absResult |= quotientSign;

  // Keep the arithmetic ahead of the branch, so that a branch waiting for the
  // operands does not hold it back, and keep the test a single branch.
  uint64_t resultHi = (uint64_t)(absResult >> 64);
  uint64_t resultLo = (uint64_t)absResult;
  unsigned isSpecial = special;
  __asm__ __volatile__("" : "+r"(resultHi), "+r"(resultLo), "+r"(isSpecial));
  if (isSpecial)
    return divtf3_special(a, b);
  return fromRep((rep_t)resultHi << 64 | resultLo);
}

#else

COMPILER_RT_ABI fp_t __divtf3(fp_t a, fp_t b) { return __divXf3__(a, b); }

#endif

#endif
