import sys
import traceback

def keep(text):
    # Lines without the file paths, which differ from run to run.
    return [l for l in text.splitlines() if not l.lstrip().startswith("File ")]

def a(n):
    return b(n + 1)

def b(n):
    return {}["key"] if n else 0

def c():
    raise ValueError("deep %d" % 3)

try:
    a(0)
except KeyError as e:
    tb = e.__traceback__
    print([(f.name, f.lineno) for f in traceback.extract_tb(tb)])
    print(traceback.format_exception_only(e))
    print(keep(traceback.format_exc()))
    print(keep("".join(traceback.format_exception(e))))
    print(keep("".join(traceback.format_exception(type(e), e, tb, limit=1))))

try:
    try:
        c()
    except ValueError as inner:
        raise RuntimeError("outer") from inner
except RuntimeError as e:
    print(keep("".join(traceback.format_exception(e))))
    te = traceback.TracebackException.from_exception(e)
    print(te.exc_type_str, str(te), te.__cause__ is not None, [f.name for f in te.stack])
    print(keep("".join(te.format_exception_only())))
    print(keep("".join(te.format())))

try:
    try:
        1 / 0
    except ZeroDivisionError:
        raise KeyError("ctx")
except KeyError as e:
    print(keep("".join(traceback.format_exception(e))))

class Err(Exception):
    pass
print(traceback.format_exception_only(Err, Err("x")))
print(traceback.format_exception_only(ValueError, ValueError()))
print(traceback.format_list([("f.py", 3, "fn", "code()")]))
print(len(traceback.extract_stack()) >= 1, traceback.extract_stack()[-1].name)
try:
    a(0)
except KeyError:
    traceback.print_exc(file=sys.stdout, limit=0)
    traceback.print_exception(ValueError("pe"), file=sys.stdout)
traceback.print_stack(file=sys.stdout, limit=1) if False else None
s = traceback.StackSummary.from_list([("f.py", 3, "fn", "code()")])
print(s.format())
print(traceback.FrameSummary("f.py", 3, "fn", line="x = 1").line)
