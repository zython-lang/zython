# lists, dicts and strings built and dropped inside loops
def build(n):
    xs = []
    for i in range(n):
        xs.append(str(i) * (i % 4 + 1))
    return xs

total = 0
for r in range(50):
    words = build(20 + r)
    counts = {}
    for w in words:
        counts[w] = counts.get(w, 0) + 1
    parts = [w.upper() + "-" + str(len(w)) for w in words if len(w) > 2]
    joined = ",".join(parts)
    total += len(joined) + len(counts)
    del words, counts, parts
print(total)
rows = [[str(c * r) for c in range(5)] for r in range(30)]
flat = [x for row in rows for x in row]
print(len(flat), "".join(flat[:12]))
sets = [set(str(i % 7) for i in range(k)) for k in range(1, 12)]
print([len(s) for s in sets])
