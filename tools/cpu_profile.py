#!/usr/bin/env python3
"""Name and add up the call stacks `ZY_CPU_PROFILE=<file>` wrote.

Usage: tools/cpu_profile.py <zy binary> <file> [top] [function]

Prints where the samples were (the innermost function, "self") and the
functions on their stacks ("inclusive", each counted once per sample),
named with addr2line (the binary built with -Dframe_pointers=true).
Given a function, it prints instead the paths of callers that lead to it
(up to four calls above it).
"""
import collections
import subprocess
import sys


def main():
    exe, path = sys.argv[1], sys.argv[2]
    top = int(sys.argv[3]) if len(sys.argv) > 3 else 40
    focus = sys.argv[4] if len(sys.argv) > 4 else None
    stacks = [line.split() for line in open(path) if line.strip()]
    addrs = sorted({a for st in stacks for a in st})
    names = {}
    # (Return addresses point after the call: one byte back is in it.)
    query = [hex(int(a, 16) - 1) if i else a for st in stacks for i, a in enumerate(st)]
    uniq = sorted(set(query))
    out = subprocess.run(["addr2line", "-f", "-e", exe] + [], input="\n".join(uniq), capture_output=True, text=True).stdout.split("\n")
    for i, a in enumerate(uniq):
        fn = out[2 * i] if 2 * i < len(out) else "?"
        names[a] = fn.split("__anon")[0]
    self_c = collections.Counter()
    incl = collections.Counter()
    callers = collections.Counter()
    for st in stacks:
        q = [hex(int(a, 16) - 1) if i else a for i, a in enumerate(st)]
        fns = [names.get(a, "?") for a in q]
        if not fns:
            continue
        if focus is not None and focus in fns:
            i = fns.index(focus)
            callers[" <- ".join(f.split(".")[-1] for f in fns[i + 1:i + 5])] += 1
        self_c[fns[0]] += 1
        for f in set(fns):
            incl[f] += 1
    n = len(stacks)
    print(f"{n} samples")
    if focus is not None:
        for f, c in callers.most_common(top):
            print(f"{100 * c / n:5.1f}% {f}")
        return
    print("--- self")
    for f, c in self_c.most_common(top):
        print(f"{100 * c / n:5.1f}% {f}")
    print("--- inclusive")
    for f, c in incl.most_common(top):
        print(f"{100 * c / n:5.1f}% {f}")


main()
