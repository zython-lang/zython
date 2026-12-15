import fileinput
import os
import tempfile

d = tempfile.mkdtemp()
a = os.path.join(d, "a.txt")
b = os.path.join(d, "b.txt")
with open(a, "w") as f:
    f.write("alpha\nbeta\n")
with open(b, "w") as f:
    f.write("gamma\ndelta\nepsilon\n")

for line in fileinput.input(files=[a, b]):
    print(fileinput.lineno(), fileinput.filelineno(), os.path.basename(fileinput.filename()),
          fileinput.isfirstline(), line.rstrip())
fileinput.close()

with fileinput.input(files=(a, b)) as fi:
    for line in fi:
        if fi.filelineno() == 2:
            fi.nextfile()
            continue
        print("first", line.rstrip())

fi = fileinput.FileInput([b])
print(fi.readline().rstrip(), fi.readline().rstrip())
fi.close()

for line in fileinput.input(files=[a], inplace=True):
    print(line.rstrip().upper())
with open(a) as f:
    print(f.read().split())
