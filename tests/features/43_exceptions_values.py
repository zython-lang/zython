# exceptions as values
e = ValueError("x")
print(e, repr(e), e.args, type(e).__name__)
saved = [KeyError("k"), IndexError("i"), e]
for x in saved:
    try:
        raise x
    except LookupError as le:
        print("lookup", repr(le))
    except ValueError as ve:
        print("value", ve)
errors = []
for v in ["1", "a", "3", "b"]:
    try:
        int(v)
    except ValueError as ex:
        errors.append(ex)
print(len(errors), [str(x) for x in errors])
def make(cls, *a):
    return cls(*a)
try:
    raise make(OSError, "disk")
except OSError as ex:
    print(ex)
ex = RuntimeError("late")
try:
    raise ex
except RuntimeError:
    pass
print(ex.__traceback__ is not None)
print(isinstance(e, Exception), issubclass(KeyError, LookupError), ZeroDivisionError.__mro__[1].__name__)
raise_later = lambda: (_ for _ in ()).throw(ex)
try:
    raise_later()
except RuntimeError as r:
    print(r is ex)
