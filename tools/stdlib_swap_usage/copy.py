import copy


class A:
    def __init__(self):
        self.x = [1, [2]]


a = A()
b = copy.copy(a)
c = copy.deepcopy(a)
a.x[1].append(3)
print(b.x, c.x, b.x is a.x)
l = [1, [2, 3]]
l2 = copy.deepcopy(l)
l[1].append(4)
print(l2, copy.copy({"k": [1]}), copy.copy((1, 2)))
