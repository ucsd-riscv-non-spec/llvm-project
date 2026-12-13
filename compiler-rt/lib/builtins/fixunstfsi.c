//===-- fixunstfsi.c - Implement __fixunstfsi -----------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#define QUAD_PRECISION
#include "fp_lib.h"

#if defined(CRT_HAS_TF_MODE)
typedef su_int fixuint_t;
#include "fp_fixuint_impl.inc"

#if defined(CRT_NS_RISCV) && defined(CRT_HAS_IEEE_TF)
// __fixuint without branches.
COMPILER_RT_ABI su_int __fixunstfsi(fp_t a) {
  const rep_t aRep = toRep(a);
  const uint64_t hi = (uint64_t)(aRep >> 64);
  const int exponent = (int)(hi >> 48 & maxExponent) - exponentBias;
  // The significand's top 49 bits, enough for any result below 2^32.
  const uint64_t significand = (hi & ((UINT64_C(1) << 48) - 1)) | UINT64_C(1) << 48;
  const unsigned shift = (unsigned)(48 - exponent);
  su_int result = (su_int)(significand >> (shift & 63));
  // Saturate from 2^32 up, and give zero for negative numbers and below 1.
  result |= -(su_int)(exponent >= 32);
  result &= -(su_int)!((hi >> 63) | (exponent < 0));
  return result;
}
#else
COMPILER_RT_ABI su_int __fixunstfsi(fp_t a) { return __fixuint(a); }
#endif
#endif
