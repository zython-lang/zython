import sys

print(sys.version_info[0], sys.version_info >= (3, 8), sys.maxsize == 2**63 - 1)
print(sys.byteorder, isinstance(sys.argv, list), sys.platform == "linux")
sys.stdout.write("out\n")
print(sys.getsizeof(1) > 0, isinstance(sys.path, list), sys.getrecursionlimit() > 0)
print("os" in sys.modules, sys.exc_info(), sys.float_info.max)
print(sys.intern("a") == "a", type(sys.executable).__name__)
