import operator
from operator import add, mul, itemgetter, attrgetter, methodcaller, contains, countOf, indexOf, lt, neg, truediv, floordiv, mod, concat

print(add(2, 3), mul(4, 5), neg(7), truediv(7, 2), floordiv(7, 2), mod(7, 3), lt(1, 2))
print(contains([1, 2], 2), countOf([1, 2, 1], 1), indexOf("abc", "c"), concat([1], [2]))
print(itemgetter(1)([5, 6, 7]), itemgetter(0, 2)("xyz"), itemgetter("k")({"k": 9}))
class P:
    def __init__(self):
        self.x = 1
        self.y = 2
print(attrgetter("x")(P()), attrgetter("x", "y")(P()))
print(methodcaller("upper")("abc"), methodcaller("replace", "a", "b")("aaa"))
print(sorted([(2, "b"), (1, "z"), (2, "a")], key=itemgetter(0, 1)))
print(operator.index(5), operator.not_(0), operator.truth([]), operator.is_(None, None), operator.lshift(1, 4), operator.inv(5))
