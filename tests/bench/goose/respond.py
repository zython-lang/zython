# goose bench "respond" (bench/cpp/respond.cpp, variant 0): a web service's hot
# loop: per request build a response object (id, user, line items), render it
# as JSON (json.dumps, compact), checksum the bytes with FNV-1a, drop it. One
# name in eight carries a quote or a backslash, so escaping is exercised.
import json
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def fnv(data):
    h = 0xCBF29CE484222325
    for c in data:
        h = ((h ^ c) * 0x100000001B3) & M
    return h


class Item:
    def __init__(self, sku, qty, price):
        self.sku = sku
        self.qty = qty
        self.price = price


class Resp:
    def __init__(self, id, user, items):
        self.id = id
        self.user = user
        self.items = items

    def to_json(self):
        return {
            "id": self.id,
            "user": self.user,
            "items": [{"sku": it.sku, "qty": it.qty, "price": it.price} for it in self.items],
            "total": sum(it.qty * it.price for it in self.items),
        }


def name_of(seed):
    r = xs_next(seed)
    n = 3 + r % 8
    odd = (r >> 8) % 8 == 0
    cs = []
    for i in range(n):
        r = xs_next(r)
        if odd and i == 1:
            cs.append('"' if r % 2 == 0 else "\\")
        else:
            cs.append(chr(97 + r % 26))
    return "".join(cs)


def sku_of(seed):
    r = xs_next(seed)
    cs = [chr(65 + r % 26), chr(65 + (r >> 8) % 26)]
    for _ in range(4):
        r = xs_next(r)
        cs.append(chr(48 + r % 10))
    return "".join(cs)


def make_items(seed, n):
    items = []
    r = seed
    for _ in range(n):
        r = xs_next(r)
        items.append(Item(sku_of(r), 1 + (r >> 8) % 5, 100 + (r >> 16) % 99900))
    return items


def handle(seed):
    r = xs_next(seed)
    n = 1 + r % 8
    resp = Resp((r >> 4) % 1000000, name_of(r >> 8), make_items(r >> 16, n))
    out = json.dumps(resp.to_json(), separators=(",", ":")).encode()
    return fnv(out), len(out)


def main(n):
    seed = 12345
    h = 0
    nbytes = 0
    for i in range(n):
        seed = xs_next(seed)
        hh, ln = handle(seed)
        h = h ^ ((hh * 31 + i) & M)
        nbytes += ln
    print(n)
    print(nbytes)
    print(h)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 100000)
