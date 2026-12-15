import dbm
import dbm.dumb
import os
import tempfile

print(dbm.whichdb("/nonexistent/zy_dbm_probe"))
print(dbm.error[0].__name__)
d = tempfile.mkdtemp()
path = os.path.join(d, "db")
with dbm.dumb.open(path, "c") as db:
    db[b"a"] = b"1"
    db["b"] = "2"
    print(sorted(db.keys()), len(db), b"a" in db)
    del db[b"a"]
with dbm.dumb.open(path, "r") as db:
    print(db[b"b"], list(db.keys()))
print(dbm.whichdb(path))
with dbm.open(path, "r") as db:
    print(db[b"b"])
