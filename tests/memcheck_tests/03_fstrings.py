# f-strings and string building in loops
names = ["alpha", "beta", "gamma", "delta"]
lines = []
for i in range(200):
    n = names[i % 4]
    lines.append(f"{i:04d} {n:>8} {i * 0.5:8.2f} {n!r} {{{i % 7}}}")
text = "\n".join(lines)
print(len(text), text.splitlines()[17])
out = ""
for i in range(100):
    out = f"{out[-20:]}<{i}:{names[i % 4]}>"
print(out)
parts = {f"k{i}": f"{i}-{names[i % 4]}" * (i % 3 + 1) for i in range(40)}
print(sum(len(v) for v in parts.values()), parts["k7"])
