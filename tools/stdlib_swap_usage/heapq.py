import heapq
from heapq import heappush, heappop, heapify, heapreplace, heappushpop, nlargest, nsmallest, merge

h = []
for x in [5, 1, 8, 3, 2]:
    heappush(h, x)
print(h[0], [heappop(h) for _ in range(len(h))])
data = [9, 4, 7, 1]
heapify(data)
print(data[0], heapreplace(data, 0), heappushpop(data, 100), sorted(data))
print(nlargest(2, [3, 9, 1, 7]), nsmallest(3, [3, 9, 1, 7]))
print(nlargest(2, ["aa", "b", "cccc"], key=len), nsmallest(1, [(2, "b"), (1, "z")]))
print(list(merge([1, 4, 9], [2, 3, 10], [0])))
print(list(merge([5, 3, 1], [4, 2], reverse=True)))
