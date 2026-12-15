"""Write .docs/MAPA_CODIGO.md: the map of the compiler's source.

    python3 tools/code_map.py

The hand-written part (pipeline and "where to change what") is kept in
.docs/MAPA_CODIGO.head.md; this script appends, for every directory and
file under src/, the file's description (its `//!` header or first comment
lines), its size, and every top-level function and type it declares. For
the runtime text pieces (codegen/runtime/, codegen/rt_capi/) it lists the
declarations of the generated runtime they contain. Run it after moving or
adding code so the map never goes stale.
"""
import os
import re

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SRC = os.path.join(ROOT, "src")
HEAD = os.path.join(ROOT, ".docs", "MAPA_CODIGO.head.md")
OUT = os.path.join(ROOT, ".docs", "MAPA_CODIGO.md")

DECL = re.compile(r"^(?:pub )?(?:inline )?(?:export )?(fn|const|var) (@\"[^\"]+\"|\w+)")


def describe(lines):
    out = []
    for l in lines[:40]:
        s = l.strip()
        if s.startswith("//!") or (s.startswith("//") and not s.startswith("// ----")):
            t = s.lstrip("/!").strip()
            if t:
                out.append(t)
            elif out:
                break
        elif s == "" and not out:
            continue
        elif s.startswith("// ----"):
            continue
        else:
            break
    text = " ".join(out)
    return text[:400] + ("…" if len(text) > 400 else "")


def decls(lines, runtime_text):
    fns, types_, consts = [], [], []
    for l in lines:
        if runtime_text:
            m = re.match(r"^(?:    )?(?:pub )?(?:inline )?(?:export )?(fn|const|var) (\w+)", l)
        else:
            m = DECL.match(l)
        if not m:
            continue
        kind, name = m.group(1), m.group(2)
        if kind == "fn":
            fns.append(name)
        elif kind == "const":
            rest = l.split("=", 1)[1] if "=" in l else ""
            if re.search(r"\b(struct|enum|union)\b", rest) or re.match(r"^\s*fn\b", rest):
                types_.append(name)
            elif "@import" not in rest and not re.match(r"^\s*&?[\w.]+;\s*$", rest):
                consts.append(name)
    return fns, types_, consts


def piece_docs():
    """Descriptions of the runtime text pieces, from the comments above each
    `@embedFile` in their index (runtime.zig, rt_capi.zig)."""
    docs = {}
    for idx in ("runtime.zig", "rt_capi.zig"):
        p = os.path.join(SRC, "codegen", idx)
        pending = []
        for l in open(p).read().split("\n"):
            s = l.strip()
            m = re.match(r'@embedFile\("([^"]+)"\)', s)
            if m:
                docs[os.path.join("src", "codegen", m.group(1))] = " ".join(pending)
                pending = []
            elif s.startswith("//") and not s.startswith("//!"):
                pending.append(s.lstrip("/").strip())
            else:
                pending = []
    return docs


def main():
    pdocs = piece_docs()
    out = []
    if os.path.exists(HEAD):
        out.append(open(HEAD).read().rstrip("\n"))
    out.append("")
    out.append("---")
    out.append("")
    out.append("# Inventario completo de `src/` (generado por `tools/code_map.py`)")
    out.append("")
    total = 0
    for d, subdirs, files in sorted(os.walk(SRC)):
        subdirs.sort()
        zigs = sorted(f for f in files if f.endswith(".zig"))
        if not zigs:
            continue
        rel = os.path.relpath(d, ROOT)
        out.append("## `%s/`" % rel)
        out.append("")
        for f in zigs:
            p = os.path.join(d, f)
            lines = open(p, errors="replace").read().split("\n")
            total += len(lines)
            runtime_text = os.path.basename(d) in ("runtime", "rt_capi")
            desc = pdocs.get(os.path.join(rel, f)) or describe(lines)
            fns, tys, cs = decls(lines, runtime_text)
            out.append("### `%s` (%d líneas)" % (os.path.join(rel, f), len(lines)))
            if desc:
                out.append(desc)
            if tys:
                out.append("")
                out.append("- **Tipos:** " + ", ".join("`%s`" % t for t in tys))
            if fns:
                out.append("- **Funciones:** " + ", ".join("`%s`" % t for t in fns))
            if cs and len(cs) <= 40:
                out.append("- **Constantes:** " + ", ".join("`%s`" % t for t in cs))
            elif cs:
                out.append("- **Constantes:** %d (%s, …)" % (len(cs), ", ".join("`%s`" % t for t in cs[:15])))
            out.append("")
    out.append("_Total: %d líneas en `src/`._" % total)
    open(OUT, "w").write("\n".join(out) + "\n")
    print("wrote", OUT, "(%d lines of source mapped)" % total)


if __name__ == "__main__":
    main()
