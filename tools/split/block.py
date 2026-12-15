"""Extract a guarded block of a long function into a function that says
whether it handled the case.

    block.py FILE LINE NAME 'sig' 'args' [prelude ...]

LINE is the 1-based line of `    if (...) {` at 4 spaces whose block ends at
the matching `    }`. The block body becomes

    pub fn NAME(sig) CodegenError!bool { prelude...; body; return false; }

with every bare `return;` turned into `return true;` (except inside nested
`fn` bodies), and the block becomes `if (...) { if (try NAME(args)) return; }`.
The new function is appended after the enclosing function.
"""
import re
import sys

path, line, name, sig, args = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
prelude = sys.argv[6:]
L = open(path).read().split("\n")
s = line - 1
assert re.match(r"^    if .*\{$", L[s]) or L[s].startswith("    if ("), L[s]
# The opening `{` may be on a following line (multi-line condition).
o = s
while not L[o].rstrip().endswith("{"):
    o += 1
e = o + 1
while L[e] != "    }":
    e += 1
body = L[o + 1:e]
# Nested fn bodies: keep their returns.
out = []
nested_indent = None
for b in body:
    if nested_indent is not None:
        if b.startswith(" " * nested_indent + "}") and len(b) - len(b.lstrip()) == nested_indent:
            nested_indent = None
        out.append(b)
        continue
    m = re.match(r"^( *)(pub )?fn \w+\(", b)
    if m:
        nested_indent = len(m.group(1))
        out.append(b)
        continue
    out.append(re.sub(r"^(\s*)return;$", r"\1return true;", b).replace(" return;", " return true;") if "return;" in b else b)
fbody = [x[4:] if x.startswith("    ") else x for x in out]
# Enclosing function end.
fe = e
while L[fe] != "}":
    fe += 1
newf = ["", "/// Split out of the function above: true when it handled the call.",
        "pub fn " + name + "(" + sig + ") CodegenError!bool {"] + ["    " + p for p in prelude] + fbody + ["    return false;", "}"]
res = L[:o + 1] + ["        if (try " + name + "(" + args + ")) return;"] + L[e:fe + 1] + newf + L[fe + 1:]
open(path, "w").write("\n".join(res))
print("extracted", e - o - 1, "lines into", name)
