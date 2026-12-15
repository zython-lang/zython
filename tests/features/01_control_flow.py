# if/while/for with else, break, continue
def first_divisor(n):
    for d in range(2, n):
        if n % d == 0:
            break
    else:
        return None
    return d

print([first_divisor(n) for n in (7, 9, 15, 17, 21)])
i = 0
while i < 10:
    i += 1
    if i % 2:
        continue
    if i > 6:
        break
    print("even", i)
else:
    print("no break")
n = 3
while n:
    n -= 1
else:
    print("while-else ran", n)
for x in []:
    pass
else:
    print("empty for-else")
if 0:
    print("a")
elif "":
    print("b")
else:
    print("c")
