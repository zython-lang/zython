import io
import pickle
import pickletools
from pickletools import dis, genops, optimize, opcodes

data = pickle.dumps([1, "a"], protocol=2)
print([op.name for op, arg, pos in genops(data)])
out = io.StringIO()
dis(data, out)
print(out.getvalue().splitlines()[0][:40])
print(pickle.loads(optimize(data)) == [1, "a"], len(opcodes) > 50)
print(pickletools.code2op[b"N"[0:1].decode()].name)
