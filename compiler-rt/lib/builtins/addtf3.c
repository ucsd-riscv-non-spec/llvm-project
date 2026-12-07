//===-- lib/addtf3.c - Quad-precision addition --------------------*- C -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file implements quad-precision soft-float addition.
//
//===----------------------------------------------------------------------===//

#define QUAD_PRECISION
#include "fp_lib.h"

#if defined(CRT_HAS_TF_MODE)
#include "fp_add_impl.inc"

#if defined(CRT_HAS_IEEE_TF) && defined(CRT_FE_RISCV_FCSR)

// Zero, denormal, infinite and NaN operands.
static __attribute__((noinline)) fp_t addtf3_special(fp_t a, fp_t b) {
  return __addXf3__(a, b);
}

// The leading zeros of a nonzero a below 2^116, from the exponents of three
// exact (so flag-free) integer-to-double conversions that run in parallel,
// rather than the long integer sequence that clz needs without Zbb.
#if defined(__riscv_d)
static __inline int clz116(rep_t a) {
  const uint64_t hi = (uint64_t)(a >> 64);
  const uint64_t mid = (uint64_t)a >> 32, low = (uint64_t)a & 0xffffffff;
  union {
    double d;
    uint64_t u;
  } eHi = {.d = (double)hi}, eMid = {.d = (double)mid}, eLow = {.d = (double)low};
  const int64_t useHi = -(int64_t)(hi != 0), useMid = -(int64_t)(mid != 0);
  // The position of the leading one, plus 1023.
  const int64_t top = (useHi & ((int64_t)(eHi.u >> 52) + 64)) |
                      (~useHi & useMid & ((int64_t)(eMid.u >> 52) + 32)) |
                      (~useHi & ~useMid & (int64_t)(eLow.u >> 52));
  return (int)(127 + 1023 - top);
}
#endif

// Addition without data-dependent branches, for normal operands whose sum
// cannot overflow or be denormal before rounding. The only branch tests the
// operands, and comes after the arithmetic.
COMPILER_RT_ABI fp_t __addtf3(fp_t a, fp_t b) {
  rep_t aRep = toRep(a);
  rep_t bRep = toRep(b);
  const rep_t aAbs = aRep & absMask;
  const rep_t bAbs = bRep & absMask;

  // Make a the operand with the larger magnitude.
  const rep_t swap = (aRep ^ bRep) & -(rep_t)(bAbs > aAbs);
  aRep ^= swap;
  bRep ^= swap;
  int aExponent = (int)(aRep >> significandBits & maxExponent);
  const int bExponent = (int)(bRep >> significandBits & maxExponent);

  // Cancellation shifts left by at most significandBits + 3, and a carry
  // right by one, so an exponent in [significandBits + 4, maxExponent - 2]
  // keeps the result normal and finite before rounding.
  const bool special =
      (bExponent == 0) |
      ((unsigned)(aExponent - (significandBits + 4)) >
       (unsigned)(maxExponent - 2 - (significandBits + 4)));

  const rep_t aSignificand = ((aRep & significandMask) | implicitBit) << 3;
  rep_t bSignificand = ((bRep & significandMask) | implicitBit) << 3;
  const rep_t resultSign = aRep & signBit;
  const rep_t negate = -(rep_t)((aRep ^ bRep) >> (typeWidth - 1));

  // Align b, keeping a sticky bit. Shifting by typeWidth - 1 leaves only the
  // sticky bit, as any larger shift would.
  unsigned align = (unsigned)(aExponent - bExponent);
  align = align < typeWidth - 1 ? align : typeWidth - 1;
  bSignificand = bSignificand >> align |
                 ((bSignificand & ((REP_C(1) << align) - 1)) != 0);

  rep_t sig = aSignificand + ((bSignificand ^ negate) - negate);

  // A carry out of an addition: shift right by one, keeping a sticky bit.
  const unsigned carry = (unsigned)(sig >> (significandBits + 4)) & 1;
  sig = sig >> carry | (sig & carry);
  aExponent += carry;

  // Cancellation in a subtraction: shift left to restore the implicit bit.
  // An exact zero is +0.
  #if defined(__riscv_d)
  const int shift = clz116(sig | 1) - rep_clz(implicitBit << 3);
#else
  const int shift = rep_clz(sig | 1) - rep_clz(implicitBit << 3);
#endif
  const rep_t keep = -(rep_t)(sig != 0);
  sig <<= shift;
  aExponent -= shift;

  rep_t result = ((sig >> 3 & significandMask) |
                  (rep_t)aExponent << significandBits | resultSign) & keep;
  const unsigned roundGuardSticky = (unsigned)sig & 0x7;

  // Keep the arithmetic ahead of the branch, so that a branch waiting for the
  // operands does not hold it back, and keep the test a single branch.
  uint64_t resultHi = (uint64_t)(result >> 64), resultLo = (uint64_t)result;
  unsigned isSpecial = special;
  __asm__ __volatile__("" : "+r"(resultHi), "+r"(resultLo), "+r"(isSpecial));
  result = (rep_t)resultHi << 64 | resultLo;
  if (isSpecial)
    return addtf3_special(a, b);

  // An exact sum needs neither the rounding mode nor the inexact flag, so
  // skip the CSR access, which serializes the pipeline.
  if (roundGuardSticky == 0)
    return fromRep(result);

  // Read the rounding mode and raise inexact with one CSR access, and round
  // without branching. Modes other than RTZ, RDN and RUP round to nearest,
  // like __fe_getround.
  const unsigned frm = __fe_riscv_fcsr_raise_inexact(1) >> 5 & 7;
  const bool nearest = (frm == 0) | (frm > 3);
  const bool halfUp = (roundGuardSticky > 0x4) |
                      ((roundGuardSticky == 0x4) & (bool)(result & 1));
  const bool negative = resultSign != 0;
  result += (nearest & halfUp) | ((frm == 2) & negative) | ((frm == 3) & !negative);
  return fromRep(result);
}

#else

COMPILER_RT_ABI fp_t __addtf3(fp_t a, fp_t b) {
  return __addXf3__(a, b);
}

#endif

#endif
