import fileinput
import os
import tempfile
from fileinput import FileInput, input as finput

d = tempfile.mkdtemp()
p1 = os.path.join(d, "one.txt")
p2 = os.path.join(d, "two.txt")
with open(p1, "w") as f:
    f.write("a\nb\n")
with open(p2, "w") as f:
    f.write("c\n")
for line in finput([p1, p2]):
    print(fileinput.filename() == (p1 if fileinput.lineno() <= 2 else p2), fileinput.lineno(), fileinput.filelineno(), repr(line))
fileinput.close()
with FileInput([p1, p2]) as fi:
    print([l.strip() for l in fi], fi.lineno())
with FileInput([p1], inplace=True) as fi:
    for line in fi:
        print(line.strip().upper())
with open(p1) as f:
    print(repr(f.read()))
print(fileinput.isfirstline.__name__, fileinput.nextfile.__name__)
