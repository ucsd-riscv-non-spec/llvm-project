// RUN: %clang --target=riscv64-unknown-linux-musl -E -dM %s -o - | FileCheck %s
// RUN: %clang --target=riscv32-unknown-elf -E -dM %s -o - | FileCheck %s
// RUN: %clang --target=riscv64-unknown-linux-musl -x assembler-with-cpp -E -dM %s -o - | FileCheck %s

// CHECK: #define __riscv_non_spec 1
