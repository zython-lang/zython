"""Grid algorithms of a small game: maze generation (randomized DFS with a
seed), A* and BFS path finding, flood fill, Conway's game of life with a
wrap-around board, and an enemy that chases the player turn by turn.
"""
import heapq
import random
from collections import deque

WALL, OPEN = "#", "."


def make_maze(w, h, seed):
    rnd = random.Random(seed)
    grid = [[WALL] * w for _ in range(h)]
    stack = [(1, 1)]
    grid[1][1] = OPEN
    while stack:
        x, y = stack[-1]
        options = []
        for dx, dy in ((2, 0), (-2, 0), (0, 2), (0, -2)):
            nx, ny = x + dx, y + dy
            if 0 < nx < w - 1 and 0 < ny < h - 1 and grid[ny][nx] == WALL:
                options.append((nx, ny, dx, dy))
        if not options:
            stack.pop()
            continue
        nx, ny, dx, dy = rnd.choice(options)
        grid[y + dy // 2][x + dx // 2] = OPEN
        grid[ny][nx] = OPEN
        stack.append((nx, ny))
    # A few loops so there is more than one path.
    for _ in range(w * h // 40):
        x, y = rnd.randrange(1, w - 1), rnd.randrange(1, h - 1)
        if grid[y][x] == WALL and ((grid[y][x - 1] == OPEN and grid[y][x + 1] == OPEN) or (grid[y - 1][x] == OPEN and grid[y + 1][x] == OPEN)):
            grid[y][x] = OPEN
    return grid


def neighbors(grid, p):
    x, y = p
    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
        nx, ny = x + dx, y + dy
        if 0 <= ny < len(grid) and 0 <= nx < len(grid[0]) and grid[ny][nx] != WALL:
            yield (nx, ny)


def bfs(grid, start, goal):
    prev = {start: None}
    q = deque([start])
    while q:
        p = q.popleft()
        if p == goal:
            break
        for n in neighbors(grid, p):
            if n not in prev:
                prev[n] = p
                q.append(n)
    if goal not in prev:
        return None
    path = []
    p = goal
    while p is not None:
        path.append(p)
        p = prev[p]
    return path[::-1]


def astar(grid, start, goal):
    def h(p):
        return abs(p[0] - goal[0]) + abs(p[1] - goal[1])

    open_heap = [(h(start), 0, start)]
    g = {start: 0}
    came = {}
    expanded = 0
    while open_heap:
        f, cost, p = heapq.heappop(open_heap)
        if cost > g[p]:
            continue
        expanded += 1
        if p == goal:
            path = [p]
            while p in came:
                p = came[p]
                path.append(p)
            return path[::-1], expanded
        for n in neighbors(grid, p):
            nc = cost + 1
            if nc < g.get(n, 1 << 30):
                g[n] = nc
                came[n] = p
                heapq.heappush(open_heap, (nc + h(n), nc, n))
    return None, expanded


def flood_regions(grid):
    seen = set()
    sizes = []
    for y, row in enumerate(grid):
        for x, c in enumerate(row):
            if c == WALL or (x, y) in seen:
                continue
            size = 0
            stack = [(x, y)]
            seen.add((x, y))
            while stack:
                p = stack.pop()
                size += 1
                for n in neighbors(grid, p):
                    if n not in seen:
                        seen.add(n)
                        stack.append(n)
            sizes.append(size)
    return sorted(sizes, reverse=True)


def life(board, steps):
    h, w = len(board), len(board[0])
    cells = {(x, y) for y in range(h) for x in range(w) if board[y][x]}
    history = []
    for _ in range(steps):
        counts = {}
        for (x, y) in cells:
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    if dx or dy:
                        k = ((x + dx) % w, (y + dy) % h)
                        counts[k] = counts.get(k, 0) + 1
        cells = {p for p, n in counts.items() if n == 3 or (n == 2 and p in cells)}
        history.append(len(cells))
    return cells, history


def render(grid, path=(), marks=None):
    marks = marks or {}
    on = set(path)
    lines = []
    for y, row in enumerate(grid):
        lines.append("".join(marks.get((x, y), "*" if (x, y) in on else c) for x, c in enumerate(row)))
    return "\n".join(lines)


def chase(grid, player, enemy, rnd, turns):
    log = []
    for t in range(turns):
        moves = list(neighbors(grid, player))
        player = rnd.choice(moves) if moves else player
        path, _ = astar(grid, enemy, player)
        if path and len(path) > 1:
            enemy = path[1]
        if enemy == player:
            log.append(f"caught at turn {t + 1} at {player}")
            break
        if t % 10 == 9:
            log.append(f"turn {t + 1}: distance {len(path) - 1 if path else -1}")
    else:
        log.append("escaped")
    return log


def main():
    grid = make_maze(31, 15, seed=11)
    start, goal = (1, 1), (29, 13)
    p1 = bfs(grid, start, goal)
    p2, expanded = astar(grid, start, goal)
    print(render(grid, p2, {start: "S", goal: "G"}))
    print(f"bfs length {len(p1)}, a* length {len(p2)}, a* expanded {expanded}")
    print("regions:", flood_regions(grid)[:5])
    big = make_maze(81, 61, seed=5)
    total = 0
    for k in range(8):
        a = (1 + 2 * k, 1)
        b = (79 - 2 * k, 59)
        path, _ = astar(big, a, b)
        total += len(path)
    print("big maze total path length:", total)
    rnd = random.Random(3)
    board = [[rnd.random() < 0.3 for _ in range(40)] for _ in range(20)]
    glider = [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)]
    for x, y in glider:
        board[y + 10][x + 30] = True
    cells, history = life(board, 60)
    print("life population:", history[:10], "...", history[-5:])
    print("final bounding box:", (min(x for x, _ in cells), min(y for _, y in cells), max(x for x, _ in cells), max(y for _, y in cells)) if cells else None)
    for line in chase(grid, goal, start, random.Random(9), 60):
        print(line)


if __name__ == "__main__":
    main()
