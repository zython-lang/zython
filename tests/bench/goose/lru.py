# goose bench "lru" (bench/cpp/lru.cpp, variant 0): an LRU cache over a skewed
# key stream (an OrderedDict, most recent last), with invalidations; the
# checksum walks the recency order from most to least recent.
import sys
from collections import OrderedDict

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def main(n):
    cap = n // 8
    keys = cap * 2
    recent = OrderedDict()
    hits = misses = removes = 0
    r = 12345
    for _ in range(n):
        r = xs_next(r)
        a = r % keys
        key = (a * a) // keys
        if (r >> 40) % 16 == 0:
            if key in recent:
                del recent[key]
                removes += 1
            continue
        if key in recent:
            recent[key] += 1
            recent.move_to_end(key)
            hits += 1
            continue
        misses += 1
        if len(recent) == cap:
            recent.popitem(last=False)
        recent[key] = key % 1000
    walk = 0
    vals = 0
    for key in reversed(recent):
        walk = (walk * 31 + key) & M
        vals += recent[key]
    print(hits)
    print(misses)
    print(removes)
    print(len(recent))
    print(walk)
    print(vals)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 2000000)
