# a sample of the standard library
import math, json, re, itertools, functools, collections, string, textwrap
import hashlib, copy, heapq, bisect, operator, statistics, decimal, fractions
print(math.hypot(3, 4), json.dumps({"a": [1, None]}, sort_keys=True), json.loads("[1, 2.5]"))
print(re.sub(r"\d+", "#", "a1b22"), re.findall(r"\w+", "hi there"))
print(list(itertools.permutations("abc", 2))[:3], list(itertools.chain([1], [2])))
print(collections.Counter("hello").most_common(2), collections.deque([1, 2], maxlen=2))
print(hashlib.sha256(b"abc").hexdigest()[:16], hashlib.md5(b"").hexdigest())
print(copy.deepcopy([[1], [2]]), heapq.nsmallest(2, [5, 1, 3]), bisect.bisect([1, 3, 5], 4))
print(operator.itemgetter(1)([1, 2]), statistics.mean([1, 2, 3, 4]))
print(decimal.Decimal("0.1") + decimal.Decimal("0.2"), fractions.Fraction(3, 6))
print(textwrap.fill("aaa bbb ccc", 7), string.ascii_lowercase[:5])
print(functools.reduce(operator.mul, range(1, 6)))
