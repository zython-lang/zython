import re

print(re.findall(r"\d+", "a1b22c333"), re.sub(r"(\w)(\d)", r"\2\1", "a1 b2"))
m = re.match(r"(?P<x>\w+)@(?P<d>[\w.]+)", "me@ex.com rest")
print(m.group("x"), m.groupdict(), m.span(), m.groups())
print(re.split(r"[,;]\s*", "a, b;c"), re.fullmatch(r"a+", "aaa") is not None)
p = re.compile(r"^\s*(\d+)\s*$", re.M)
print(p.findall(" 1\nx\n 22 "), p.pattern, bool(p.flags & re.M))
print(re.sub(r"a", lambda mo: mo.group().upper(), "banana", count=2), re.escape("a.b"))
print([mo.start() for mo in re.finditer(r"(?i)an", "BANANA")], re.subn(r"\s+", " ", "a   b  c"))
