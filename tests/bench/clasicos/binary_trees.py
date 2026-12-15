class Node:
    def __init__(self, left, right):
        self.left = left
        self.right = right


def make(depth):
    if depth == 0:
        return Node(None, None)
    return Node(make(depth - 1), make(depth - 1))


def check(node):
    if node.left is None:
        return 1
    return 1 + check(node.left) + check(node.right)


def main():
    max_depth = 18
    stretch = make(max_depth + 1)
    print(f"stretch tree of depth {max_depth + 1}\t check: {check(stretch)}")
    long_lived = make(max_depth)
    d = 4
    while d <= max_depth:
        iters = 1 << (max_depth - d + 4)
        c = 0
        for _ in range(iters):
            c += check(make(d))
        print(f"{iters}\t trees of depth {d}\t check: {c}")
        d += 2
    print(f"long lived tree of depth {max_depth}\t check: {check(long_lived)}")


main()
