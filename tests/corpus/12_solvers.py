"""Constraint solvers: a sudoku solver with constraint propagation and
backtracking (bitmasks), an N-queens counter, a topological build planner
with cycle detection and parallel levels, and a knapsack by dynamic
programming with item recovery.
"""
from functools import lru_cache
from graphlib import TopologicalSorter, CycleError

PUZZLES = [
    "53..7....6..195....98....6.8...6...34..8.3..17...2...6.6....28....419..5....8..79",
    "..9748...7.........2.1.9.....7...24..64.1.59..98...3.....8.3.2.........6...2759..",
    "8..........36......7..9.2...5...7.......457.....1...3...1....68..85...1..9....4..",
]


class Sudoku:
    def __init__(self, text):
        self.cells = [0 if c == "." else int(c) for c in text]
        self.rows = [0] * 9
        self.cols = [0] * 9
        self.boxes = [0] * 9
        self.nodes = 0
        for i, v in enumerate(self.cells):
            if v:
                self.place(i, v)

    @staticmethod
    def box(i):
        return (i // 27) * 3 + (i % 9) // 3

    def place(self, i, v):
        bit = 1 << v
        self.cells[i] = v
        self.rows[i // 9] |= bit
        self.cols[i % 9] |= bit
        self.boxes[self.box(i)] |= bit

    def unplace(self, i, v):
        bit = ~(1 << v)
        self.cells[i] = 0
        self.rows[i // 9] &= bit
        self.cols[i % 9] &= bit
        self.boxes[self.box(i)] &= bit

    def candidates(self, i):
        used = self.rows[i // 9] | self.cols[i % 9] | self.boxes[self.box(i)]
        return [v for v in range(1, 10) if not used & (1 << v)]

    def solve(self):
        self.nodes += 1
        best, best_c = -1, None
        for i in range(81):
            if self.cells[i] == 0:
                c = self.candidates(i)
                if not c:
                    return False
                if best_c is None or len(c) < len(best_c):
                    best, best_c = i, c
                    if len(c) == 1:
                        break
        if best < 0:
            return True
        for v in best_c:
            self.place(best, v)
            if self.solve():
                return True
            self.unplace(best, v)
        return False

    def valid(self):
        groups = [[r * 9 + c for c in range(9)] for r in range(9)]
        groups += [[r * 9 + c for r in range(9)] for c in range(9)]
        groups += [[(b // 3) * 27 + (b % 3) * 3 + r * 9 + c for r in range(3) for c in range(3)] for b in range(9)]
        return all(sorted(self.cells[i] for i in g) == list(range(1, 10)) for g in groups)

    def __str__(self):
        out = []
        for r in range(9):
            row = self.cells[r * 9:(r + 1) * 9]
            out.append(" ".join("".join(map(str, row[c:c + 3])) for c in (0, 3, 6)))
        return "\n".join(out)


def queens(n):
    full = (1 << n) - 1

    def go(cols, d1, d2):
        if cols == full:
            return 1
        count = 0
        free = full & ~(cols | d1 | d2)
        while free:
            bit = free & -free
            free -= bit
            count += go(cols | bit, ((d1 | bit) << 1) & full, (d2 | bit) >> 1)
        return count

    return go(0, 0, 0)


def plan(deps):
    ts = TopologicalSorter(deps)
    try:
        ts.prepare()
    except CycleError as e:
        return None, e.args[1]
    levels = []
    while ts.is_active():
        ready = sorted(ts.get_ready())
        levels.append(ready)
        ts.done(*ready)
    return levels, None


def knapsack(items, capacity):
    @lru_cache(maxsize=None)
    def best(k, cap):
        if k == len(items):
            return 0
        name, w, v = items[k]
        skip = best(k + 1, cap)
        if w <= cap:
            return max(skip, v + best(k + 1, cap - w))
        return skip

    chosen = []
    cap = capacity
    for k, (name, w, v) in enumerate(items):
        if w <= cap and best(k, cap) == v + best(k + 1, cap - w):
            chosen.append(name)
            cap -= w
    return best(0, capacity), chosen, best.cache_info().currsize


def main():
    for text in PUZZLES:
        s = Sudoku(text)
        ok = s.solve()
        print(f"solved={ok} valid={s.valid()} nodes={s.nodes}")
        print(s)
    print("queens:", [queens(n) for n in range(4, 11)])
    deps = {
        "app": {"core", "ui", "net"},
        "ui": {"core", "gfx"},
        "net": {"core", "crypto"},
        "gfx": {"core"},
        "crypto": set(),
        "core": set(),
        "tests": {"app"},
    }
    levels, cycle = plan(deps)
    for k, level in enumerate(levels):
        print(f"level {k}: {', '.join(level)}")
    deps["core"] = {"tests"}
    levels, cycle = plan(deps)
    print("cycle:", " -> ".join(cycle) if cycle else None, "levels:", levels)
    items = [("tent", 11, 30), ("stove", 4, 10), ("food", 9, 25), ("water", 7, 22), ("camera", 2, 8),
             ("book", 3, 4), ("rope", 5, 13), ("map", 1, 6), ("knife", 1, 7), ("radio", 6, 9)]
    value, chosen, states = knapsack(items, 25)
    print(f"knapsack: value {value} with {chosen} ({states} states)")


if __name__ == "__main__":
    main()
