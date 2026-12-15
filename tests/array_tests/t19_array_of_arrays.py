# math.array / asarray of a list of arrays: their axes after the list's.
import math

rng = math.random.default_rng(202605)
boards = math.array([rng.choice(52, size=5, replace=False) for _ in range(4)], dtype=math.int32)
print(boards.shape, boards.dtype)
print(boards)
rows = [math.arange(3), math.arange(3) * 2]
m = math.asarray(rows, dtype=math.float32)
print(m.shape, m.dtype, m.sum())
grid = math.array([math.ones((2, 2)), math.zeros((2, 2))])
print(grid.shape, grid[0, 1, 1], grid[1, 0, 0])
