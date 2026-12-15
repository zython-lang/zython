# goose bench "words" (bench/cpp/words.cpp, variant 0): generate a text of N
# words from a vocabulary, split it, count the words in a dict.
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


def main(n):
    vocab = n // 10 + 16
    r = 12345
    words_of = []
    for _ in range(vocab):
        r = xs_next(r)
        ln = 3 + r % 12
        cs = []
        for _ in range(ln):
            r = xs_next(r)
            cs.append(chr(97 + r % 26))
        words_of.append("".join(cs))
    parts = []
    for _ in range(n):
        r = xs_next(r)
        a = r % vocab
        parts.append(words_of[(a * a) // vocab])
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
    counts = {}
    for w in words:
        counts[w] = counts.get(w, 0) + 1
    total = 0
    for k, c in counts.items():
        total += c * (len(k) + ord(k[0]))
    print(len(words))
    print(len(counts))
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 500000)
