import bisect
from bisect import bisect_left, bisect_right, insort, insort_left, insort_right

a = [1, 2, 4, 4, 8]
print(bisect_left(a, 4), bisect_right(a, 4), bisect.bisect(a, 5), bisect_left(a, 0), bisect_right(a, 99))
insort(a, 3)
insort_left(a, 4)
insort_right(a, 9)
print(a)
print(bisect_left(a, 4, 2, 5), bisect_right(a, 4, lo=1, hi=4))
print(bisect_left(["a", "c", "e"], "d"), bisect_right(["a", "c", "e"], "c"))
words = ["Apple", "banana", "Cherry"]
print(bisect_left(words, "b", key=str.lower), bisect_right(words, "BANANA", key=str.lower))
