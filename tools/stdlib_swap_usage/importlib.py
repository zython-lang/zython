import importlib

m = importlib.import_module("os.path")
print(m.__name__, m.join("a", "b"))
j = importlib.import_module("json")
print(j.dumps([1]))
try:
    importlib.import_module("no_such_module_zy")
except ImportError as ex:
    print(type(ex).__name__)
print(importlib.reload(j) is j)
