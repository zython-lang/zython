"""String algorithms: Huffman coding (encode/decode with a bit buffer), edit
distance with the alignment, longest common subsequence, KMP search, a
trie with prefix completion, word frequencies with n-grams, run-length
encoding, and a spelling corrector built from them.
"""
import heapq
import itertools
import re
import zlib
from collections import Counter

TEXT = """It was the best of times, it was the worst of times, it was the age of
wisdom, it was the age of foolishness, it was the epoch of belief, it was the
epoch of incredulity, it was the season of Light, it was the season of
Darkness, it was the spring of hope, it was the winter of despair, we had
everything before us, we had nothing before us, we were all going direct to
Heaven, we were all going direct the other way."""


class Huffman:
    def __init__(self, text):
        freq = Counter(text)
        heap = [(n, k, ch) for k, (ch, n) in enumerate(sorted(freq.items()))]
        heapq.heapify(heap)
        counter = itertools.count(len(heap))
        while len(heap) > 1:
            n1, _, a = heapq.heappop(heap)
            n2, _, b = heapq.heappop(heap)
            heapq.heappush(heap, (n1 + n2, next(counter), (a, b)))
        self.tree = heap[0][2]
        self.codes = {}
        self._walk(self.tree, "")

    def _walk(self, node, prefix):
        if isinstance(node, str):
            self.codes[node] = prefix or "0"
            return
        self._walk(node[0], prefix + "0")
        self._walk(node[1], prefix + "1")

    def encode(self, text):
        bits = "".join(self.codes[c] for c in text)
        pad = (8 - len(bits) % 8) % 8
        bits += "0" * pad
        return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)), pad

    def decode(self, data, pad):
        bits = "".join(f"{b:08b}" for b in data)
        if pad:
            bits = bits[:-pad]
        out = []
        node = self.tree
        for bit in bits:
            node = node[int(bit)]
            if isinstance(node, str):
                out.append(node)
                node = self.tree
        return "".join(out)


def edit_distance(a, b):
    m, n = len(a), len(b)
    dp = [[0] * (n + 1) for _ in range(m + 1)]
    for i in range(m + 1):
        dp[i][0] = i
    for j in range(n + 1):
        dp[0][j] = j
    for i in range(1, m + 1):
        for j in range(1, n + 1):
            cost = 0 if a[i - 1] == b[j - 1] else 1
            dp[i][j] = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
    # The alignment, walking back.
    top, bottom = [], []
    i, j = m, n
    while i or j:
        if i and j and dp[i][j] == dp[i - 1][j - 1] + (a[i - 1] != b[j - 1]):
            top.append(a[i - 1])
            bottom.append(b[j - 1])
            i, j = i - 1, j - 1
        elif i and dp[i][j] == dp[i - 1][j] + 1:
            top.append(a[i - 1])
            bottom.append("-")
            i -= 1
        else:
            top.append("-")
            bottom.append(b[j - 1])
            j -= 1
    return dp[m][n], "".join(reversed(top)), "".join(reversed(bottom))


def lcs(a, b):
    prev = [""] * (len(b) + 1)
    for ca in a:
        cur = [""]
        for j, cb in enumerate(b):
            if ca == cb:
                cur.append(prev[j] + ca)
            else:
                cur.append(max(prev[j + 1], cur[j], key=len))
        prev = cur
    return prev[-1]


def kmp_table(pattern):
    table = [0] * len(pattern)
    k = 0
    for i in range(1, len(pattern)):
        while k and pattern[i] != pattern[k]:
            k = table[k - 1]
        if pattern[i] == pattern[k]:
            k += 1
        table[i] = k
    return table


def kmp_search(text, pattern):
    table = kmp_table(pattern)
    hits = []
    k = 0
    for i, c in enumerate(text):
        while k and c != pattern[k]:
            k = table[k - 1]
        if c == pattern[k]:
            k += 1
            if k == len(pattern):
                hits.append(i - k + 1)
                k = table[k - 1]
    return hits


class Trie:
    def __init__(self):
        self.root = {}

    def add(self, word, weight=1):
        node = self.root
        for ch in word:
            node = node.setdefault(ch, {})
        node["$"] = node.get("$", 0) + weight

    def complete(self, prefix, limit=3):
        node = self.root
        for ch in prefix:
            if ch not in node:
                return []
            node = node[ch]
        found = []
        stack = [(node, prefix)]
        while stack:
            n, word = stack.pop()
            for ch, child in n.items():
                if ch == "$":
                    found.append((-child, word))
                else:
                    stack.append((child, word + ch))
        return [w for _, w in sorted(found)[:limit]]


def rle(s):
    return "".join(f"{len(list(g))}{ch}" for ch, g in itertools.groupby(s))


def unrle(s):
    return "".join(ch * int(n) for n, ch in re.findall(r"(\d+)(\D)", s))


def correct(word, vocab):
    if word in vocab:
        return word
    best = min(vocab, key=lambda v: (edit_distance(word, v)[0], -vocab[v], v))
    return best


def main():
    h = Huffman(TEXT)
    data, pad = h.encode(TEXT)
    print(f"huffman: {len(TEXT)} chars -> {len(data)} bytes ({len(data) / len(TEXT):.1%}), roundtrip {h.decode(data, pad) == TEXT}")
    print("codes:", sorted((c, code) for c, code in h.codes.items() if len(code) <= 4))
    packed = zlib.compress(TEXT.encode(), 9)
    print("zlib: smaller", len(packed) < len(TEXT), "roundtrip", zlib.decompress(packed).decode() == TEXT, "crc", hex(zlib.crc32(TEXT.encode())))
    for a, b in [("kitten", "sitting"), ("flaw", "lawn"), ("intention", "execution"), ("", "abc")]:
        d, top, bottom = edit_distance(a, b)
        print(f"edit({a!r}, {b!r}) = {d}: {top} / {bottom}")
    print("lcs:", lcs("AGGTABQRSTUV", "GXTXAYBQSRUV"), lcs("the worst of times", "the best of times"))
    print("kmp 'it was':", kmp_search(TEXT, "it was"), "table:", kmp_table("abacabab"))
    words = re.findall(r"[a-z]+", TEXT.lower())
    vocab = Counter(words)
    print("top words:", vocab.most_common(5))
    bigrams = Counter(zip(words, words[1:]))
    print("top bigrams:", [" ".join(b) for b, _ in bigrams.most_common(3)])
    trie = Trie()
    for w, n in vocab.items():
        trie.add(w, n)
    for p in ("w", "e", "de", "x"):
        print(f"complete({p!r}):", trie.complete(p))
    for typo in ("wsdom", "seasn", "beleif", "times", "hevan"):
        print(f"correct({typo!r}) = {correct(typo, vocab)!r}")
    s = "aaabccddddde" * 2
    print("rle:", rle(s), unrle(rle(s)) == s)
    sentences = [x.strip() for x in re.split(r"[,.]", TEXT.replace("\n", " ")) if x.strip()]
    longest = max(sentences, key=len)
    print(f"{len(sentences)} clauses; longest: {longest!r}")
    print("acronym:", "".join(w[0].upper() for w in longest.split()))


if __name__ == "__main__":
    main()
