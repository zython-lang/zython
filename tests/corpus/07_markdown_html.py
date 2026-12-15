"""A Markdown-to-HTML converter: headings with ids and a table of contents,
paragraphs, emphasis, code spans and fenced blocks, links, images, nested
lists, block quotes, tables and horizontal rules.
"""
import html
import re
import textwrap

INLINE = [
    (re.compile(r"`([^`]+)`"), lambda m: f"<code>{html.escape(m.group(1))}</code>"),
    (re.compile(r"!\[([^\]]*)\]\(([^)\s]+)(?:\s+\"([^\"]*)\")?\)"),
     lambda m: f'<img src="{m.group(2)}" alt="{m.group(1)}"' + (f' title="{m.group(3)}"' if m.group(3) else "") + ">"),
    (re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)"), lambda m: f'<a href="{m.group(2)}">{m.group(1)}</a>'),
    (re.compile(r"\*\*(.+?)\*\*"), lambda m: f"<strong>{m.group(1)}</strong>"),
    (re.compile(r"(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?![*\w])"), lambda m: f"<em>{m.group(1)}</em>"),
    (re.compile(r"~~(.+?)~~"), lambda m: f"<del>{m.group(1)}</del>"),
]


def inline(text):
    # Code spans first, kept out of the other rules by placeholders.
    codes = []

    def keep(m):
        codes.append(INLINE[0][1](m))
        return f"\x00{len(codes) - 1}\x00"

    text = INLINE[0][0].sub(keep, text)
    text = html.escape(text, quote=False)
    for pattern, repl in INLINE[1:]:
        text = pattern.sub(repl, text)
    return re.sub(r"\x00(\d+)\x00", lambda m: codes[int(m.group(1))], text)


def slug(title, seen):
    base = re.sub(r"[^\w\s-]", "", title.lower()).strip()
    base = re.sub(r"[\s_]+", "-", base) or "section"
    s, k = base, 1
    while s in seen:
        k += 1
        s = f"{base}-{k}"
    seen.add(s)
    return s


