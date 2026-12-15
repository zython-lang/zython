#!/usr/bin/env python3
"""Writes the timings of one run of tests/bench/clasicos/tabla.sh into the
website (zython-site-dist/).

    ./tests/bench/clasicos/tabla.sh > table.txt
    tools/site_timings.py table.txt --collatz-wasm 4.0

Fills the tables of the home page and /benchmarks/, the "same line" bars (sum
of squares: Codon, Zython and the CPython sentence), the sieve on the home
page and in the tour (CPython and Zython) and the 0.1.0 blog post (sum of
squares). `--collatz-wasm` is the time of the playground example in the
browser (tests/playground_tests measures it), in seconds.

Every cell is found by its row and column, so it can be run again on a site
that is already filled in.
"""
import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def resolve_site(explicit=None):
    cands = [
        explicit,
        os.environ.get("ZYTHON_SITE_DIR"),
        ROOT / "zython-site-dist",
        ROOT.parent / "WebSite" / "zython-site-dist",
        ROOT.parent.parent / "WebSite" / "zython-site-dist",
    ]
    for c in cands:
        if c and (Path(c) / "index.html").is_file():
            return Path(c).resolve()
    sys.exit("site_timings.py: website directory not found (pass --site or set ZYTHON_SITE_DIR)")


SITE = ROOT / "zython-site-dist"
LANGS = ["cpython", "codon", "mojo", "zig", "zython"]
# Name in tabla.sh -> row name on the pages.
ROWS = {
    "nbody": "n-body",
    "spectral_norm": "spectral-norm",
    "fannkuch": "fannkuch-redux",
    "binary_trees": "binary-trees",
    "sieve": "sieve (1e8)",
    "sum_squares": "sum of squares (1e9)",
}


def read_table(path):
    t = {}
    for line in Path(path).read_text().splitlines():
        p = line.split()
        if len(p) == 6 and p[0] in ROWS:
            t[p[0]] = dict(zip(LANGS, p[1:]))
    missing = set(ROWS) - set(t)
    if missing:
        sys.exit(f"missing rows in {path}: {', '.join(sorted(missing))}")
    return t


def seconds(v):
    """'1.234' -> 1.234; '—' -> None; '0.5!' (different output) -> 0.5;
    '100+' (lower bound: CPython on the sum of squares) -> 100."""
    v = v.rstrip("!+")
    return None if v in ("—", "-") else float(v)


def fmt(s):
    # Por debajo del segundo, miliseconds: 0,197 y 0,203 no son lo mismo.
    if s >= 100:
        return f"{s:.0f}"
    if s >= 10:
        return f"{s:.1f}"
    if s >= 1:
        return f"{s:.2f}"
    return f"{s:.3f}"


def cell(v, notes):
    """The content of one table cell."""
    if v in ("—", "-"):
        notes.add("—")
        return '<span class="muted" title="Does not compile">—</span>'
    if v.endswith("+"):
        return f"{fmt(seconds(v))}+"
    if v.endswith("!"):
        notes.add("!")
        return f'<span title="Wrong result">{fmt(seconds(v))}*</span>'
    return fmt(float(v))


def fill_row(html, row_name, values, width):
    """Replaces the last `width` <td class="num..."> cells of the row."""
    pat = re.compile(r'(<tr><th scope="row"[^>]*>' + re.escape(row_name) + r'</th>)(.*?)(</tr>)')
    m = pat.search(html)
    if not m:
        sys.exit(f"row not found: {row_name!r}")
    cells = list(re.finditer(r'(<td class="num[^"]*">)(.*?)(</td>)', m.group(2)))
    if len(cells) != width:
        sys.exit(f"row {row_name!r} has {len(cells)} cells, expected {width}")
    body = m.group(2)
    for c, v in reversed(list(zip(cells, values))):
        body = body[: c.start(2)] + v + body[c.end(2):]
    return html[: m.start(2)] + body + html[m.end(2):]


def table_note(notes):
    parts = []
    if "!" in notes:
        parts.append("* prints a wrong result (a 64-bit integer overflows)")
    if "—" in notes:
        parts.append("— does not compile")
    return ("; ".join(parts) + ".") if parts else ""


def as_text(v):
    """A time inside a sentence: '100+' stays '100+'."""
    return fmt(seconds(v)) + ("+" if v.endswith("+") else "")


