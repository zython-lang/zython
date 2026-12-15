# uncaught exceptions print a traceback in CPython's format (chained, nested calls)
import sys
def a(n):
    return b(n + 1)
def b(n):
    return c(n * 2)
def c(n):
    try:
        return {}["key"]
    except KeyError as e:
        raise RuntimeError(f"failed with {n}") from e
print("start")
sys.stdout.flush()
a(1)
