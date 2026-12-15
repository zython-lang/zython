"""Split a big Zig file into parts in a folder, leaving the file as an index.

    split.py FILE PLAN.json

PLAN: {"folder": "stmt", "parts": {"blocks.zig": {"doc": "...", "decls": [...]}}}

- Each listed top-level declaration (with the comment lines right above it)
  moves to its part and becomes `pub`.
- Every part starts with a copy of the file's one-line top-level `const`s
  (imports and aliases; `@import` paths adjusted to the folder), then an
  alias for every declaration that lives elsewhere (other parts and what
  stays in the index), so the moved code reads exactly as before.
- Container-level `var`s cannot be aliased by value: other files refer to
  them through the file that owns them (`owner.name`).
- The index keeps what is not moved (made `pub` so parts can alias it) and
  re-exports every moved declaration under its old name and visibility.
"""
import json
import os
import re
import sys

path, plan_path = sys.argv[1], sys.argv[2]
plan = json.load(open(plan_path))
folder = plan["folder"]
src = open(path).read().split("\n")
base_dir = os.path.dirname(path)
idx_name = os.path.basename(path)

DECL = re.compile(r'^(pub )?(inline )?(fn|const|var)\s+(@"[^"]+"|\w+)')


def parse(lines):
    """Top-level declarations: [comment_start, decl_line, end_excl, kind, name, pub].
    A declaration runs until the next top-level item (declaration, `test`,
    `comptime`) or its leading comments; trailing blank lines go with it."""
    heads = []
    for i, l in enumerate(lines):
        m = DECL.match(l)
        if m:
            heads.append([i, m.group(3), m.group(4), m.group(1) is not None])
        elif l.startswith("test ") or l.startswith("comptime"):
            heads.append([i, "other", "#%d" % i, False])

    def cstart(i):
        s = i
        while s > 0 and lines[s - 1].startswith("//") and not lines[s - 1].startswith("//!"):
            s -= 1
        return s
    out = []
    for k, (i, kind, name, pub) in enumerate(heads):
        end = cstart(heads[k + 1][0]) if k + 1 < len(heads) else len(lines)
        # The last declaration of the file stops at its own closing line.
        if k + 1 == len(heads):
            j = end
            while j > i and lines[j - 1].strip() == "":
                j -= 1
            end = j
        out.append([cstart(i), i, end, kind, name, pub])
    return out


decls = parse(src)
by_name = {d[4]: d for d in decls}
moved = {}
for part, spec in plan["parts"].items():
    for n in spec["decls"]:
        if n not in by_name:
            sys.exit("not a top-level declaration: " + n)
        if n in moved:
            sys.exit("listed twice: " + n)
        moved[n] = part

# One-line consts that stay: the shared header (imports, type aliases).
header = []
def one_line(d):
    s, i, e, kind, name, pub = d
    return kind == "const" and src[i].rstrip().endswith(";") and all(x.strip() == "" for x in src[i + 1:e])


for d in decls:
    s, i, e, kind, name, pub = d
    if one_line(d) and name not in moved:
        line = src[i]
        line = re.sub(r'^pub ', '', line)

        def fix(m):
            p = m.group(1)
            if p in ("std", "builtin", "root") or not p.endswith(".zig") and "/" not in p:
                return m.group(0)
            return '@import("../' + p + '")'
        line = re.sub(r'@import\("([^"]+)"\)', fix, line)
        header.append(line)
header_names = {d[4] for d in decls if one_line(d) and d[4] not in moved}

vars_owner = {}
for s, i, e, kind, name, pub in decls:
    if kind == "var":
        vars_owner[name] = moved.get(name, None)


def ident(n):
    return n


def make_pub(text_lines):
    first = text_lines
    return first


os.makedirs(os.path.join(base_dir, folder), exist_ok=True)
parts_text = {}
for part, spec in plan["parts"].items():
    body = []
    for n in spec["decls"]:
        s, i, e, kind, name, pub = by_name[n]
        chunk = src[s:e]
        k = i - s
        if not pub:
            chunk[k] = "pub " + chunk[k]
        body += chunk + [""]
    parts_text[part] = body

for part, spec in plan["parts"].items():
    mine = set(spec["decls"])
    aliases = []
    for s, i, e, kind, name, pub in decls:
        if name in mine or name in header_names or kind in ("var", "other"):
            continue
        if name in moved:
            aliases.append('const %s = @import("%s").%s;' % (name, moved[name], name))
        else:
            aliases.append('const %s = @import("../%s").%s;' % (name, idx_name, name))
    body = parts_text[part]
    text = "\n".join(body)
    # Container-level vars owned elsewhere: qualify the references.
    quals = []
    for v, owner in vars_owner.items():
        if v in mine:
            continue
        if re.search(r'(?<![.\w@"])' + re.escape(v) + r'(?![\w"])', text):
            mod = "__vars_" + (owner[:-4] if owner else idx_name[:-4])
            target = owner if owner else "../" + idx_name
            q = 'const %s = @import("%s");' % (mod, target)
            if q not in quals:
                quals.append(q)
            text = re.sub(r'(?<![.\w@"])' + re.escape(v) + r'(?![\w"])', mod + "." + v, text)
    doc = ["//! " + l for l in spec["doc"].split("\n")]
    out = doc + ["//!", "//! Part of `%s` (split from it; the index re-exports every name)." % idx_name, ""] + header + quals + aliases + [""] + text.rstrip("\n").split("\n") + [""]
    open(os.path.join(base_dir, folder, part), "w").write("\n".join(out))
import subprocess
subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "fiximports.py"), os.path.join(base_dir, folder)])
subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "pubmembers.py"), os.path.join(base_dir, folder)])

# The index: drop moved declarations, make the rest pub, re-export.
keep = [True] * len(src)
for s, i, e, kind, name, pub in decls:
    if name in moved:
        for x in range(s, e):
            keep[x] = False
idx = []
for x, l in enumerate(src):
    if not keep[x]:
        continue
    m = DECL.match(l)
    if m and m.group(1) is None:
        l = "pub " + l
    idx.append(l)
itext = "\n".join(idx)
for v, owner in vars_owner.items():
    if owner is None:
        continue
    if re.search(r'(?<![.\w@"])' + re.escape(v) + r'(?![\w"])', itext):
        itext = re.sub(r'(?<![.\w@"])' + re.escape(v) + r'(?![\w"])', "__vars_" + owner[:-4] + "." + v, itext)
        line = '\nconst __vars_%s = @import("%s/%s");' % (owner[:-4], folder, owner)
        if line not in itext:
            itext += line
idx = itext.split("\n")
# Collapse runs of blank lines left behind.
clean = []
for l in idx:
    if l == "" and clean and clean[-1] == "":
        continue
    clean.append(l)
reexp = ["", "// ── Re-exported from the parts in `%s/` ──" % folder]
for part, spec in plan["parts"].items():
    reexp.append("// %s" % part)
    for n in spec["decls"]:
        s, i, e, kind, name, pub = by_name[n]
        if kind == "other":
            continue
        if kind == "var":
            reexp.append('pub const %s = &@import("%s/%s").%s;' % (name, folder, part, name))
            continue
        reexp.append('%sconst %s = @import("%s/%s").%s;' % ("pub " if pub else "pub ", name, folder, part, name))
open(path, "w").write("\n".join(clean).rstrip("\n") + "\n" + "\n".join(reexp) + "\n")
print("index", path, "lines", len(clean) + len(reexp))
for part in plan["parts"]:
    print(" ", part, len(open(os.path.join(base_dir, folder, part)).read().split("\n")))
