import types

ns = types.SimpleNamespace(a=1, b="x")
ns.c = 3
print(ns, ns.a, vars(ns) == {"a": 1, "b": "x", "c": 3})
def f():
    pass
print(isinstance(f, types.FunctionType), isinstance(len, types.BuiltinFunctionType))
print(isinstance(lambda: 0, types.LambdaType), type(None) is types.NoneType)
m = types.ModuleType("zymod")
print(m.__name__, isinstance(m, types.ModuleType))
print(types.MappingProxyType({"k": 1})["k"])