def main():
    global SITE
    ap = argparse.ArgumentParser()
    ap.add_argument("table")
    ap.add_argument("--collatz-wasm", type=float, required=True)
    ap.add_argument("--site", default=None, help="Path to zython-site-dist directory")
    a = ap.parse_args()
    SITE = resolve_site(a.site)
    t = read_table(a.table)

    # Home page.
    path = SITE / "index.html"
    html = path.read_text()
    notes = set()
    for k, row in ROWS.items():
        if f'<th scope="row">{row}</th>' not in html:
            continue  # the home page table has no sum of squares
        html = fill_row(html, row, [cell(t[k][l], notes) for l in LANGS], 5)
    cap = "Seconds, lower is better."
    extra = table_note(notes)
    html = re.sub(r"<caption>Seconds, lower is better\.[^<]*", f"<caption>{cap}{' ' + extra if extra else ''} ", html)

    sq = t["sum_squares"]
    tc, tz = seconds(sq["codon"]), seconds(sq["zython"])
    slowest = max(tc, tz)
    for who, v in (("Codon", tc), ("Zython", tz)):
        width = max(2, round(v / slowest * 1000))
        html = re.sub(
            r'(aria-label="' + who + r': )[^"]*(")(.*?<rect x="0" y="6" width=")\d+(")',
            lambda m: f"{m.group(1)}{fmt(v)} seconds{m.group(2)}{m.group(3)}{width}{m.group(4)}",
            html, count=1, flags=re.S)
    html = re.sub(r'(<div class="proof__time">)[^<]*(</div>)', lambda m: f"{m.group(1)}{fmt(tc)} s{'*' if sq['codon'].endswith('!') else ''}{m.group(2)}", html, count=1)
    html = re.sub(r'(<div class="proof__time proof__time--us">)[^<]*(</div>)', lambda m: f"{m.group(1)}{fmt(tz)} s{m.group(2)}", html, count=1)
    codon_wrong = sq["codon"].endswith("!")
    html = re.sub(
        r'<span>The same line, unchanged, on the same machine\.[^<]*<span class="mono">[^<]*</span>[^<]*</span>',
        '<span>The same line, unchanged, on the same machine.'
        + (" *Codon prints a wrong result: its integers are 64 bits and the sum overflows." if codon_wrong else "")
        + f' CPython takes <span class="mono">{as_text(sq["cpython"])} s</span> — too long to draw to scale.</span>',
        html, count=1)
    sv = t["sieve"]
    html = re.sub(r'(5761455 +<span class="cm"># )[^<]*(</span>\n<span class="pr">\$</span> zy run)', lambda m: f"{m.group(1)}{fmt(seconds(sv['cpython']))} s{m.group(2)}", html, count=1)
    html = re.sub(r'(zy run sieve\.py\n5761455 +<span class="cm"># )[^<]*(</span>)', lambda m: f"{m.group(1)}{fmt(seconds(sv['zython']))} s{m.group(2)}", html, count=1)
    html = re.sub(r"wasm32 · [^<]* s", f"wasm32 · {a.collatz_wasm:.1f} s", html, count=1)
    path.write_text(html)

    # Benchmarks.
    path = SITE / "benchmarks" / "index.html"
    html = path.read_text()
    notes = set()
    for k, row in ROWS.items():
        html = fill_row(html, row, [cell(t[k][l], notes) for l in LANGS], 5)
    extra = table_note(notes)
    html = re.sub(r"<caption>Lower is better\.[^<]*</caption>",
                  f"<caption>Lower is better. {extra} Every output is checked against CPython's.</caption>", html, count=1)
    path.write_text(html)

    # Tour and blog.
    path = SITE / "learn" / "index.html"
    html = path.read_text()
    html = re.sub(r"(time python sieve\.py\n5761455\nreal +)[^<\n]*", lambda m: f"{m.group(1)}{fmt(seconds(sv['cpython']))}s", html, count=1)
    html = re.sub(r"(time \./zy-out/program\n5761455\nreal +)[^<\n]*", lambda m: f"{m.group(1)}{fmt(seconds(sv['zython']))}s", html, count=1)
    path.write_text(html)
    path = SITE / "blog" / "zython-0-1-0" / "index.html"
    html = path.read_text()
    html = re.sub(r"On our machine Python takes [^ ]+ seconds; Zython takes .+?\.(?= The full)",
                  f"On our machine Python takes {as_text(sq['cpython'])} seconds; Zython takes {fmt(tz)} seconds.", html, count=1)
    path.write_text(html)

    # The playground shows its own time when run; before that, the measured one.
    path = SITE / "assets" / "js" / "playground.js"
    js = path.read_text()
    js = re.sub(r"'wasm32 · [^']* s'", f"'wasm32 · {a.collatz_wasm:.1f} s'", js)
    path.write_text(js)

    left = []
    for p in SITE.rglob("*"):
        if p.suffix in (".html", ".js") and "releases" not in p.parts:
            if re.search(r"\[(T[0-9A-Z]*|—)\]", p.read_text()):
                left.append(str(p.relative_to(SITE)))
    if left:
        sys.exit("placeholders left unfilled in: " + ", ".join(left))
    print("site updated")


if __name__ == "__main__":
    main()
