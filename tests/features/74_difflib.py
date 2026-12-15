import difflib
from difflib import (SequenceMatcher, Differ, Match, get_close_matches, ndiff, restore,
                     unified_diff, context_diff, diff_bytes, IS_LINE_JUNK, IS_CHARACTER_JUNK)


def show(label, value):
    print(label, "->", value)


def isblank(x: str) -> bool:
    return x == " "


# --- Match
m = Match(1, 2, 3)
show("match repr", repr(m))
show("match unpack", tuple(m))
show("match fields", (m.a, m.b, m.size))
show("match eq", (m == Match(1, 2, 3), m == Match(1, 2, 4), m == (1, 2, 3), m[0], m[-1], len(m)))
a, b, size = m
show("match destructure", (a, b, size))

# --- ratios
s = SequenceMatcher(None, "abcd", "bcde")
show("ratio", s.ratio())
show("quick_ratio", s.quick_ratio())
show("real_quick_ratio", s.real_quick_ratio())
show("empty ratio", SequenceMatcher().ratio())
show("identical", SequenceMatcher(None, "abc", "abc").ratio())
show("disjoint", SequenceMatcher(None, "abc", "xyz").ratio())
show("one empty", (SequenceMatcher(None, "abc", "").ratio(), SequenceMatcher(None, "", "abc").ratio()))
s = SequenceMatcher(isblank, "private Thread currentThread;", "private volatile Thread currentThread;")
show("junk ratio", round(s.ratio(), 4))
show("junk blocks", s.get_matching_blocks())
show("junk opcodes", s.get_opcodes())
show("bjunk", sorted(s.bjunk))

# --- longest match
s = SequenceMatcher(None, " abcd", "abcd abcd")
show("flm", s.find_longest_match(0, 5, 0, 9))
s = SequenceMatcher(isblank, " abcd", "abcd abcd")
show("flm junk", s.find_longest_match(0, 5, 0, 9))
s = SequenceMatcher(None, "ab", "c")
show("flm none", s.find_longest_match(0, 2, 0, 1))
show("flm defaults", SequenceMatcher(None, "xxabcxx", "yyabcyy").find_longest_match())
show("flm sub", SequenceMatcher(None, "abcabc", "abcabc").find_longest_match(1, 5, 1, 5))

# --- matching blocks / opcodes
s = SequenceMatcher(None, "abxcd", "abcd")
show("blocks", list(s.get_matching_blocks()))
a = "qabxcd"
b = "abycdf"
s = SequenceMatcher(None, a, b)
for tag, i1, i2, j1, j2 in s.get_opcodes():
    print("%7s a[%d:%d] (%s) b[%d:%d] (%s)" % (tag, i1, i2, a[i1:i2], j1, j2, b[j1:j2]))
for block in s.get_matching_blocks():
    print("a[%d] and b[%d] match for %d elements" % tuple(block))
show("opcodes equal", SequenceMatcher(None, "abc", "abc").get_opcodes())
show("opcodes empty", SequenceMatcher(None, "", "").get_opcodes())
show("opcodes insert", SequenceMatcher(None, "", "abc").get_opcodes())
show("opcodes delete", SequenceMatcher(None, "abc", "").get_opcodes())

# --- lists of tokens / non-str elements
s = SequenceMatcher(None, ["the", "quick", "fox"], ["the", "slow", "fox", "jumps"])
show("list opcodes", s.get_opcodes())
show("list ratio", s.ratio())
s = SequenceMatcher(None, [1, 2, 3, 4, 5], [1, 3, 4, 6])
show("int opcodes", s.get_opcodes())
show("int blocks", s.get_matching_blocks())

# --- set_seq
s = SequenceMatcher()
s.set_seqs("abcd", "bcde")
show("set_seqs", s.ratio())
s.set_seq1("bcde")
show("set_seq1", s.ratio())
s.set_seq2("abcd")
show("set_seq2", s.ratio())
show("a b attrs", (s.a, s.b))

# --- grouped opcodes
a = [str(i) for i in range(1, 40)]
b = a[:]
b = b[:8] + ['i'] + b[8:]
b[20] = b[20] + 'x'
b = b[:23] + b[28:]
b[30] = b[30] + 'y'
groups = list(SequenceMatcher(None, a, b).get_grouped_opcodes())
show("grouped", groups)
show("grouped n=1", list(SequenceMatcher(None, a, b).get_grouped_opcodes(1)))
show("grouped n=0", list(SequenceMatcher(None, a, b).get_grouped_opcodes(0)))
show("grouped same", list(SequenceMatcher(None, a, a).get_grouped_opcodes()))
show("grouped empty", list(SequenceMatcher(None, [], []).get_grouped_opcodes()))

# --- autojunk
long_a = "x" * 300 + "abc" + "y" * 10
long_b = "x" * 300 + "abd" + "y" * 10
s1 = SequenceMatcher(None, long_a, long_b)
s2 = SequenceMatcher(None, long_a, long_b, autojunk=False)
show("autojunk", (round(s1.ratio(), 5), round(s2.ratio(), 5), sorted(list(s1.bpopular)), sorted(list(s2.bpopular))))
show("autojunk blocks", (s1.get_matching_blocks(), s2.get_matching_blocks()))

