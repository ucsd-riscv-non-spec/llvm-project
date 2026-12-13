#!/usr/bin/env python3
"""Measure the gem5 O3 core's latencies and throughputs behind -mtune=pbtb-o3.

Each test is a loop around an inline-asm body of one instruction repeated
(a dependent chain, or independent copies over many registers). The program
runs at two iteration counts, and the cycle difference divided by the extra
instructions is the cost of one instruction. The branch test also divides
the extra cycles by the extra mispredictions. See pbtb-o3.md.

Needs the workspace's nscc and sim on PATH:
    pbtb-o3-microbench.py [--config current] [--dir DIR] [test ...]
"""
import argparse
import re
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

N1, N2 = 100, 300  # loop iterations of the two runs
LEN = 256  # instructions per body
INT = ["t0", "t1", "t2", "t3", "t4", "t5", "t6", "a3", "a4", "a5", "a6", "a7",
       "s2", "s3", "s4", "s5"]
FP = ["ft0", "ft1", "ft2", "ft3", "ft4", "ft5", "ft6", "ft7", "ft8", "ft9",
      "ft10", "ft11", "fs0", "fs1", "fs2", "fs3"]
# Constants for every body: a2 = buffer (buf[0] = &buf), a1 = 1,
# fa1 = fa3 = 1.0, fa2 = 0.0. a0 and fa0 carry chains across iterations.
SETUP = ["li a1, 1", "fcvt.d.l fa1, a1", "fmv.d.x fa2, zero", "fmv.d fa3, fa1"]


def chain(insn, n=LEN):
    return [insn] * n


def spread(fmt, regs, n=LEN):
    return [fmt.format(r=regs[i % len(regs)]) for i in range(n)]


def branches(mask, reps=24):
    # A xorshift in s6 gives each pb a fresh condition bit late, so fetch
    # reaches the pb before its bmovc executes.
    body = []
    for _ in range(reps):
        body += ["slli t0, s6, 13", "xor s6, s6, t0", "srli t0, s6, 7",
                 "xor s6, s6, t0", "slli t0, s6, 17", "xor s6, s6, t0",
                 f"andi t1, s6, {mask}", "bmovs b1, 1f", "bmovt b1, 2f",
                 "bmovc_bne b1, t1, zero", "1: pb b1", "addi t2, t2, 1", "2:"]
    return body


