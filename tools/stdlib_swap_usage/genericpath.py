import os
import genericpath
from genericpath import commonprefix, exists, isdir, isfile, getsize, samefile

print(commonprefix(["/usr/lib", "/usr/local"]), repr(commonprefix([])), commonprefix(["abc", "abd", "ab"]))
print(exists("/"), exists("/no/such/zy"), isdir("/"), isfile("/"), isfile("/no/such"))
print(genericpath._splitext("a/b.c.d", "/", None, "."), genericpath._splitext("a.b/c", "/", None, "."))
print(samefile("/", "/"), isinstance(getsize("/"), int))