class Converter:
    def __init__(self):
        self.out = []
        self.toc = []
        self.seen = set()

    def convert(self, text):
        lines = text.split("\n")
        i = 0
        para = []

        def flush():
            if para:
                self.out.append("<p>" + inline(" ".join(s.strip() for s in para)) + "</p>")
                para.clear()

        while i < len(lines):
            line = lines[i]
            stripped = line.strip()
            if not stripped:
                flush()
                i += 1
                continue
            m = re.match(r"(#{1,6})\s+(.*?)\s*#*$", line)
            if m:
                flush()
                level = len(m.group(1))
                ident = slug(m.group(2), self.seen)
                self.toc.append((level, ident, m.group(2)))
                self.out.append(f'<h{level} id="{ident}">{inline(m.group(2))}</h{level}>')
                i += 1
                continue
            if stripped.startswith("```"):
                flush()
                lang = stripped[3:].strip()
                body = []
                i += 1
                while i < len(lines) and not lines[i].strip().startswith("```"):
                    body.append(lines[i])
                    i += 1
                i += 1
                cls = f' class="language-{lang}"' if lang else ""
                self.out.append(f"<pre><code{cls}>" + html.escape("\n".join(body)) + "</code></pre>")
                continue
            if re.fullmatch(r"(\*\s*){3,}|(-\s*){3,}", stripped):
                flush()
                self.out.append("<hr>")
                i += 1
                continue
            if stripped.startswith(">"):
                flush()
                quote = []
                while i < len(lines) and lines[i].strip().startswith(">"):
                    quote.append(lines[i].strip()[1:].lstrip())
                    i += 1
                inner = Converter()
                inner.seen = self.seen
                self.out.append("<blockquote>" + inner.convert("\n".join(quote)) + "</blockquote>")
                continue
            if re.match(r"\s*([-*+]|\d+\.)\s+", line):
                flush()
                i = self.list_block(lines, i)
                continue
            if "|" in stripped and i + 1 < len(lines) and re.fullmatch(r"\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?", lines[i + 1].strip()):
                flush()
                i = self.table(lines, i)
                continue
            para.append(line)
            i += 1
        flush()
        return "\n".join(self.out)

    def list_block(self, lines, i):
        def indent_of(s):
            return len(s) - len(s.lstrip(" "))

        def parse(i, level):
            first = lines[i]
            ordered = bool(re.match(r"\s*\d+\.", first))
            tag = "ol" if ordered else "ul"
            items = []
            while i < len(lines):
                line = lines[i]
                if not line.strip():
                    break
                m = re.match(r"(\s*)([-*+]|\d+\.)\s+(.*)", line)
                if not m:
                    if items:
                        items[-1][0] += " " + line.strip()
                        i += 1
                        continue
                    break
                ind = len(m.group(1))
                if ind < level:
                    break
                if ind > level:
                    sub, i = parse(i, ind)
                    items[-1][1].append(sub)
                    continue
                text = m.group(3)
                check = re.match(r"\[([ xX])\]\s+(.*)", text)
                if check:
                    box = "checked " if check.group(1) != " " else ""
                    text = f'<input type="checkbox" {box}disabled> ' + inline(check.group(2))
                else:
                    text = inline(text)
                items.append([text, []])
                i += 1
            body = "".join(f"<li>{t}{''.join(subs)}</li>" for t, subs in items)
            return f"<{tag}>{body}</{tag}>", i

        block, i = parse(i, indent_of(lines[i]))
        self.out.append(block)
        return i

    def table(self, lines, i):
        def cells(row):
            row = row.strip().strip("|")
            return [c.strip() for c in row.split("|")]

        head = cells(lines[i])
        aligns = []
        for spec in cells(lines[i + 1]):
            if spec.startswith(":") and spec.endswith(":"):
                aligns.append("center")
            elif spec.endswith(":"):
                aligns.append("right")
            else:
                aligns.append("")
        i += 2
        rows = []
        while i < len(lines) and "|" in lines[i]:
            rows.append(cells(lines[i]))
            i += 1

        def cell(tag, text, k):
            a = aligns[k] if k < len(aligns) else ""
            style = f' style="text-align:{a}"' if a else ""
            return f"<{tag}{style}>{inline(text)}</{tag}>"

        out = ["<table>", "<tr>" + "".join(cell("th", h, k) for k, h in enumerate(head)) + "</tr>"]
        for r in rows:
            r = (r + [""] * len(head))[:len(head)]
            out.append("<tr>" + "".join(cell("td", c, k) for k, c in enumerate(r)) + "</tr>")
        out.append("</table>")
        self.out.append("\n".join(out))
        return i

    def table_of_contents(self):
        lines = []
        for level, ident, title in self.toc:
            lines.append("  " * (level - 1) + f"- [{title}](#{ident})")
        return "\n".join(lines)


DOC = textwrap.dedent("""\
    # Zython Notes

    Zython compiles *Python* to **native code**; it is `fast` & small.
    A second line of the same paragraph, with a [link](https://example.org).

    ## Getting started

    1. Install it
    2. Write `hello.py`:
       - with **one** line
       - or *two*
    3. Run `zy run hello.py`

    - [x] tests pass
    - [ ] docs written

    ```python
    def greet(name):
        return f"<hi {name}>"
    ```

    > Quoted text with `code` and *emphasis*.
    > ## Inside a quote

    | Feature | Speed | Notes |
    |:--------|------:|:-----:|
    | ints    | 10x   | exact |
    | floats  | 30x   | ~~maybe~~ yes |

    ---

    ![logo](logo.png "The logo") and 3 * 4 * 5 are *not* emphasis tricks: a*b*c.

    ## Getting started

    Ending with <tags> & "quotes".
    """)


def main():
    conv = Converter()
    body = conv.convert(DOC)
    print(body)
    print("--- table of contents ---")
    print(conv.table_of_contents())
    print("--- stats ---")
    tags = re.findall(r"<(\w+)", body)
    counts = {}
    for t in tags:
        counts[t] = counts.get(t, 0) + 1
    print(sorted(counts.items()))


if __name__ == "__main__":
    main()
