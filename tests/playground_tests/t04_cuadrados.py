print(sum(x * x for x in range(5_000_000)))
print(sum(x for x in range(100) if x % 3 == 0))
total = 0
for k in range(1, 11):
    total += k * k
print(total, sum(range(10)), sum([1, 2, 3]))
