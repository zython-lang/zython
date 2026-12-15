import difflib
from difflib import SequenceMatcher, unified_diff, ndiff, get_close_matches, context_diff, Differ

a = ["one", "two", "three", "four"]
b = ["one", "2", "three", "four", "five"]
print("\n".join(unified_diff(a, b, "a.txt", "b.txt", lineterm="", n=1)))
print("\n".join(ndiff(["abc\n", "def\n"], ["abd\n", "def\n"])).replace("\n\n", "\n"), end="")
print(get_close_matches("appel", ["ape", "apple", "peach", "puppy"], n=2, cutoff=0.5))
sm = SequenceMatcher(None, "abcdef", "abxdefg")
print(round(sm.ratio(), 4), sm.get_matching_blocks(), sm.find_longest_match(0, 6, 0, 7))
print([(t, i1, i2, j1, j2) for t, i1, i2, j1, j2 in sm.get_opcodes()])
print("".join(context_diff(["x\n", "y\n"], ["x\n", "z\n"], "f1", "f2")), end="")
print("".join(Differ().compare(["a\n", "b\n"], ["a\n", "c\n"])), end="")
print(difflib.IS_CHARACTER_JUNK(" "), difflib.IS_LINE_JUNK("  \n"), round(SequenceMatcher(None, "a", "a").quick_ratio(), 2))
