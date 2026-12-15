# binary-trees: el mismo algoritmo que ../binary_trees.py, con tipos. Cada
# nodo es una reserva propia y se libera al terminar con él, como el conteo
# de referencias de Python.
from std.memory import Pointer, alloc

comptime NodePtr = Pointer[Node, MutUntrackedOrigin]


struct Node(Movable):
    var left: Optional[NodePtr]
    var right: Optional[NodePtr]

    def __init__(out self, left: Optional[NodePtr], right: Optional[NodePtr]):
        self.left = left
        self.right = right


def make(depth: Int) -> NodePtr:
    var p = alloc[Node](1)
    if depth == 0:
        p.unsafe_write(Node(None, None))
    else:
        p.unsafe_write(Node(make(depth - 1), make(depth - 1)))
    return p


def check(node: NodePtr) -> Int:
    if not node[].left:
        return 1
    return 1 + check(node[].left.value()) + check(node[].right.value())


def free_tree(node: NodePtr):
    if node[].left:
        free_tree(node[].left.value())
        free_tree(node[].right.value())
    node.unsafe_free()


def main():
    var max_depth = 18
    var stretch = make(max_depth + 1)
    print("stretch tree of depth " + String(max_depth + 1) + "\t check: " + String(check(stretch)))
    free_tree(stretch)
    var long_lived = make(max_depth)
    var d = 4
    while d <= max_depth:
        var iters = 1 << (max_depth - d + 4)
        var c = 0
        for _ in range(iters):
            var t = make(d)
            c += check(t)
            free_tree(t)
        print(String(iters) + "\t trees of depth " + String(d) + "\t check: " + String(c))
        d += 2
    print("long lived tree of depth " + String(max_depth) + "\t check: " + String(check(long_lived)))
