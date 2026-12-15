# Objects as dict keys and set items: hashed by their __hash__, else by identity (O(1) lookups).
class Node:
    def __init__(self, i):
        self.i = i
class P:
    def __init__(self, x, y):
        self.x = x; self.y = y
    def __eq__(self, o):
        return self.x == o.x and self.y == o.y
    def __hash__(self):
        return hash((self.x, self.y))
nodes = [Node(i) for i in range(20000)]
seen = set()
dist = {}
for n in nodes:
    seen.add(n)
    dist[n] = n.i * 2
tot = 0
for n in nodes:
    if n in seen:
        tot += dist[n]
ps = {P(i, i + 1): i for i in range(20000)}
hits = sum(1 for i in range(20000) if P(i, i + 1) in ps)
print(tot, len(seen), hits, P(3, 4) in ps, P(4, 3) in ps)
a, b = Node(1), Node(1)
s2 = {a}
print(a in s2, b in s2, len({a, b, a}))
