#!/usr/bin/env python3
"""Differential compiler fuzzer for Zython (§7 stability & memory safety).

Generates deterministic random pure-Python 3.14 programs exercising arithmetic
(small & big ints, floats, booleans), strings, lists, dicts, sets, tuples,
slicing, comprehensions, closures, generators, classes/inheritance, and
exceptions; runs each under CPython 3.14 and Zython (`zy run`, plus optional
`--memcheck`), reporting any compile failure, crash, or stdout/exit mismatch.

Usage:
    python3 tools/fuzz.py [--zy PATH] [--seeds N] [--start S] [--memcheck]
"""
import argparse
import os
import random
import resource
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def limit_mem():
    cap = 3_500_000_000
    resource.setrlimit(resource.RLIMIT_AS, (cap, cap))


def gen_expr(rng, vars_int, vars_str, depth=0):
    if depth >= 3:
        if rng.random() < 0.6 and vars_int:
            return rng.choice(vars_int)
        return str(rng.choice([0, 1, 2, 3, -1, -5, 7, 13, 100, 10**20]))
    k = rng.randrange(6)
    if k == 0:
        op = rng.choice(["+", "-", "*", "^", "|", "&"])
        a = gen_expr(rng, vars_int, vars_str, depth + 1)
        b = gen_expr(rng, vars_int, vars_str, depth + 1)
        return f"({a} {op} {b})"
    if k == 1:
        a = gen_expr(rng, vars_int, vars_str, depth + 1)
        b = rng.choice([2, 3, 5, 7, -3, -7])
        op = rng.choice(["//", "%"])
        return f"({a} {op} {b})"
    if k == 2:
        a = gen_expr(rng, vars_int, vars_str, depth + 1)
        b = gen_expr(rng, vars_int, vars_str, depth + 1)
        return f"(({a}) if ({a}) < ({b}) else ({b}))"
    if k == 3:
        a = gen_expr(rng, vars_int, vars_str, depth + 1)
        return f"abs({a})"
    if k == 4 and vars_str:
        s = rng.choice(vars_str)
        return f"len({s})"
    return str(rng.randint(-50, 50))


