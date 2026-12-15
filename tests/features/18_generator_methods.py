# generator methods and __iter__ written with yield
class Tree:
    def __init__(self, v, kids=()):
        self.v, self.kids = v, list(kids)
    def __iter__(self):
        yield self.v
        for k in self.kids:
            yield from k
    def depth_first(self, d=0):
        yield d, self.v
        for k in self.kids:
            yield from k.depth_first(d + 1)
t = Tree(1, [Tree(2, [Tree(3)]), Tree(4)])
print(list(t))
print(list(t.depth_first()))
print(sum(t), max(t), 3 in t)
class Counter:
    def __init__(self, n): self.n = n
    def __iter__(self):
        i = 0
        while i < self.n:
            yield i
            i += 1
c = Counter(3)
print(list(c), list(c))
print([a + b for a in c for b in c])
@staticmethod
def s(): yield 1
class K:
    @classmethod
    def make(cls):
        yield cls.__name__
print(list(K.make()))
