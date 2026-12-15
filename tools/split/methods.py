"""Move methods of a big struct into part files.

    methods.py FILE STRUCT PLAN.json

PLAN: {"folder": "mod", "parts": {"x.zig": {"doc": "...", "decls": [methods]}}}

Each listed method (at 4 spaces, with the comments right above it) becomes a
top-level `pub fn` in its part; the struct keeps
`pub const name = @import("folder/x.zig").name;`, so `self.name(...)` and
`STRUCT.name` work as before. Every part starts with the file's one-line
top-level consts (paths adjusted), `const STRUCT = @import("../FILE").STRUCT;`,
and an alias for every other member declaration of the struct
(`const n = STRUCT.n;`). Struct-level `var`s are referenced as `STRUCT.v`.
"""
import json
import os
import re
import subprocess
import sys

path, struct, plan_path = sys.argv[1], sys.argv[2], sys.argv[3]
plan = json.load(open(plan_path))
folder = plan["folder"]
L = open(path).read().split("\n")
base_dir = os.path.dirname(path)
fname = os.path.basename(path)

start = next(i for i, l in enumerate(L) if re.match(r"^(pub )?const " + struct + r" = struct", l))
end = next(i for i in range(start + 1, len(L)) if L[i] == "};")

MEM = re.compile(r"^    (pub )?(inline )?(fn|const|var) (\w+)")
members = []
for i in range(start + 1, end):
    m = MEM.match(L[i])
    if m:
        members.append([i, m.group(3), m.group(4), m.group(1) is not None])


def cstart(i):
    s = i
    while s > start + 1 and L[s - 1].lstrip().startswith("//") and L[s - 1].startswith("    "):
        s -= 1
    return s


extent = {}
for k, (i, kind, name, pub) in enumerate(members):
    nxt = cstart(members[k + 1][0]) if k + 1 < len(members) else end
    if kind == "fn":
        e = i
        while L[e] != "    }":
            e += 1
        e += 1
    else:
        e = nxt
    extent[name] = (cstart(i), i, e, kind, pub)

moved = {}
for part, spec in plan["parts"].items():
    for n in spec["decls"]:
        assert n in extent and extent[n][3] == "fn", n
        moved[n] = part

# Header: one-line top-level consts of the file.
header = []
for l in L[:start] + L[end + 1:]:
    m = re.match(r"^(pub )?const (\w+) = [^{]*;$", l)
    if m and m.group(2) != struct:
        line = re.sub(r"^pub ", "", l)
        line = re.sub(r'@import\("([^"]+)"\)', lambda mm: mm.group(0) if mm.group(1) in ("std", "builtin", "root") else '@import("../' + mm.group(1) + '")', line)
        header.append(line)
header_names = {re.match(r"^const (\w+)", h).group(1) for h in header}
# Multi-line top-level decls of the file outside the struct (aliased from the index).
outer = []
for i, l in enumerate(L):
    if start <= i <= end:
        continue
    m = re.match(r"^(pub )?(inline )?(fn|const) (\w+)", l)
    if m and m.group(4) not in header_names and m.group(4) != struct:
        outer.append(m.group(4))
vars_ = [n for n, (s, i, e, k, p) in extent.items() if k == "var"]

os.makedirs(os.path.join(base_dir, folder), exist_ok=True)
for part, spec in plan["parts"].items():
    mine = set(spec["decls"])
    body = []
    for n in spec["decls"]:
        s, i, e, kind, pub = extent[n]
        chunk = [x[4:] if x.startswith("    ") else x for x in L[s:e]]
        k = i - s
        chunk[k] = re.sub(r"^(pub )?", "pub ", chunk[k], count=1)
        body += chunk + [""]
    text = "\n".join(body)
    for v in vars_:
        text = re.sub(r'(?<![.\w@"])' + v + r'(?![\w"])', struct + "." + v, text)
    aliases = ['const %s = @import("../%s").%s;' % (struct, fname, struct)]
    for n, (s, i, e, kind, pub) in extent.items():
        if n in mine or kind == "var":
            continue
        aliases.append("const %s = %s.%s;" % (n, struct, n))
    for n in outer:
        aliases.append('const %s = @import("../%s").%s;' % (n, fname, n))
    doc = ["//! " + x for x in spec["doc"].split("\n")]
    out = doc + ["//!", "//! Methods of `%s` (%s), moved out of the struct; it re-exports them." % (struct, fname), ""] + header + aliases + [""] + text.rstrip("\n").split("\n") + [""]
    open(os.path.join(base_dir, folder, part), "w").write("\n".join(out))

# Rewrite the file: drop moved methods from the struct, add re-exports.
keep = [True] * len(L)
for n, part in moved.items():
    s, i, e, kind, pub = extent[n]
    for x in range(s, e):
        keep[x] = False
res = []
for x, l in enumerate(L):
    if x == end:
        res.append("")
        res.append("    // ── Methods that live in `%s/` ──" % folder)
        for part, spec in plan["parts"].items():
            res.append("    // %s" % part)
            for n in spec["decls"]:
                res.append('    pub const %s = @import("%s/%s").%s;' % (n, folder, part, n))
    if keep[x]:
        # Outer multi-line decls become pub so the parts can alias them.
        m = re.match(r"^(inline )?(fn|const) (\w+)", l)
        if m and not (start <= x <= end) and m.group(3) in outer:
            l = "pub " + l
        res.append(l)
clean = []
for l in res:
    if l == "" and clean and clean[-1] == "":
        continue
    clean.append(l)
open(path, "w").write("\n".join(clean))
here = os.path.dirname(os.path.abspath(__file__))
subprocess.run([sys.executable, os.path.join(here, "fiximports.py"), os.path.join(base_dir, folder)])
subprocess.run([sys.executable, os.path.join(here, "pubmembers.py"), os.path.join(base_dir, folder)])
print("index", path, len(clean))
for part in plan["parts"]:
    print(" ", part, len(open(os.path.join(base_dir, folder, part)).read().split("\n")))
