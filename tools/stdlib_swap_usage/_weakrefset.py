from _weakrefset import WeakSet
class K:
    pass
a, b = K(), K()
s = WeakSet([a, b])
print(len(s), a in s, K() in s)
s.discard(a)
print(len(s), a in s)
s.add(a)
print(sorted(len(x.__class__.__name__) for x in s))
t = WeakSet([a])
print(t <= s, s >= t, len(s | t), len(s & t), len(s - t))
