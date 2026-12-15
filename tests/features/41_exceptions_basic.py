# try/except/else/finally, raise from
def f(v):
    try:
        r = 10 // v
    except ZeroDivisionError as e:
        print("zde", e)
        return "err"
    except (TypeError, ValueError):
        return "tv"
    else:
        print("else")
        return r
    finally:
        print("finally")
print(f(2), f(0), f("a"))
try:
    try:
        int("x")
    except ValueError as e:
        raise RuntimeError("wrapped") from e
except RuntimeError as e:
    print(e, repr(e.__cause__), e.__suppress_context__)
try:
    try:
        1 / 0
    except ZeroDivisionError:
        raise KeyError("k")
except KeyError as e:
    print(type(e.__context__).__name__)
try:
    raise ValueError
except ValueError as e:
    print(repr(e), e.args)
def g():
    for i in range(3):
        try:
            if i == 1:
                continue
            if i == 2:
                return "ret"
        finally:
            print("fin", i)
print(g())
try:
    raise ValueError("a") from None
except ValueError as e:
    print(e.__cause__, e.__suppress_context__)