def generate_program(seed):
    rng = random.Random(seed)
    lines = [
        f"# fuzz seed {seed}",
        "out = []",
        "",
        "class Box:",
        "    def __init__(self, val, tag):",
        "        self.val = val",
        "        self.tag = tag",
        "    def bump(self, d):",
        "        self.val = self.val + d",
        "        return self.val",
        "",
        "class SubBox(Box):",
        "    def __init__(self, val, tag, extra):",
        "        super().__init__(val, tag)",
        "        self.extra = extra",
        "    def bump(self, d):",
        "        return super().bump(d) + self.extra",
        "",
        "def make_adder(base):",
        "    acc = base",
        "    def step(x):",
        "        nonlocal acc",
        "        acc += x",
        "        return acc",
        "    return step",
        "",
        "def gen_seq(n, k):",
        "    for i in range(n):",
        "        if (i + k) % 3 != 0:",
        "            yield i * k - (i // 2)",
        "",
    ]

    v_int = ["a", "b", "c"]
    v_str = ["s1", "s2"]
    lines.append(f"a = {rng.randint(-20, 20)}")
    lines.append(f"b = {rng.randint(1, 25)}")
    lines.append(f"c = {rng.choice([0, 1, -7, 2**65 + seed])}")
    w1 = "".join(rng.choices("abcdef0123_- ", k=rng.randint(3, 12)))
    w2 = "".join(rng.choices("xyzABC789 ", k=rng.randint(2, 10)))
    lines.append(f"s1 = {w1!r}")
    lines.append(f"s2 = {w2!r}")

    # Randomized arithmetic & conditionals
    for step in range(4):
        tgt = rng.choice(v_int)
        ex = gen_expr(rng, v_int, v_str, 0)
        lines.append(f"{tgt} = {ex}")
        lines.append(f"out.append({tgt})")

    # Strings & slicing
    lo = rng.randint(-5, 5)
    hi = rng.randint(-5, 10)
    st = rng.choice([-2, -1, 1, 2])
    lines.append(f"s3 = (s1 + ':' + s2)[{lo}:{hi}:{st}]")
    lines.append("out.append(s3)")
    lines.append("out.append('|'.join([x.strip().upper() for x in (s1 + ' ' + s2).split() if len(x) > 0]))")

    # Lists, comprehensions, dicts, sets (sorted for determinism)
    n_loop = rng.randint(4, 12)
    k_mul = rng.randint(2, 7)
    lines.append(f"xs = [i * {k_mul} - {rng.randint(0, 5)} for i in range({n_loop})]")
    lines.append(f"xs.append({rng.randint(-10, 10)})")
    lines.append("xs.reverse()")
    lines.append(f"out.append(xs[{rng.randint(-3, 2)}:{rng.randint(2, 8)}])")
    lines.append("d = {str(i): i * i for i in range(6)}")
    lines.append("d['z'] = sum(xs)")
    lines.append("out.append(sorted(d.items()))")
    lines.append("st_vals = sorted(set(x % 5 for x in xs))")
    lines.append("out.append(st_vals)")

    # Closures & generators
    lines.append(f"adder = make_adder({rng.randint(-10, 10)})")
    lines.append(f"out.append([adder(v) for v in gen_seq({rng.randint(5, 11)}, {rng.randint(1, 5)})])")

    # Classes, inheritance, polymorphic list
    lines.append(f"boxes = [Box({rng.randint(1, 9)}, 'a'), SubBox({rng.randint(1, 9)}, 'b', {rng.randint(1, 4)})]")
    lines.append("out.append([bx.bump(3) for bx in boxes])")

    # Exceptions (ZeroDivisionError, IndexError, KeyError, ValueError)
    lines.append("errs = []")
    lines.append("for denom in [2, 0, -3]:")
    lines.append("    try:")
    lines.append("        errs.append(100 // denom)")
    lines.append("    except ZeroDivisionError:")
    lines.append("        errs.append(-999)")
    lines.append("try:")
    lines.append("    errs.append(xs[999])")
    lines.append("except IndexError:")
    lines.append("    errs.append(-888)")
    lines.append("try:")
    lines.append("    errs.append(d['missing_key'])")
    lines.append("except KeyError:")
    lines.append("    errs.append(-777)")
    lines.append("out.append(errs)")

    # Float arithmetic & round
    f1 = round(rng.uniform(-10.0, 10.0), 2)
    f2 = round(rng.uniform(1.0, 5.0), 2)
    lines.append(f"out.append(round(({f1} * 2.5 + {f2}) / 1.25, 4))")
    lines.append("for item in out:")
    lines.append("    print(item)")
    return "\n".join(lines) + "\n"


def run_seed(zy, seed, memcheck=False):
    src = generate_program(seed)
    with tempfile.TemporaryDirectory(prefix=f"zyfuzz_{seed}_") as td:
        p = os.path.join(td, "prog.py")
        with open(p, "w") as f:
            f.write(src)
        py = subprocess.run(["python3", p], cwd=td, capture_output=True, text=True,
                            timeout=30, preexec_fn=limit_mem)
        env = dict(os.environ, ZY_OPT=os.environ.get("ZY_OPT", "Debug"))
        cmd = [zy, "run"] + (["--memcheck"] if memcheck else []) + [p]
        zr = subprocess.run(cmd, cwd=td, capture_output=True, text=True,
                            env=env, timeout=120, preexec_fn=limit_mem)
        z_err = zr.stderr
        if memcheck:
            if "memcheck: ok" not in z_err:
                return False, f"seed {seed}: memcheck failed:\n{z_err[:400]}", src
            z_err = z_err.replace("memcheck: ok\n", "")
        if py.returncode != zr.returncode or py.stdout != zr.stdout or py.stderr != z_err:
            msg = (f"seed {seed}: MISMATCH rc=({py.returncode},{zr.returncode})\n"
                   f"--- python ---\n{py.stdout[:300]}{py.stderr[:200]}\n"
                   f"--- zython ---\n{zr.stdout[:300]}{z_err[:200]}")
            return False, msg, src
        return True, "", src


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out/bin/zy"))
    ap.add_argument("--seeds", type=int, default=30)
    ap.add_argument("--start", type=int, default=1)
    ap.add_argument("--memcheck", action="store_true")
    args = ap.parse_args()
    passed = 0
    failed = 0
    for s in range(args.start, args.start + args.seeds):
        ok, msg, _ = run_seed(args.zy, s, memcheck=args.memcheck)
        if ok:
            passed += 1
        else:
            failed += 1
            print(msg, flush=True)
    print(f"fuzz: PASS={passed} FAIL={failed} (seeds {args.start}..{args.start + args.seeds - 1})")
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
