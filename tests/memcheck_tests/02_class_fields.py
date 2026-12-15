# classes whose fields are reassigned, and objects that go out of scope
class Node:
    def __init__(self, name, children=None):
        self.name = name
        self.children = children if children is not None else []
        self.tags = []

    def add(self, child):
        self.children.append(child)
        self.tags = self.tags + [child.name]
        return self

    def rename(self, new):
        self.name = new + "!" * len(self.tags)

def make(depth):
    n = Node("n" + str(depth))
    if depth > 0:
        for k in range(2):
            n.add(make(depth - 1))
    return n

def count(n):
    return 1 + sum(count(c) for c in n.children)

acc = 0
for round_ in range(20):
    t = make(4)
    t.rename("root" + str(round_))
    acc += count(t) + len(t.name)
    t.children = []
    t.tags = [str(round_)]
print(acc, t.name, t.tags)
