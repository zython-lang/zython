import math

a = math.arange(5)
try:
    print(a[10])
except IndexError as e:
    print("IndexError", e)
print(a[-1])
print(a[7])
