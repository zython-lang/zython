import fnmatch
from fnmatch import fnmatch as fm, fnmatchcase, filter, translate

print(fm("data.txt", "*.txt"), fm("DATA.TXT", "*.txt"), fnmatchcase("DATA.TXT", "*.txt"))
print(fm("a1", "a[0-9]"), fm("ab", "a[!0-9]"), fm("abc", "a?c"), fm("a.c", "a?c"))
print(filter(["x.py", "y.txt", "z.py"], "*.py"))
print(translate("*.py")[:12])
print(fnmatchcase("foo/bar", "foo*"), fm("[x", "[x"))