# --- get_close_matches
show("close 1", get_close_matches("appel", ["ape", "apple", "peach", "puppy"]))
show("close kw", get_close_matches("wheel", ["while", "for", "wheel", "whale", "heel"], n=2, cutoff=0.5))
show("close none", get_close_matches("Apple", ["while", "if", "for"]))
show("close all", get_close_matches("abc", ["abc", "abd", "abe", "abf"], n=10, cutoff=0.0))
show("close ties", get_close_matches("ab", ["ac", "ad", "ae", "af"], n=2, cutoff=0.3))
try:
    show("close bad n", get_close_matches("a", ["a"], n=0))
except Exception as e:
    print("close bad n", "->", type(e).__name__, e)
try:
    show("close bad cutoff", get_close_matches("a", ["a"], cutoff=1.5))
except Exception as e:
    print("close bad cutoff", "->", type(e).__name__, e)

# --- unified_diff
x = ["one\n", "two\n", "three\n", "four\n"]
y = ["zero\n", "one\n", "three\n", "four\n", "five\n"]
print("".join(unified_diff(x, y, "a.txt", "b.txt")), end="")
print("".join(unified_diff(x, y, "a.txt", "b.txt", "2020-01-01", "2021-02-03", n=1)), end="")
show("unified lineterm", list(unified_diff(["a", "b"], ["a", "c"], lineterm="")))
show("unified same", list(unified_diff(x, x)))
show("unified empty", list(unified_diff([], [])))
show("unified from empty", list(unified_diff([], ["a\n"], "x", "y")))
show("unified to empty", list(unified_diff(["a\n", "b\n"], [], "x", "y")))
big_a = [str(i) + "\n" for i in range(30)]
big_b = list(big_a)
big_b[3] = "three\n"
big_b[25] = "twenty-five\n"
show("unified big", list(unified_diff(big_a, big_b, n=2)))

# --- context_diff
print("".join(context_diff(x, y, "a.txt", "b.txt")), end="")
print("".join(context_diff(["a\n", "b\n", "c\n"], ["a\n", "c\n"], "f1", "f2", "d1", "d2", n=1)), end="")
show("context same", list(context_diff(x, x)))
show("context insert", list(context_diff(["a\n"], ["a\n", "b\n"])))
show("context delete", list(context_diff(["a\n", "b\n"], ["a\n"])))
show("context replace", list(context_diff(["a\n", "b\n"], ["a\n", "c\n"], lineterm="")))

# --- type errors
try:
    show("unified str input", list(unified_diff("abc", "abd")))
except Exception as e:
    print("unified str input", "->", type(e).__name__, e)
try:
    show("unified bytes lines", list(unified_diff([b"a"], [b"b"])))
except Exception as e:
    print("unified bytes lines", "->", type(e).__name__, e)
try:
    show("unified bad name", list(unified_diff(["a"], ["b"], fromfile=3)))
except Exception as e:
    print("unified bad name", "->", type(e).__name__, e)
try:
    show("context bad lineterm", list(context_diff(["a"], ["b"], lineterm=None)))
except Exception as e:
    print("context bad lineterm", "->", type(e).__name__, e)

# --- diff_bytes
show("diff_bytes", list(diff_bytes(unified_diff, [b"a\n", b"b\n"], [b"a\n", b"c\n"], b"f1", b"f2")))
try:
    show("diff_bytes str", list(diff_bytes(unified_diff, ["a\n"], ["b\n"])))
except Exception as e:
    print("diff_bytes str", "->", type(e).__name__, e)

# --- ndiff / Differ
text1 = ["one\n", "two\n", "three\n"]
text2 = ["ore\n", "tree\n", "emu\n"]
print("".join(ndiff(text1, text2)), end="")
show("ndiff same", list(ndiff(["a\n", "b\n"], ["a\n", "b\n"])))
show("ndiff empty", list(ndiff([], [])))
show("ndiff insert", list(ndiff([], ["a\n"])))
show("ndiff delete", list(ndiff(["a\n"], [])))
show("ndiff tabs", list(ndiff(["\tabc def\n"], ["\tabd def\n"])))
show("ndiff linejunk", list(ndiff(["a\n", "\n", "b\n"], ["a\n", "c\n", "b\n"], linejunk=IS_LINE_JUNK)))
show("ndiff charjunk none", list(ndiff(["hello world\n"], ["hallo  world\n"], charjunk=None)))
show("ndiff chars", list(ndiff("abcde", "abXde")))
d = Differ()
res = list(d.compare(["abcd\n", "x\n", "same\n"], ["abXd\n", "same\n", "added\n"]))
show("differ", res)
show("differ many", list(Differ().compare(["a1\n", "b2\n", "c3\n", "d4\n"], ["a1\n", "B2\n", "c3x\n", "e5\n", "f6\n"])))
show("differ fancy", list(Differ().compare(["private Thread currentThread;\n"], ["private volatile Thread currentThread;\n"])))
show("differ fancy 2", list(Differ().compare(["abc def ghi jkl\n", "unrelated\n"], ["abc xef ghi jkl\n", "different\n"])))
delta = list(ndiff(text1, text2))
show("restore 1", list(restore(delta, 1)))
show("restore 2", list(restore(delta, 2)))
try:
    show("restore bad", list(restore(delta, 3)))
except Exception as e:
    print("restore bad", "->", type(e).__name__, e)
it = ndiff(["a\n"], ["b\n"])
show("generator next", next(it))

# --- junk helpers
show("IS_LINE_JUNK", [IS_LINE_JUNK(s) for s in ["\n", "  #   \n", "hello\n", "", "# c\n", "#\n"]])
show("IS_CHARACTER_JUNK", [IS_CHARACTER_JUNK(c) for c in [" ", "\t", "\n", "x"]])
