import argparse

p = argparse.ArgumentParser(prog="tool", description="demo")
p.add_argument("name")
p.add_argument("-n", "--count", type=int, default=1)
p.add_argument("-v", "--verbose", action="store_true")
p.add_argument("--tag", action="append", default=[])
ns = p.parse_args(["bob", "-n", "3", "-v", "--tag", "a", "--tag", "b"])
print(ns.name, ns.count, ns.verbose, ns.tag)
print(vars(p.parse_args(["x"])))
print(p.format_usage().strip())
try:
    p.parse_args(["x", "-n", "zz"])
except SystemExit as ex:
    print("exit", ex.code)
