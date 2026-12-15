# goose bench "strlist" (bench/cpp/strlist.cpp, variant 0): split a text into
# N words, keep them as a list of strings, scan it four times.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def main(n):
    parts = []
    r = 12345
    for _ in range(n):
        r = xs_next(r)
        wl = 3 + r % 18
        for _ in range(wl):
            r = xs_next(r)
            parts.append(chr(97 + r % 26))
        parts.append(" ")
    text = "".join(parts)
    words = []
    tl = len(text)
    i = 0
    while i < tl:
        start = i
        while i < tl and text[i] != " ":
            i += 1
        words.append(text[start:i])
        while i < tl and text[i] == " ":
            i += 1
    total = 0
    for _ in range(4):
        for w in words:
            total += len(w) + ord(w[0]) + ord(w[-1])
    print(len(words))
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 200000)
