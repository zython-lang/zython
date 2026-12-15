from _py_abc import ABCMeta
class Base(metaclass=ABCMeta):
    pass
class Impl:
    pass
Base.register(Impl)
print(issubclass(Impl, Base), isinstance(Impl(), Base), issubclass(int, Base))
