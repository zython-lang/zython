import collections as c

d = c.OrderedDict([("a", 1), ("b", 2)])
d.move_to_end("a")
print(list(d), c.Counter("abracadabra").most_common(2))
P = c.namedtuple("P", "x y")
p = P(1, 2)
print(p, p._replace(x=5), p._asdict(), P._fields)
dq = c.deque([1, 2, 3], maxlen=3)
dq.append(4)
dq.rotate(1)
print(dq, c.defaultdict(list, a=[1])["a"], c.ChainMap({"a": 1}, {"b": 2})["b"])
cn = c.Counter(a=3) - c.Counter(a=1)
print(cn, dict(cn))
