# goose bench "graph" (bench/cpp/graph.cpp, variant 0): build adjacency lists
# for V vertices and 8V edges, then BFS from four sources.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x

DEG = 8
SOURCES = 4


def main(nv):
    ne = nv * DEG
    r = 12345
    adj = [[] for _ in range(nv)]
    for _ in range(ne):
        r = xs_next(r)
        adj[r % nv].append((r >> 24) % nv)
    dist = [0] * nv
    total = 0
    seed = 999
    for _ in range(SOURCES):
        seed = xs_next(seed)
        src = seed % nv
        for v in range(nv):
            dist[v] = -1
        q = [src]
        dist[src] = 0
        qh = 0
        while qh < len(q):
            u = q[qh]
            qh += 1
            d = dist[u]
            total += d
            for w in adj[u]:
                if dist[w] < 0:
                    dist[w] = d + 1
                    q.append(w)
    print(nv + ne)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 100000)
