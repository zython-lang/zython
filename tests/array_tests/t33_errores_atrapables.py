# The library's errors of arrays are exceptions a handler takes: operands
# that do not broadcast together, a value that does not fit where it goes,
# an index out of its axis, the truth of more than one element.
import math
a = math.zeros(3)
b = math.ones(4)
try:
    c = a + b
    print("no")
except ValueError as e:
    print("ValueError", e)
try:
    a[5] = 1.0
except IndexError as e:
    print("IndexError", e)
try:
    a[0:2] = b
except ValueError as e:
    print("ValueError", type(e).__name__)
try:
    a += b
except ValueError as e:
    print("ValueError", type(e).__name__)
try:
    if a:
        print("no")
except ValueError as e:
    print("ValueError", e)
a[1] = 7.0
print(a.tolist(), (a + 1.0).tolist())
