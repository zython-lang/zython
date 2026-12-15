# goose bench "records" (bench/cpp/records.cpp, variant 0): build a log of N
# variant records (one class per kind), aggregate it four times.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def word(seed):
    r = xs_next(seed)
    n = 4 + r % 12
    cs = []
    for _ in range(n):
        r = xs_next(r)
        cs.append(chr(97 + r % 26))
    return "".join(cs)


class Tick:
    def contrib(self):
        return 1


class Move:
    def __init__(self, id, dx, dy):
        self.id = id
        self.dx = dx
        self.dy = dy

    def contrib(self):
        return self.id + self.dx + self.dy


class Say:
    def __init__(self, id, text):
        self.id = id
        self.text = text

    def contrib(self):
        return self.id + len(self.text) + ord(self.text[0])


class Quit:
    def __init__(self, id, code):
        self.id = id
        self.code = code

    def contrib(self):
        return self.id + self.code


def main(n):
    log = []
    r = 12345
    for _ in range(n):
        r = xs_next(r)
        k = r % 8
        id = (r >> 3) % 100000
        if k < 4:
            log.append(Move(id, (r >> 20) % 201 - 100, (r >> 40) % 201 - 100))
        elif k < 6:
            log.append(Say(id, word(r)))
        elif k < 7:
            log.append(Quit(id, (r >> 20) % 256))
        else:
            log.append(Tick())
    total = 0
    for _ in range(4):
        for e in log:
            total += e.contrib()
    print(len(log))
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 500000)
