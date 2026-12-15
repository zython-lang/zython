# ExceptionGroup and except*
eg = ExceptionGroup("many", [ValueError("a"), TypeError("b"), ValueError("c")])
print(eg, len(eg.exceptions))
try:
    raise eg
except* ValueError as g:
    print("V", g.exceptions)
except* TypeError as g:
    print("T", g.exceptions)
try:
    raise ExceptionGroup("g", [KeyError("k")])
except* ValueError:
    print("no")
except* KeyError as g:
    print("K", repr(g))
try:
    try:
        raise ExceptionGroup("g", [ValueError(1), OSError(2)])
    except* ValueError:
        print("handled V")
except ExceptionGroup as rest:
    print("rest", rest.exceptions)
m, r = eg.split(ValueError)
print(repr(m), repr(r))
print(eg.subgroup(TypeError))
beg = BaseExceptionGroup("b", [KeyboardInterrupt()])
print(type(beg).__name__)
try:
    raise ValueError("solo")
except* ValueError as g:
    print(type(g).__name__, g.exceptions)
