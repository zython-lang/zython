import textwrap
from textwrap import wrap, fill, dedent, indent, shorten, TextWrapper

t = "The quick brown fox jumps over the lazy dog and keeps running far away."
print(wrap(t, 20))
print(fill(t, 30, initial_indent="> ", subsequent_indent="  "))
print(repr(dedent("   a\n    b\n   c\n")))
print(repr(indent("a\n\nb\n", "# ")), repr(indent("a\nb\n", "+ ", lambda l: l.startswith("a"))))
print(shorten(t, 30), shorten("hello world", 8, placeholder="..."))
w = TextWrapper(width=15, break_long_words=True, max_lines=2, placeholder="~")
print(w.wrap("abcdefghijklmnopqrstuvwxyz 0123456789 tail end"))
print(wrap("a" * 25, 10), wrap("", 10), wrap("x y", 1))
