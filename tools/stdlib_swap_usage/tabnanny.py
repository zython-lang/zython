import os
import tempfile
import tabnanny
from tabnanny import check, NannyNag, process_tokens, Whitespace

d = tempfile.mkdtemp()
good = os.path.join(d, "good.py")
bad = os.path.join(d, "bad.py")
with open(good, "w") as f:
    f.write("if 1:\n    x = 1\n")
with open(bad, "w") as f:
    f.write("if 1:\n        x = 1\n\ty = 2\n")
print(check(good))
w = Whitespace("\t  ")
print(w.is_simple, w.equal(w), w.less(Whitespace("  ")), w.indent_level(8), w.longest_run_of_spaces())
print(tabnanny.verbose, tabnanny.filename_only, NannyNag.__name__)
