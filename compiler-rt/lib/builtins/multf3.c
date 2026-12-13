//===-- lib/multf3.c - Quad-precision multiplication --------------*- C -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file implements quad-precision soft-float multiplication
// with the IEEE-754 default rounding (to nearest, ties to even).
//
//===----------------------------------------------------------------------===//

#define QUAD_PRECISION
#include "fp_lib.h"

#if defined(CRT_HAS_TF_MODE)
#include "fp_mul_impl.inc"

#if defined(CRT_HAS_IEEE_TF) && defined(CRT_NS_RISCV)

// Operands that are not normal numbers, and products that may overflow or
// be denormal.
static __attribute__((noinline)) fp_t multf3_special(fp_t a, fp_t b) {
  return __mulXf3__(a, b);
}

// Multiplication without data-dependent branches. The only branch tests the
// operand exponents, and comes after the arithmetic.
COMPILER_RT_ABI fp_t __multf3(fp_t a, fp_t b) {
  const rep_t aRep = toRep(a);
  const rep_t bRep = toRep(b);
  const unsigned aExponent = (unsigned)(aRep >> significandBits) & maxExponent;
  const unsigned bExponent = (unsigned)(bRep >> significandBits) & maxExponent;
  const rep_t productSign = (aRep ^ bRep) & signBit;

  // The product's exponent is productExponent or one more. Keep it in
  // [1, maxExponent - 1] before rounding.
  int productExponent = (int)(aExponent + bExponent) - exponentBias;
  const bool special = (aExponent - 1U >= maxExponent - 1U) |
                       (bExponent - 1U >= maxExponent - 1U) |
                       ((unsigned)(productExponent - 1) >= maxExponent - 2U);

  const rep_t aSignificand = (aRep & significandMask) | implicitBit;
  const rep_t bSignificand = (bRep & significandMask) | implicitBit;
  rep_t productHi, productLo;
  wideMultiply(aSignificand, bSignificand << exponentBits, &productHi,
               &productLo);

  // Normalize: shift left by one unless the implicit bit is already set.
  const unsigned top = (unsigned)(productHi >> significandBits) & 1;
  const unsigned shift = top ^ 1;
  productHi = productHi << shift | (productLo >> (typeWidth - 1) & shift);
  productLo <<= shift;
  productExponent += top;

  productHi &= significandMask;
  productHi |= (rep_t)productExponent << significandBits;
  productHi |= productSign;

  // Round to nearest, ties to even.
  productHi += (productLo > signBit) |
               ((productLo == signBit) & (unsigned)productHi & 1);

  // Keep the arithmetic ahead of the branch, so that a branch waiting for the
  // operands does not hold it back, and keep the test a single branch.
  uint64_t resultHi = (uint64_t)(productHi >> 64);
  uint64_t resultLo = (uint64_t)productHi;
  unsigned isSpecial = special;
  __asm__ __volatile__("" : "+r"(resultHi), "+r"(resultLo), "+r"(isSpecial));
  if (isSpecial)
    return multf3_special(a, b);
  return fromRep((rep_t)resultHi << 64 | resultLo);
}

#else

COMPILER_RT_ABI fp_t __multf3(fp_t a, fp_t b) { return __mulXf3__(a, b); }

#endif

#endif
