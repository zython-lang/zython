# __init_subclass__
registry = []
class Base:
    def __init_subclass__(cls, tag="none", **kw):
        super().__init_subclass__(**kw)
        cls.tag = tag
        registry.append(cls.__name__)
        print("subclass", cls.__name__, tag)
class A(Base, tag="a"):
    pass
class B(A):
    pass
class C(Base, tag="c"):
    pass
print(registry, A.tag, B.tag, C.tag, Base.__dict__.get("tag"))
class Plugin:
    plugins = {}
    def __init_subclass__(cls, **kw):
        super().__init_subclass__(**kw)
        Plugin.plugins[cls.__name__.lower()] = cls
class Foo(Plugin): pass
class Bar(Plugin): pass
print(sorted(Plugin.plugins), Plugin.plugins["foo"] is Foo)
