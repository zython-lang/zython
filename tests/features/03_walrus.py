# walrus operator
data = [1, 5, 8, 12, 3]
if (n := len(data)) > 3:
    print("long", n)
while (x := data.pop()) != 8:
    print("popped", x)
print(data)
print([y for v in range(6) if (y := v * v) > 4])
print((z := 10) + z)
import re
if (m := re.match(r"(\d+)-(\d+)", "12-34")):
    print(m.group(1), m.group(2))
