import reprlib
from reprlib import Repr, repr as rrepr, recursive_repr

print(rrepr(list(range(100))))
print(rrepr("x" * 100))
print(rrepr({i: i for i in range(20)}))
r = Repr()
r.maxlist = 3
r.maxstring = 10
print(r.repr([1, 2, 3, 4, 5]), r.repr("abcdefghijklmnop"), r.repr((1, 2)), r.repr(set()))
print(r.repr1([1, [2, [3, [4]]]], 2), reprlib.aRepr.maxlevel)

class Node:
    def __init__(self):
        self.me = self
    @recursive_repr()
    def __repr__(self):
        return "Node(%r)" % (self.me,)
print(repr(Node()))
