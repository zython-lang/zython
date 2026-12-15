import itertools as it

print(list(it.chain([1], (2, 3))), list(it.islice(it.count(5, 2), 3)))
print(list(it.permutations("abc", 2))[:4], list(it.combinations(range(4), 2))[-2:])
print(list(it.product("ab", repeat=2)))
print([(k, list(g)) for k, g in it.groupby("aabbbc")])
print(list(it.accumulate([1, 2, 3, 4])), list(it.zip_longest("ab", "x", fillvalue="-")))
print(list(it.takewhile(lambda x: x < 3, range(10))), list(it.pairwise("abc")))
print(list(it.starmap(pow, [(2, 3), (3, 2)])), list(it.batched(range(5), 2)))