# name -> (body, instructions per measured unit, compressed)
TESTS = {
    "add (latency)": (chain("add a0, a0, a1"), 1, False),
    "add 32-bit (throughput)": (spread("add {r}, {r}, a1", INT), 1, False),
    "c.addi 16-bit (throughput)": (spread("c.addi {r}, 1", INT[:10]), 1, True),
    "ld (load to use)": (chain("ld a0, 0(a0)"), 1, False),
    "ld (throughput)": (spread("ld {r}, 8(a2)", INT), 1, False),
    "sd (throughput)": ([f"sd a1, {8 * (i % 32)}(a2)" for i in range(LEN)], 1, False),
    "sd+ld forwarding (pair)": (["sd a0, 64(a2)", "ld a0, 64(a2)"] * (LEN // 2), 2, False),
    "fld+fmv.x.d (pair)": (["fld fa0, 0(a0)", "fmv.x.d a0, fa0"] * (LEN // 2), 2, False),
    "mul (latency)": (chain("mul a0, a0, a1"), 1, False),
    "mul (throughput)": (spread("mul {r}, {r}, a1", INT), 1, False),
    "div (latency)": (chain("div a0, a0, a1"), 1, False),
    "divw (latency)": (chain("divw a0, a0, a1"), 1, False),
    "div (throughput)": (spread("div {r}, {r}, a1", INT), 1, False),
    "fadd.d (latency)": (chain("fadd.d fa0, fa0, fa2"), 1, False),
    "fadd.d (throughput)": (spread("fadd.d {r}, {r}, fa2", FP), 1, False),
    "fmul.d (latency)": (chain("fmul.d fa0, fa0, fa1"), 1, False),
    "fmadd.d (latency, multiplicand)": (chain("fmadd.d fa0, fa0, fa1, fa2"), 1, False),
    "fmadd.d (latency, addend)": (chain("fmadd.d fa0, fa1, fa2, fa0"), 1, False),
    "fdiv.d (latency)": (chain("fdiv.d fa0, fa0, fa1", 64), 1, False),
    "fdiv.d (throughput)": (spread("fdiv.d {r}, fa3, fa1", FP, 64), 1, False),
    "fsqrt.d (latency)": (chain("fsqrt.d fa0, fa0", 32), 1, False),
    "fsqrt.d (throughput)": (spread("fsqrt.d {r}, fa3", FP, 32), 1, False),
    "fsgnj.d (latency)": (chain("fsgnj.d fa0, fa0, fa1"), 1, False),
    "fmin.d (latency)": (chain("fmin.d fa0, fa0, fa1"), 1, False),
    "fcvt.s.d+fcvt.d.s (pair)": (["fcvt.s.d fa0, fa0", "fcvt.d.s fa0, fa0"] * (LEN // 2), 2, False),
    "fmv.x.d+fmv.d.x (pair)": (["fmv.x.d a0, fa0", "fmv.d.x fa0, a0"] * (LEN // 2), 2, False),
    "feq.d+fcvt.d.l (pair)": (["feq.d a0, fa0, fa1", "fcvt.d.l fa0, a0"] * (LEN // 2), 2, False),
    "pb, random condition": (branches(1), None, False),
    "pb, constant condition": (branches(0), None, False),
}
CLOBBERS = ["a1", "a3", "a4", "a5", "a6", "a7", "t0", "t1", "t2", "t3", "t4",
            "t5", "t6", "s2", "s3", "s4", "s5", "fa1", "fa2", "fa3", *FP, "memory"]


def c_source(body, compressed):
    asm = "\n".join([".option push", ".option rvc" if compressed else ".option norvc",
                     *SETUP, *body, ".option pop"]) + "\n"
    literal = '"' + asm.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'
    clobbers = ", ".join(f'"{c}"' for c in CLOBBERS)
    return f"""#include <stdlib.h>
static long buf[64] __attribute__((aligned(64)));
int main(int argc, char **argv) {{
  long n = atol(argv[1]);
  buf[0] = (long)buf;
  register long *a2 __asm__("a2") = buf;
  register long s6 __asm__("s6") = 0x9E3779B97F4A7C15;
  register long a0 __asm__("a0") = (long)buf;
  register double fa0 __asm__("fa0") = 1.0;
  for (long i = 0; i < n; i++)
    __asm__ volatile({literal}
        : "+r"(s6), "+r"(a0), "+f"(fa0) : "r"(a2) : {clobbers});
  return 0;
}}
"""


def stat(stats, name):
    return int(re.search(rf"^\S*{re.escape(name)}\s+(\d+)", stats, re.M).group(1))


def simulate(exe, n, out):
    subprocess.run(["sim", "--fast", "-o", str(out), str(exe), str(n)],
                   check=True, capture_output=True)
    stats = (out / "stats.txt").read_text()
    return stat(stats, "core.numCycles"), stat(stats, "commit.branchMispredicts")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--config", default="current", help="nscc configuration (default: current)")
    parser.add_argument("--dir", type=Path, help="keep sources, binaries and gem5 output here")
    parser.add_argument("tests", nargs="*", help="substrings of the test names to run (default: all)")
    args = parser.parse_args()
    tests = {name: t for name, t in TESTS.items()
             if not args.tests or any(s in name for s in args.tests)}
    work = args.dir or Path(tempfile.mkdtemp(prefix="pbtb-o3-mb-"))
    work.mkdir(parents=True, exist_ok=True)

    def measure(item):
        index, (name, (body, group, compressed)) = item
        src, exe = work / f"t{index}.c", work / f"t{index}"
        src.write_text(c_source(body, compressed))
        subprocess.run(["nscc", args.config, "-O2", src, "-o", exe], check=True)
        (c1, m1), (c2, m2) = (simulate(exe, n, work / f"t{index}-{n}") for n in (N1, N2))
        cycles, mispredicts = c2 - c1, m2 - m1
        if group is None:
            reps = body.count("1: pb b1") * (N2 - N1)
            return f"{name:34s} {cycles / reps:7.2f} cycles per pb, {mispredicts / reps:.2f} mispredicted"
        unit = "pair" if group == 2 else "inst"
        return f"{name:34s} {cycles * group / (len(body) * (N2 - N1)):7.2f} cycles per {unit}"

    with ThreadPoolExecutor(16) as pool:
        for line in pool.map(measure, enumerate(tests.items())):
            print(line, flush=True)
    random, constant = "pb, random condition", "pb, constant condition"
    if random in tests and constant in tests:
        print("(mispredict penalty: the difference in cycles per pb between the two pb\n"
              " tests over the difference in mispredictions per pb)")
    print(f"files in {work}")


if __name__ == "__main__":
    main()
