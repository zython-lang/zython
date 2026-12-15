import _operator
c = _operator._compare_digest
def show(a, b):
    try:
        print(repr(a)[:14], repr(b)[:14], c(a, b))
    except Exception as e:
        print(repr(a)[:14], repr(b)[:14], type(e).__name__, e)
for a, b in ((b"ab", b"ab"), (b"ab", b"ac"), ("ab", "ab"), ("ab", "ac"), ("a", "ab"), (b"", b""), ("", ""),
             (b"ab", "ab"), ("ab", b"ab"), (b"a", 1), (1, b"a"), ("a", 1), (1, "a"),
             (None, None), (None, b"a"), ([1], [1]), ("é", "a"), ("a", "é"), ("é", "é")):
    show(a, b)
import operator, hmac
print(operator.add(1, 2), operator.itemgetter(1)([5, 6]))
print(hmac.compare_digest(b"x", b"x"), hmac.compare_digest("a", "b"))
