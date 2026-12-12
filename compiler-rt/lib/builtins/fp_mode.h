//===----- lib/fp_mode.h - Floaing-point environment mode utilities --C -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file is not part of the interface of this library.
//
// This file defines an interface for accessing hardware floating point
// environment mode.
//
//===----------------------------------------------------------------------===//

#ifndef FP_MODE_H
#define FP_MODE_H

typedef enum {
  CRT_FE_TONEAREST,
  CRT_FE_DOWNWARD,
  CRT_FE_UPWARD,
  CRT_FE_TOWARDZERO
} CRT_FE_ROUND_MODE;

CRT_FE_ROUND_MODE __fe_getround(void);
int __fe_raise_inexact(void);

#if defined(__riscv) && defined(CRT_NS_BRANCHLESS) && \
    (defined(__riscv_f) || defined(__riscv_zfinx))
#define CRT_FE_RISCV_FCSR 1
// Sets fflags.NX when inexact is 1 and returns fcsr as it was, in a single
// CSR access: the rounding mode is in bits 7:5 of the result.
static __inline unsigned __fe_riscv_fcsr_raise_inexact(unsigned inexact) {
  unsigned fcsr;
  __asm__ __volatile__("csrrs %0, fcsr, %1" : "=r"(fcsr) : "r"(inexact));
  return fcsr;
}
#endif

#endif // FP_MODE_H
