# f-strings
x = 42
name = "zy"
pi = 3.14159265
print(f"{x=}", f"{name!r}", f"{name!s:>6}", f"{x + 1 = }")
print(f"{pi:.2f} {pi:10.3f}|{pi:<10.1f}|{pi:^10.1f}|")
w, p = 12, 4
print(f"{pi:{w}.{p}}")
print(f"{x:08b} {x:x} {x:#X} {x:o} {x:,} {1234567:,}")
print(f"{'a' if x > 1 else 'b'}")
print(f"{{literal}} {x}")
d = {"k": 5}
print(f"{d['k']}")
print(f"{name:*^9}")
print(f"{1e10:e} {0.25:%}")
print(f"{x!r:>5}")
print(f"""multi {x}
line""")
