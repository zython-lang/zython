import getopt
from getopt import getopt as go, gnu_getopt, GetoptError

print(go(["-a", "-b", "val", "rest"], "ab:"))
print(go(["--long", "--name=x", "file"], "", ["long", "name="]))
print(gnu_getopt(["file1", "-v", "file2"], "v"))
try:
    go(["-z"], "a")
except GetoptError as e:
    print("GetoptError", e.opt, e.msg)
try:
    go(["--nope"], "", ["yes"])
except getopt.GetoptError as e:
    print("GetoptError", e.opt)
print(go(["-ab", "-c1"], "abc:"))
