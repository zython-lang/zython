"""Extract the large arms of a function-level `switch (node.kind)` into
functions of their own.

    arms.py FILE FUNC 'sig' TAG=newName [TAG=newName ...]

`sig` is the parameter list and return type of the new functions, e.g.
'self: *Codegen, node: *Node, scope: *Scope) CodegenError!void'; the call
that replaces each arm passes `self, node, scope`. Arms are recognised at
8 spaces of indentation (`        .tag => {` ... `        },`). The new
functions are appended right after FUNC, with the doc line
`/// `.tag` in FUNC.`
"""
import re
import sys

path, func, sig = sys.argv[1], sys.argv[2], sys.argv[3]
wanted = dict(a.split("=") for a in sys.argv[4:])
L = open(path).read().split("\n")

# The function's extent.
start = next(i for i, l in enumerate(L) if re.match(r"^(pub )?fn " + re.escape(func) + r"\(", l))
end = next(i for i in range(start + 1, len(L)) if L[i] == "}")
args = ", ".join(p.split(":")[0].strip() for p in sig.split(")")[0].split(","))

new_funcs = []
i = start
out_body = []
while i <= end:
    l = L[i]
    m = re.match(r"^        (\.[\w]+(?:, \.[\w]+)*) => \{$", l)
    if m and start < i < end:
        tags = m.group(1)
        first = tags.split(",")[0].strip()[1:]
        if first in wanted:
            j = i + 1
            while L[j] != "        },":
                j += 1
            body = L[i + 1:j]
            name = wanted[first]
            # Dedent 8 -> 4.
            fbody = [b[8:] if b.startswith("        ") else b.lstrip() if b.strip() == "" else b for b in body]
            new_funcs.append(["", "/// `" + tags + "` in `" + func + "`.",
                              "pub fn " + name + "(" + sig + " {"] + fbody + ["}"])
            out_body.append("        " + tags + " => return " + name + "(" + args + "),")
            i = j + 1
            continue
    out_body.append(l)
    i += 1

missing = set(wanted) - {f[2].split("(")[0].split()[-1] for f in new_funcs} - set()
done = {f[1].split("`")[1].split(",")[0].strip()[1:] for f in new_funcs}
if set(wanted) - done:
    sys.exit("arms not found: " + ", ".join(sorted(set(wanted) - done)))
res = L[:start] + out_body + sum(new_funcs, []) + L[end + 1:]
open(path, "w").write("\n".join(res))
print("extracted", len(new_funcs), "arms from", func)
