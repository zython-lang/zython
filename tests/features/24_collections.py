# list, dict (ordered), set, frozenset
l = [3, 1, 2]
l.append(5); l.extend([0]); l.insert(0, 9); l.sort(); l.reverse()
print(l, l.index(5), l.count(1), l.pop(), l[-2:], l * 2)
d = {"b": 1, "a": 2}
d["c"] = 3
del d["b"]
d["b"] = 4
print(d, list(d), list(d.items()), d.get("z", 0), d.pop("a"), d.setdefault("q", 7))
d.update(x=1)
print(d, {k: v for k, v in d.items() if v > 3}, d | {"n": 0}, len(d))
s = {1, 2, 3}
s.add(4); s.discard(1)
print(sorted(s), sorted(s | {9}), sorted(s & {2, 3, 7}), sorted(s - {2}), sorted(s ^ {2, 8}))
print(s.issubset({2, 3, 4, 5}), {1} <= {1, 2}, {1, 2} > {1}, s.isdisjoint({100}))
f = frozenset([1, 2, 3])
print(f, 2 in f, sorted(f | {7}), f == frozenset({3, 2, 1}), type(f).__name__)
print({f: "k"}[frozenset([3, 2, 1])], {frozenset({1}): 1})
print(sorted({x % 3 for x in range(10)}), [x for x in l if x > 2])
print(dict.fromkeys("ab", 0), dict(zip("ab", [1, 2])), dict([(1, 2)]))
