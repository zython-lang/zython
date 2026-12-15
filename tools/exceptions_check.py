#!/usr/bin/env python3
"""Exception semantics: python3 -I against `zy run`.

Each scenario is a function of its own in a generated program (tools/aliasing_check.py runs them: a
scenario that does not compile is dropped and reported, the rest are compared on stdout and exit status).
Rows of the builtin tables print the outcome with type, str(e), repr(e) and e.args; stderr is not compared.

    python3 tools/exceptions_check.py [--zy PATH] [--out DIR] [--only TEXT] [--list]
"""
import argparse
import os
import re
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aliasing_check as ac  # noqa: E402

ac.IMPORTS = "import math\nimport sys\nimport os\nimport errno\n"


def block(label, code):
    return (label, ac.wrap(label, "\n" + code))


def row(expr):
    """One table row: an expression (printed) or, with a leading '!', a statement."""
    lab = repr(expr.lstrip("!"))
    body = expr[1:] if expr.startswith("!") else f"print({lab}, 'OK', repr({expr}))"
    return (f"    try:\n        {body}\n    except BaseException as e:\n"
            f"        print({lab}, 'EXC', type(e).__name__, repr(str(e)), repr(e), e.args)\n")


ROW_SIZE = [3]


def table(label, exprs, size=None, pre=""):
    size = size or ROW_SIZE[0]
    out = []
    for i in range(0, len(exprs), size):
        rows = "".join(row(x) for x in exprs[i:i + size])
        out.append(block(f"{label}#{i // size}", pre + "def go():\n" + rows + "go()"))
    return out


# ---- control flow -----------------------------------------------------------------------------

def flow():
    out = []
    out.append(block("flow:return-in-finally", """
def f1():
    try:
        return 'try'
    finally:
        print('f1 finally')
def f2():
    try:
        return 'try'
    finally:
        return 'finally'
def f3():
    try:
        raise ValueError('lost')
    finally:
        return 'swallowed'
def f4():
    try:
        return 1
    except Exception:
        return 2
    else:
        return 3
    finally:
        print('f4 finally')
def f5():
    try:
        pass
    except Exception:
        return 2
    else:
        return 3
    finally:
        print('f5 finally')
def f6():
    for i in range(3):
        try:
            return i
        finally:
            print('f6', i)
def f7():
    x = 1
    try:
        return x
    finally:
        x = 2
print(f1(), f2(), f3(), f4(), f5(), f6(), f7())
"""))
    out.append(block("flow:break-continue-in-finally", """
def g1():
    out = []
    for i in range(4):
        try:
            if i == 1:
                continue
            if i == 3:
                break
            out.append(('body', i))
        finally:
            out.append(('fin', i))
    return out
def g2():
    out = []
    for i in range(3):
        try:
            raise ValueError(i)
        except ValueError as e:
            out.append(('exc', e.args[0]))
            continue
        finally:
            out.append(('fin', i))
    return out
def g3():
    out = []
    for i in range(3):
        try:
            raise KeyError(i)
        finally:
            out.append(('fin', i))
            continue
    return out
def g4():
    for i in range(3):
        try:
            raise KeyError(i)
        finally:
            break
    return i
def g5():
    i = 0
    while True:
        i += 1
        try:
            try:
                if i < 3:
                    continue
                break
            finally:
                print('inner fin', i)
        finally:
            print('outer fin', i)
    return i
def g6():
    for i in range(2):
        for j in range(3):
            try:
                if j == 1:
                    break
            finally:
                print('g6', i, j)
    return 'done'
def g7():
    for i in range(2):
        try:
            return 'r', i
        finally:
            continue
    return 'after'
print(g1(), g2(), g3(), g4(), g5(), g6(), g7())
"""))
    out.append(block("flow:else-finally-order", """
def run(kind):
    log = []
    try:
        log.append('try')
        if kind == 'raise':
            raise ValueError('v')
        if kind == 'other':
            raise KeyError('k')
    except ValueError as e:
        log.append('except ' + str(e))
    else:
        log.append('else')
    finally:
        log.append('finally')
    return log
for k in ('ok', 'raise'):
    print(k, run(k))
try:
    run('other')
except KeyError as e:
    print('escaped', repr(e))
def h():
    try:
        try:
            raise ValueError('a')
        except ValueError:
            raise KeyError('b')
        finally:
            print('inner finally')
    except KeyError as e:
        print('outer', repr(e), repr(e.__context__))
    else:
        print('no')
h()
def e_in_else():
    try:
        try:
            pass
        except Exception:
            print('not here')
        else:
            raise RuntimeError('from else')
    except RuntimeError as e:
        print('caught', e, e.__context__)
e_in_else()
def e_in_finally():
    try:
        try:
            raise ValueError('first')
        finally:
            raise KeyError('second')
    except KeyError as e:
        print(repr(e), repr(e.__context__), e.__cause__, e.__suppress_context__)
e_in_finally()
"""))
    out.append(block("flow:reraise", """
def r1():
    try:
        try:
            raise ValueError('x')
        except ValueError:
            raise
    except ValueError as e:
        return repr(e), e.__context__
def r2():
    try:
        try:
            raise ValueError('x')
        except ValueError as e:
            raise e
    except ValueError as e:
        return repr(e), e.__context__
def r3():
    try:
        try:
            raise ValueError('x')
        except ValueError as e:
            raise TypeError('y')
    except TypeError as e:
        return repr(e), repr(e.__context__), e.__cause__
def r4():
    try:
        try:
            raise ValueError('x')
        except ValueError:
            try:
                raise KeyError('inner')
            except KeyError:
                pass
            raise
    except Exception as e:
        return repr(e), e.__context__
def r5():
    try:
        raise
    except RuntimeError as e:
        return str(e), e.__context__
def r6():
    try:
        try:
            raise ValueError('x')
        finally:
            print('fin', sys.exc_info()[0])
    except ValueError:
        return sys.exc_info()[0]
def r7():
    print(sys.exc_info()[0])
    try:
        raise OSError('o')
    except OSError:
        print(sys.exc_info()[0].__name__, repr(sys.exc_info()[1]))
        try:
            raise KeyError('k')
        except KeyError:
            print(sys.exc_info()[0].__name__)
        print(sys.exc_info()[0].__name__)
    print(sys.exc_info()[0])
def r8():
    try:
        raise ValueError
    except ValueError as e:
        saved = e
    try:
        print(e)
    except NameError as n:
        print('NameError', n)
    return repr(saved), saved.args
def r9():
    e = 'before'
    try:
        raise ValueError
    except ValueError as e:
        pass
    try:
        print(e)
    except NameError as n:
        print('NameError', n)
    except UnboundLocalError as n:
        print('UnboundLocalError', n)
print(r1(), r2(), r3(), r4(), r5(), r6(), sep='\\n')
r7()
print(r8())
r9()
"""))
    return out


# ---- chaining ---------------------------------------------------------------------------------

def chain():
    out = []
    out.append(block("chain:from", """
def chain(e):
    return [type(x).__name__ + ':' + str(x) for x in (e, e.__cause__, e.__context__)]
def c1():
    try:
        try:
            raise ValueError('inner')
        except ValueError as v:
            raise KeyError('outer') from v
    except KeyError as k:
        return chain(k), k.__suppress_context__, k.__cause__ is k.__context__
def c2():
    try:
        try:
            raise ValueError('inner')
        except ValueError:
            raise KeyError('outer') from None
    except KeyError as k:
        return chain(k), k.__suppress_context__, k.__cause__
def c3():
    try:
        raise KeyError('outer') from ValueError('given')
    except KeyError as k:
        return chain(k), k.__suppress_context__
def c4():
    try:
        try:
            raise ValueError('inner')
        except ValueError:
            raise KeyError('outer') from TypeError('cause')
    except KeyError as k:
        return chain(k), k.__suppress_context__
def c5():
    try:
        raise KeyError('x') from 5
    except TypeError as t:
        return 'TypeError', str(t)
def c6():
    try:
        raise KeyError('x') from KeyError
    except KeyError as k:
        return repr(k.__cause__), type(k.__cause__).__name__
def c7():
    try:
        raise 5
    except TypeError as t:
        return str(t)
def c8():
    try:
        raise str
    except TypeError as t:
        return str(t)
def c9():
    try:
        raise ValueError
    except ValueError as v:
        return repr(v), v.args, str(v)
def c10():
    try:
        raise ValueError()
    except ValueError as v:
        return repr(v), v.args
def c11():
    try:
        raise ValueError('a', 2, [3])
    except ValueError as v:
        return repr(v), v.args, str(v)
print(c1(), c2(), c3(), c4(), c5(), c6(), c7(), c8(), c9(), c10(), c11(), sep='\\n')
"""))
    out.append(block("chain:set-attrs", """
e = ValueError('a')
print(e.__cause__, e.__context__, e.__suppress_context__, e.__traceback__)
e.__cause__ = KeyError('c')
print(repr(e.__cause__), e.__suppress_context__)
e2 = ValueError('b')
e2.__context__ = TypeError('t')
print(repr(e2.__context__), e2.__suppress_context__)
e2.__suppress_context__ = True
print(e2.__suppress_context__)
try:
    e2.__cause__ = 3
except TypeError as t:
    print('TypeError', t)
try:
    e2.__context__ = 3
except TypeError as t:
    print('TypeError', t)
e3 = ValueError('c').with_traceback(None)
print(repr(e3), e3.__traceback__)
try:
    raise ValueError('w')
except ValueError as v:
    tb = v.__traceback__
    print(tb is not None, type(tb).__name__, tb.tb_lineno > 0, tb.tb_next)
e4 = KeyError('k')
e4.args = ('new', 'args')
print(repr(e4), str(e4), e4.args)
e5 = ValueError('x')
e5.note = 'extra'
print(e5.note, e5.__dict__)
e6 = ValueError('x')
e6.add_note('n1')
e6.add_note('n2')
print(e6.__notes__)
"""))
    out.append(block("chain:implicit-context", """
def ctx(e):
    out = []
    while e is not None:
        out.append(type(e).__name__ + '(' + str(e) + ')')
        e = e.__context__
    return out
def i1():
    try:
        try:
            raise ValueError('1')
        except ValueError:
            try:
                raise KeyError('2')
            except KeyError:
                raise TypeError('3')
    except TypeError as t:
        return ctx(t)
def i2():
    try:
        try:
            raise ValueError('1')
        except ValueError as e:
            raise e
    except ValueError as t:
        return ctx(t)
def i3():
    try:
        try:
            raise ValueError('1')
        except ValueError as e:
            raise KeyError('2')
        finally:
            pass
    except KeyError as t:
        return ctx(t)
def i4():
    try:
        1 / 0
    except ZeroDivisionError:
        try:
            [][1]
        except IndexError as t:
            return ctx(t)
def i5():
    try:
        try:
            {}['a']
        except KeyError:
            int('x')
    except ValueError as t:
        return ctx(t)
def i6():
    e = ValueError('loop')
    try:
        try:
            raise e
        except ValueError:
            raise e
    except ValueError as t:
        return ctx(t)
def i7():
    a = ValueError('a')
    b = KeyError('b')
    try:
        try:
            raise a
        except ValueError:
            raise b
    except KeyError:
        pass
    try:
        try:
            raise b
        except KeyError:
            raise a
    except ValueError as t:
        return ctx(t)[:4]
print(i1(), i2(), i3(), i4(), i5(), i6(), i7(), sep='\\n')
"""))
    return out


# ---- catching ---------------------------------------------------------------------------------

BUILTINS = ["BaseException", "Exception", "ArithmeticError", "AssertionError", "AttributeError", "BufferError", "EOFError",
            "FloatingPointError", "GeneratorExit", "ImportError", "ModuleNotFoundError", "IndexError", "KeyError",
            "KeyboardInterrupt", "LookupError", "MemoryError", "NameError", "NotImplementedError", "OSError", "OverflowError",
            "RecursionError", "ReferenceError", "RuntimeError", "StopAsyncIteration", "StopIteration", "SyntaxError",
            "IndentationError", "TabError", "SystemError", "SystemExit", "TypeError", "UnboundLocalError", "UnicodeError",
            "UnicodeDecodeError", "UnicodeEncodeError", "UnicodeTranslateError", "ValueError", "ZeroDivisionError",
            "BlockingIOError", "ChildProcessError", "ConnectionError", "BrokenPipeError", "ConnectionAbortedError",
            "ConnectionRefusedError", "ConnectionResetError", "FileExistsError", "FileNotFoundError", "InterruptedError",
            "IsADirectoryError", "NotADirectoryError", "PermissionError", "ProcessLookupError", "TimeoutError",
            "EnvironmentError", "IOError", "Warning", "UserWarning", "DeprecationWarning", "RuntimeWarning",
            "FutureWarning", "ResourceWarning", "BytesWarning", "ImportWarning", "PendingDeprecationWarning",
            "SyntaxWarning", "UnicodeWarning", "EncodingWarning", "BaseExceptionGroup", "ExceptionGroup"]


def catch():
    out = []
    names = BUILTINS
    for i in range(0, len(names), 12):
        part = names[i:i + 12]
        out.append(block(f"catch:hierarchy#{i // 12}", "def go():\n" + "".join(
            f"    print({n!r}, {n}.__name__, [b.__name__ for b in {n}.__mro__], {n}.__bases__ == ({n}.__mro__[1],), "
            f"issubclass({n}, Exception), issubclass({n}, BaseException), issubclass({n}, OSError), issubclass({n}, LookupError), "
            f"issubclass({n}, ArithmeticError), issubclass({n}, Warning), issubclass({n}, ValueError), issubclass({n}, RuntimeError))\n"
            for n in part) + "go()"))
    out.append(block("catch:by-class-tuple-base", """
def classify(exc):
    try:
        raise exc
    except (KeyError, IndexError) as e:
        return 'lookup-tuple', type(e).__name__
    except ArithmeticError as e:
        return 'arith', type(e).__name__
    except (OSError,) as e:
        return 'os', type(e).__name__
    except ValueError:
        return 'value'
    except Exception as e:
        return 'exception', type(e).__name__
    except BaseException as e:
        return 'base', type(e).__name__
for exc in (KeyError('k'), IndexError('i'), LookupError('l'), ZeroDivisionError('z'), OverflowError('o'), FloatingPointError('f'),
            FileNotFoundError('f'), PermissionError('p'), TimeoutError('t'), ConnectionResetError('c'), UnicodeDecodeError('utf-8', b'\\xff', 0, 1, 'bad'),
            ValueError('v'), UnicodeError('u'), TypeError('t'), SystemExit(1), KeyboardInterrupt(), GeneratorExit(), StopIteration(),
            RecursionError('r'), NotImplementedError('n'), ModuleNotFoundError('m')):
    print(type(exc).__name__, classify(exc))
"""))
    out.append(block("catch:alias-and-variable", """
Alias = ValueError
class Mine(Alias):
    pass
group = (KeyError, Mine)
def a1(exc):
    try:
        raise exc
    except Alias as e:
        return 'alias', type(e).__name__
    except group as e:
        return 'group', type(e).__name__
    except Exception:
        return 'other'
print(a1(ValueError()), a1(Mine()), a1(KeyError()), a1(TypeError()), a1(UnicodeError()))
def a2(which):
    classes = [ValueError, KeyError, (TypeError, (OSError, EOFError))]
    cls = classes[which]
    try:
        raise [ValueError, KeyError, EOFError][which]('x')
    except cls as e:
        return 'caught', repr(e)
print(a2(0), a2(1), a2(2))
def a3():
    try:
        try:
            raise ValueError('v')
        except 5:
            return 'no'
    except TypeError as t:
        return 'TypeError', str(t)
def a4():
    try:
        try:
            raise ValueError('v')
        except (KeyError, 'x'):
            return 'no'
    except TypeError as t:
        return 'TypeError', str(t)
def a5():
    try:
        try:
            raise ValueError('v')
        except int:
            return 'no'
    except TypeError as t:
        return 'TypeError', str(t)
def a6():
    try:
        try:
            raise ValueError('v')
        except KeyError:
            return 'no'
        except 5:
            return 'bad'
    except ValueError as t:
        return 'ValueError passes the unmatched handlers', str(t)
print(a3(), a4(), a5(), a6(), sep='\\n')
def a7():
    try:
        raise ValueError('v')
    except (): 
        return 'empty tuple catches'
    except ValueError:
        return 'fell through the empty tuple'
print(a7())
class Meta(type):
    def __instancecheck__(cls, inst):
        return True
    def __subclasscheck__(cls, sub):
        return True
class Weird(Exception, metaclass=Meta):
    pass
def a8():
    try:
        raise KeyError('k')
    except Weird as e:
        return 'weird caught', repr(e)
    except KeyError:
        return 'KeyError'
print(a8())
"""))
    out.append(block("catch:own-exceptions", """
class Plain(Exception):
    pass
class WithInit(Exception):
    def __init__(self, code, text):
        super().__init__(text)
        self.code = code
        self.text = text
class WithInitNoSuper(Exception):
    def __init__(self, code):
        self.code = code
class WithStr(Exception):
    def __str__(self):
        return 'custom str'
class WithRepr(Exception):
    def __repr__(self):
        return 'custom repr'
class StrArgs(Exception):
    def __str__(self):
        return 'args=' + repr(self.args)
class BadStr(Exception):
    def __str__(self):
        raise RuntimeError('str failed')
class Sub(WithInit):
    pass
class KE(KeyError):
    pass
class SE(StopIteration):
    pass
class OE(OSError):
    pass
for cls, args in ((Plain, ()), (Plain, ('a',)), (Plain, ('a', 1)), (WithInit, (3, 'msg')), (WithInitNoSuper, (7,)), (WithStr, ()),
                  (WithStr, ('x',)), (WithRepr, ('x',)), (StrArgs, (1, 2)), (Sub, (9, 'sub')), (KE, ('k',)), (KE, ()), (SE, (5,)), (OE, ('o',)), (OE, (2, 'strerror'))):
    e = cls(*args)
    print(cls.__name__, args, repr(e), str(e), e.args, getattr(e, 'code', '-'), getattr(e, 'value', '-'), isinstance(e, Exception))
e = BadStr('b')
try:
    str(e)
except RuntimeError as r:
    print('str raised', r)
print(repr(e))
try:
    raise WithInit(5, 'boom')
except WithInit as w:
    print('caught', w.code, w.text, w)
try:
    raise Plain
except Plain as p:
    print(type(p), p.args, repr(p))
try:
    Plain(x=1)
except TypeError as t:
    print('TypeError', t)
try:
    WithInit(1)
except TypeError as t:
    print('TypeError', t)
print(Plain.__name__, Plain.__qualname__, Plain.__module__, Plain.__mro__[1].__name__, Plain.__doc__, Plain('a').__class__ is Plain)
print(Plain('x') == Plain('x'), Plain.__eq__ is object.__eq__, hash(Plain('x')) == hash(Plain('x')))
e = Plain('p')
print(e.__reduce__()[0].__name__, e.__reduce__()[1])
"""))
    return out


# ---- builtin raisers --------------------------------------------------------------------------

BUILTIN_RAISERS = [
    "int('x')", "int('')", "int('1.5')", "int(' 12 ')", "int('1_0')", "int('1__0')", "int('0x10', 16)", "int('10', 1)", "int('10', 37)",
    "int('z', 36)", "int(None)", "int([])", "int(1, 2)", "int('1', '2')", "int(b'12')", "int(b'x')", "int(float('nan'))", "int(float('inf'))",
    "int(float('-inf'))", "float('x')", "float('')", "float(None)", "float([])", "float('1e')", "float('1_0')", "float(b'1.5')",
    "float('nan')", "float(' inf ')", "float(10**400)", "float('1' * 400)", "chr(-1)", "chr(0x110000)", "chr('a')", "chr(1.5)", "chr(None)", "ord('')",
    "ord('ab')", "ord(1)", "ord(b'a')", "ord(b'ab')", "len(5)", "len(None)", "len()", "len([], [])", "abs('x')", "abs(None)", "abs()",
    "round('x')", "round(1.5, 'a')", "round(float('nan'))", "round(float('inf'))", "round(1, 2, 3)", "divmod(1, 0)", "divmod(1.0, 0)", "divmod('a', 1)",
    "pow(0, -1)", "pow(2, 3, 0)", "pow(2, -1, 5)", "pow('a', 2)", "pow(2, 0.5, 3)", "sum(['a', 'b'])", "sum([1, 'a'])", "sum(5)", "sum([[1]], 0)",
    "sum(None)", "min([])", "max([])", "min()", "max(5)", "min(1, 'a')", "max([1], key=5)", "min([], default=3)", "max(1, 2, default=3)", "max([1, 'a'])",
    "sorted([1, 'a'])", "sorted(5)", "sorted([3, 1], key=5)", "sorted([1], cmp=None)", "sorted([1], 2)", "reversed(5)", "reversed({1: 2})", "reversed({1})",
    "next(iter([]))", "next([])", "next(5)", "next(iter([]), 'dflt')", "iter(5)", "iter(None)", "iter(1, 2)", "iter()", "enumerate(5)",
    "enumerate([1], 'a')", "zip(5)", "zip([1], 5)", "list(5)", "list(None)", "list(1, 2)", "tuple(5)", "set(5)", "set([[]])", "set([{}])",
    "frozenset([[]])", "dict(5)", "dict([1])", "dict([(1, 2, 3)])", "dict([(1,)])", "dict(a=1, **5)", "dict({}, {})", "dict(1, 2)",
    "str(1, 2)", "str(b'a', 'nope')", "str(b'\\xff', 'utf-8')", "bytes(-1)", "bytes('a')", "bytes([256])", "bytes([-1])", "bytes(['a'])",
    "bytes('a', 'nope')", "bytes(1.5)", "bytearray(-1)", "bytearray('a')", "bytearray([256])", "range(1.5)", "range('a')", "range(0)[1]", "range(5)[10]",
    "range(1, 2, 0)", "range()", "range(1, 2, 3, 4)", "slice()", "slice(1, 2, 3, 4)", "hash([])", "hash({})", "hash(set())", "hash(([],))",
    "id()", "id(1, 2)", "repr()", "bool(1, 2)", "isinstance(1)", "isinstance(1, 5)", "isinstance(1, (int, 5))", "issubclass(1, int)", "issubclass(int, 5)",
    "callable()", "getattr(1, 'x')", "getattr(1, 5)", "getattr()", "getattr(1, 'x', 'd')", "hasattr(1, 5)", "setattr(1, 'x', 2)", "setattr(object(), 'x', 2)",
    "delattr(1, 'x')", "type(1, 2)", "type()", "vars(1)", "dir(1, 2)", "hex(1.5)", "hex('a')", "oct(1.5)", "bin(1.5)", "bin('a')", "format(1, 'z')",
    "format(1, 5)", "format('a', 'd')", "format(1.5, 'd')", "format(1, 's')", "ascii()", "all(5)", "any(5)", "all([], [])", "map(5, [1])", "list(map(5, [1]))",
    "list(map(len, 5))", "list(filter(5, [1]))", "map()", "map(len)", "open()", "open('/nonexistent_zy_dir/f')", "open('/')", "open('/etc/hostname', 'zz')",
    "open('/etc/hostname', 'rw')", "open('/etc/hostname', 'r', 'x')", "open('/etc/hostname', 'rb', encoding='utf-8')", "open(5.5)", "open(None)",
    "input(1, 2)", "print(sep=1)", "print(end=1)", "print(file=1)", "print(foo=1)", "exec(5)", "eval(5)", "compile('x', 'f', 'zz')", "__import__('nonexistent_zy_mod')",
    "__import__('')", "__import__(5)", "memoryview(5)", "memoryview('a')", "complex('x')", "complex(1, 'a')", "complex('1+')", "complex(1, 2, 3)",
    "object(1)", "object().x", "super()", "super(int, 5)", "property(5).__get__(1)", "staticmethod()", "classmethod()", "NotImplemented()",
    "None()", "None.x", "None[0]", "None + 1", "None < 1", "1 + None", "1 + 'a'", "'a' + 1", "'a' * 'b'", "'a' * 1.5", "[1] + (2,)", "(1,) + [2]",
    "[1] * 'a'", "{} + {}", "{1} + {1}", "{1} | [1]", "{1} - [1]", "1 < 'a'", "'a' < 1", "[1] < (1,)", "{} < {}", "{1} < 1", "None > None",
    "object() < object()", "-'a'", "+None", "~1.5", "~'a'", "-[]", "1 @ 2", "1 << 'a'", "1.5 << 1", "1 << -1", "1 >> -1", "1 << 10**30", "1.5 & 1",
    "1 // 0", "1 % 0", "1 / 0", "1.5 // 0", "1.5 % 0", "1.5 / 0", "0 ** -1", "0.0 ** -1", "(-1) ** 0.5", "10 ** 400 / 10 ** 3", "10 ** 400 * 1.5", "2.0 ** 10000",
    "1e308 * 10", "int(1e308) * 1e308", "math.sqrt(-1)", "math.log(0)", "math.log(-1)", "math.exp(1000)", "math.acos(2)", "math.factorial(-1)",
    "math.factorial(1.5)", "math.isqrt(-1)", "math.sqrt('a')", "math.floor('a')", "math.gcd(1.5, 2)", "math.pow(0, -1)", "math.fmod(1, 0)", "math.atanh(1)",
    "math.log(2, 1)", "math.log(1, 0)", "math.comb(-1, 1)", "math.perm(1, -1)", "math.sin(float('inf'))", "math.ldexp(1, 10000)", "math.cosh(1000)",
    "math.trunc('a')", "math.copysign('a', 1)", "math.hypot('a')", "math.degrees(None)", "math.ceil(float('nan'))", "math.floor(float('inf'))",
]


def raisers():
    out = []
    for i in range(0, len(BUILTIN_RAISERS), 20):
        out += table(f"raisers:{i // 20}", BUILTIN_RAISERS[i:i + 20])
    return out


METHOD_RAISERS = [
    # list
    "[].pop()", "[1].pop(5)", "[1].pop('a')", "[1].pop(1, 2)", "[].remove(1)", "[1].remove()", "[].index(1)", "[1, 2].index(3, 0, 1)", "[1].index()",
    "[1].insert()", "[1].insert('a', 1)", "[1].insert(1)", "[].append()", "[].append(1, 2)", "[].extend()", "[].extend(5)", "[1].extend(None)", "[].sort(5)",
    "[2, 'a'].sort()", "[1].sort(key=5)", "[1].sort(reverse='x')", "[].count()", "[].reverse(1)", "[1, 2][5]", "[1, 2][-5]", "[1, 2]['a']", "[1, 2][1.0]",
    "[1, 2][None]", "[1, 2][::0]", "[1, 2][1:2:0]", "[1, 2][{}]", "[] * -1", "[1] * 10 ** 30", "[1] * 'a'", "[1].copy(1)", "[1].clear(1)",
    "!l = [1]; l[5] = 2", "!l = [1]; l['a'] = 2", "!l = [1]; del l[5]", "!l = [1, 2, 3]; l[::2] = [1]", "!l = [1]; l[::2] = 5", "!l = [1, 2]; del l[::0]",
    "!l = [1]; l += 5", "!l = [1]; l *= 'a'", "!l = [1]; l.x = 1", "!l = [1]; del l.x",
    # dict
    "{}['a']", "{}[1]", "{}[(1, 2)]", "{}[None]", "{}['it\\'s']", "{}[b'a']", "{}[1.5]", "{}[frozenset([1])]", "{}[10 ** 20]", "{1: 2}[[1]]", "{1: 2}[{}]",
    "{}.pop('k')", "{}.pop()", "{}.pop(1, 2, 3)", "{}.popitem()", "{}.get()", "{}.get([])", "{}.get(1, 2, 3)", "{}.setdefault()", "{}.setdefault([])",
    "{}.update(5)", "{}.update([1])", "{}.update([(1, 2, 3)])", "{}.update(1, 2)", "{}.keys(1)", "{}.fromkeys()", "dict.fromkeys(5)", "{[]: 1}", "{{}: 1}",
    "{1: 2}.items()[0]", "{1: 2}.keys()[0]", "{1: 2}.values()[0]", "{}.copy(1)", "!d = {}; del d['k']", "!d = {}; d[[]] = 1", "!d = {}; d |= 5", "{} | 5",
    "{} | []", "!d = {1: 1}\n        for k in d:\n            d[k + 1] = 0", "!d = {1: 1, 2: 2}\n        for k in d:\n            del d[k]",
    # set
    "set().pop()", "set().remove(1)", "{1}.remove(2)", "{1}.remove([])", "{1}.discard([])", "{1}.add([])", "{1}.add()", "{1}.add(1, 2)", "{1}.union(5)",
    "{1}.intersection(5)", "{1}.difference(5)", "{1}.issubset(5)", "{1}.update(5)", "{1}.update([[]])", "{1}[0]", "{1}.copy(1)", "{1} & 5", "{1} | 5",
    "{1} ^ [1]", "{1} <= [1]", "frozenset().add(1)", "frozenset([1]).x", "!s = {1}\n        for x in s:\n            s.add(x + 1)",
    "!s = {1}; s |= 5", "!s = {1}; s -= [1]", "{1}.isdisjoint(5)", "{1}.symmetric_difference(5)",
    # str
    "'a'.index('b')", "'a'.rindex('b')", "'a'.find()", "'a'.find(1)", "'a'.index('b', 5)", "'a'.split(1)", "'a'.split('')", "'a'.rsplit('')", "'a'.split(maxsplit='x')",
    "'a'.join(5)", "'a'.join([1])", "'a'.join([b'a'])", "'a'.join()", "'a'.replace('a')", "'a'.replace(1, 2)", "'a'.replace('a', 2)", "'a'.startswith(1)",
    "'a'.startswith((1,))", "'a'.endswith([])", "'a'.count(1)", "'a'.encode('nope')", "'\\u20ac'.encode('ascii')", "'\\ud800'.encode('utf-8')", "'a'.encode(5)",
    "'a'.encode(errors='nope')", "'\\u20ac'.encode('ascii', 'nope')", "'a'.center()", "'a'.center('x')", "'a'.center(5, 'ab')", "'a'.ljust(5, '')", "'a'.zfill('a')",
    "'a'.strip(1)", "'a'.lstrip([])", "'a'.partition('')", "'a'.partition(1)", "'a'.rpartition('')", "'a'.expandtabs('x')", "'a'.format()", "'{}'.format()",
    "'{0}'.format()", "'{a}'.format()", "'{}'.format(1, 2)", "'{'.format()", "'}'.format()", "'{0.x}'.format(1)", "'{0[0]}'.format(1)", "'{:z}'.format(1)", "'{!z}'.format(1)",
    "'{:{}}'.format(1)", "'{} {1}'.format(1, 2)", "'{0} {}'.format(1, 2)", "'%d' % 'a'", "'%d' % None", "'%s %s' % (1,)", "'%s' % (1, 2)", "'%z' % 1", "'%' % ()",
    "'%(a)s' % {}", "'%(a)s' % 1", "'%s' % {}", "'%c' % -1", "'%c' % 'ab'", "'%c' % 1.5", "'%x' % 1.5", "'%d' % 1.5", "'%i' % '1'", "'%.2d' % 1", "'%*d' % (1,)",
    "'a'[5]", "'a'[-5]", "'a'['x']", "'a'[1.0]", "'a'[::0]", "'a' < 1", "'a'.upper(1)", "'a'.isdigit(1)", "'a'.title(5)", "'a'.maketrans(1)", "'a'.maketrans('ab', 'c')",
    "'a'.maketrans({'ab': 1})", "'a'.translate(5)", "'a'.splitlines('x')", "'a'.casefold(1)", "'a'.removeprefix(1)", "'a'.removesuffix(1)", "'a'.isidentifier(1)",
    "!s = 'a'; s[0] = 'b'", "!s = 'a'; del s[0]", "!s = 'a'; s.x = 1", "'a'.__len__(1)", "str.join(1, [])", "str.upper(1)", "str.upper()",
    # bytes / bytearray
    "b'a'.decode('nope')", "b'\\xff'.decode()", "b'\\xff'.decode('ascii')", "b'\\xff'.decode('utf-8', 'nope')", "b'a'.decode(5)", "b'a'.index(b'b')", "b'a'.index(1.5)",
    "b'a'.index(256)", "b'a'.find('a')", "b'a'.split('a')", "b'a'.split(b'')", "b'a'.join(['a'])", "b'a'.join(5)", "b'a'.replace('a', b'b')", "b'a'.startswith('a')",
    "b'a'.count('a')", "b'a' + 'a'", "'a' + b'a'", "b'a' * 'a'", "b'a'[5]", "b'a'['x']", "b'a'[::0]", "b'a' < 'a'", "b'a' % 1", "b'%d' % 'a'", "b'%s' % 'a'", "b'%s' % 1",
    "b'a'.hex(1)", "b'a'.hex('')", "bytes.fromhex('x')", "bytes.fromhex('abc')", "bytes.fromhex('a b')", "bytes.fromhex(5)", "bytes.fromhex('0g')",
    "b'a'.center(3, b'ab')", "b'a'.zfill('a')", "b'a'.strip('a')", "b'a'.partition('a')", "b'a'.partition(b'')", "b'a'.translate(b'x')", "b'a'.translate(5)",
    "b'a'.rjust(5, 'x')", "int.from_bytes('a', 'big')", "int.from_bytes(b'a', 'x')", "int.from_bytes(b'a')", "(256).to_bytes(1, 'big')", "(-1).to_bytes(1, 'big')",
    "(1).to_bytes(1, 'x')", "(1).to_bytes(-1, 'big')", "(1).to_bytes('a', 'big')", "(1).to_bytes()", "(-1).to_bytes(2, 'big', signed=False)", "(128).to_bytes(1, 'big', signed=True)",
    "!b = bytearray(b'a'); b[5] = 1", "!b = bytearray(b'a'); b[0] = 256", "!b = bytearray(b'a'); b[0] = -1", "!b = bytearray(b'a'); b[0] = 'a'", "!b = bytearray(b'a'); b[0] = b'a'",
    "!b = bytearray(b'a'); b[0:1] = 5", "!b = bytearray(b'a'); b[0:1] = [256]", "!b = bytearray(b'a'); b[::2] = b'ab'", "!b = bytearray(b'a'); del b[5]",
    "!b = bytearray(b'a'); b.append(256)", "!b = bytearray(b'a'); b.append('a')", "!b = bytearray(b'a'); b.extend(5)", "!b = bytearray(b'a'); b.extend([256])",
    "!b = bytearray(b'a'); b.extend('a')", "!b = bytearray(b'a'); b.insert(0, 256)", "!b = bytearray(b'a'); b.remove(5)", "!b = bytearray(b'a'); b.pop(5)", "bytearray().pop()",
    "!b = bytearray(b'a'); b += 'a'", "!b = bytearray(b'a'); b *= 'a'", "!b = b'a'; b[0] = 1", "!b = b'a'; b.x = 1",
    # tuple / range / misc containers
    "()[0]", "(1,)[5]", "(1,)['a']", "(1,).index(2)", "(1,).count()", "(1,) * 'a'", "(1,) + 1", "(1,) < 1", "!t = (1,); t[0] = 2", "!t = (1,); del t[0]", "!t = (1,); t.x = 1",
    "range(3).index(5)", "range(3).count()", "range(3)[::0]", "range(3)['a']", "range(3).x", "!r = range(3); r.start = 1",
    "!x = 5; x.y = 1", "!x = 5; x()", "!x = 'a'; x()", "!x = [1]; x()", "!x = None; x()", "!x = 5; x[0]", "!x = 5; x[0] = 1", "!x = 5; del x[0]", "!x = 5\n        for _ in x:\n            pass",
    "!a, b = 1", "!a, b = (1, 2, 3)", "!a, b = (1,)", "!a, b = 'abc'", "!a, b, c = 'ab'", "!a, *b = []", "!a, *b, c = [1]", "!(a, b), c = (1, 2), 3", "!a, b = {1: 2}",
    "!a, b = None", "!a, b = 5", "![a, b] = iter([1])", "!*a, = 5", "!for a, b in [1, 2]: pass", "!for a, b in [(1, 2, 3)]: pass",
]


def methods():
    out = []
    for i in range(0, len(METHOD_RAISERS), 20):
        out += table(f"methods:{i // 20}", METHOD_RAISERS[i:i + 20])
    return out


# ---- exact messages and attributes ------------------------------------------------------------

def messages():
    out = []
    out.append(block("messages:keyerror", """
for k in ('a', 1, 1.5, (1, 'a'), None, b'x', 'it\\'s', "q\\"q", '', 'a\\nb', frozenset([1]), 10 ** 20, True, ('x',), ()):
    try:
        {}[k]
    except KeyError as e:
        print(repr(k), repr(str(e)), repr(e), e.args)
try:
    raise KeyError
except KeyError as e:
    print(repr(str(e)), repr(e), e.args)
try:
    raise KeyError('a', 'b')
except KeyError as e:
    print(repr(str(e)), repr(e), e.args)
try:
    {}.pop('zz')
except KeyError as e:
    print(repr(str(e)), e.args)
try:
    {1}.remove(5)
except KeyError as e:
    print(repr(str(e)), e.args)
try:
    set().pop()
except KeyError as e:
    print(repr(str(e)), e.args)
try:
    {}.popitem()
except KeyError as e:
    print(repr(str(e)), e.args)
class D(dict):
    def __missing__(self, key):
        raise KeyError('missing ' + str(key))
try:
    D()['q']
except KeyError as e:
    print(repr(e))
"""))
    out.append(block("messages:attributeerror", """
class C:
    pass
c = C()
for obj, name in ((c, 'x'), (C, 'y'), (1, 'z'), ('s', 'upper2'), ([], 'foo'), (None, 'bar'), (sys, 'nothing'), (len, 'q'), ({}, 'w'), (1.5, 'real2'), (True, 'u'), ((), 'v'), (b'a', 'dd'), (range(2), 'ee'), (object(), '__dict__')):
    try:
        getattr(obj, name)
    except AttributeError as e:
        print(type(obj).__name__, name, repr(str(e)), e.name == name, e.obj is obj, e.args)
try:
    c.missing
except AttributeError as e:
    print(repr(e), e.name, e.obj is c)
try:
    C.nope
except AttributeError as e:
    print(repr(e), e.name, e.obj is C)
try:
    del c.zip
except AttributeError as e:
    print(repr(e), e.name)
try:
    del C.zip
except AttributeError as e:
    print(repr(e), e.name)
try:
    c.__slots__
except AttributeError as e:
    print(repr(e))
class S:
    __slots__ = ('a',)
s = S()
try:
    s.a
except AttributeError as e:
    print(repr(e), e.name)
try:
    s.b = 1
except AttributeError as e:
    print(repr(e), e.name)
class G:
    def __getattr__(self, n):
        raise AttributeError('custom ' + n)
try:
    G().foo
except AttributeError as e:
    print(repr(e), e.name, e.obj)
print(getattr(G(), 'x', 'dflt'), hasattr(G(), 'x'))
class P:
    @property
    def p(self):
        raise AttributeError('inside property')
try:
    P().p
except AttributeError as e:
    print(repr(e))
class RO:
    @property
    def p(self):
        return 1
try:
    RO().p = 3
except AttributeError as e:
    print(repr(e))
try:
    del RO().p
except AttributeError as e:
    print(repr(e))
try:
    (1).real = 3
except AttributeError as e:
    print(repr(e))
try:
    'a'.x = 3
except AttributeError as e:
    print(repr(e))
try:
    None.x = 3
except AttributeError as e:
    print(repr(e))
try:
    [].append.x = 1
except AttributeError as e:
    print(repr(e))
try:
    len.x = 1
except AttributeError as e:
    print(repr(e))
e = AttributeError('m', name='n', obj=5)
print(e.name, e.obj, e.args)
e = AttributeError('m')
print(e.name, e.obj)
"""))
    out.append(block("messages:nameerror", """
def n1():
    try:
        undefined_name_zy
    except NameError as e:
        return repr(e), e.name, e.args
def n2():
    try:
        print(local_later)
        local_later = 1
    except UnboundLocalError as e:
        return repr(e), e.name, isinstance(e, NameError)
def n3():
    try:
        del never_bound
    except NameError as e:
        return repr(e), type(e).__name__
def n4():
    x = 1
    del x
    try:
        x
    except NameError as e:
        return repr(e), type(e).__name__
def n5():
    def inner():
        return outer_later
    try:
        inner()
    except NameError as e:
        outer_later = 1
        return repr(e), type(e).__name__
def n6():
    def inner():
        return captured
    try:
        inner()
    except NameError as e:
        return repr(e), type(e).__name__
    captured = 1
def n7():
    try:
        nonlocal_free_zy + 1
    except NameError as e:
        return repr(e)
def n8():
    for i in range(0):
        pass
    try:
        return i
    except UnboundLocalError as e:
        return repr(e)
def n9():
    try:
        import_missing_zy.x
    except NameError as e:
        return repr(e)
    return 'no'
def n10():
    class K:
        y = undefined_in_class_zy
    return K
def n11():
    try:
        return n10()
    except NameError as e:
        return repr(e), e.name
def n12():
    with open('/etc/hostname') as f:
        pass
    try:
        f.read()
    except ValueError as e:
        return repr(e)
print(n1(), n2(), n3(), n4(), n5(), n6(), n7(), n8(), n9(), n11(), n12(), sep='\\n')
try:
    global_undefined_zy
except NameError as e:
    print(repr(e), e.name)
try:
    del global_undefined_zy
except NameError as e:
    print(repr(e))
"""))
    out.append(block("messages:oserror", """
def probe(label, f):
    try:
        f()
        print(label, 'OK')
    except OSError as e:
        print(label, type(e).__name__, e.errno, errno.errorcode.get(e.errno), repr(e.strerror), repr(e.filename), repr(e.filename2), repr(str(e)), repr(e), e.args)
    except Exception as e:
        print(label, 'other', type(e).__name__, repr(str(e)))
probe('open-missing', lambda: open('/nonexistent_zy_dir/f'))
probe('open-dir', lambda: open('/'))
probe('open-write-proc', lambda: open('/proc/version', 'w'))
probe('listdir-missing', lambda: os.listdir('/nonexistent_zy_dir'))
probe('listdir-file', lambda: os.listdir('/etc/hostname'))
probe('mkdir-exists', lambda: os.mkdir('/tmp'))
probe('mkdir-proc', lambda: os.mkdir('/proc/zy'))
probe('rmdir-missing', lambda: os.rmdir('/nonexistent_zy_dir'))
probe('rmdir-file', lambda: os.rmdir('/etc/hostname'))
probe('remove-missing', lambda: os.remove('/nonexistent_zy_dir/x'))
probe('remove-dir', lambda: os.remove('/tmp'))
probe('stat-missing', lambda: os.stat('/nonexistent_zy_dir'))
probe('chdir-missing', lambda: os.chdir('/nonexistent_zy_dir'))
probe('chdir-file', lambda: os.chdir('/etc/hostname'))
probe('rename-missing', lambda: os.rename('/nonexistent_zy_a', '/nonexistent_zy_b'))
probe('readlink-file', lambda: os.readlink('/etc/hostname'))
probe('scandir-missing', lambda: os.scandir('/nonexistent_zy_dir'))
probe('os.open-missing', lambda: os.open('/nonexistent_zy', os.O_RDONLY))
probe('read-badfd', lambda: os.read(999, 1))
probe('close-badfd', lambda: os.close(999))
probe('write-badfd', lambda: os.write(999, b'a'))
probe('fstat-badfd', lambda: os.fstat(999))
probe('utime-missing', lambda: os.utime('/nonexistent_zy', None))
probe('chmod-missing', lambda: os.chmod('/nonexistent_zy', 0))
probe('getsize-missing', lambda: os.path.getsize('/nonexistent_zy'))
probe('symlink-exists', lambda: os.symlink('/a', '/tmp'))
probe('link-missing', lambda: os.link('/nonexistent_zy_a', '/tmp/zy_exc_link'))
e = OSError(2, 'No such file or directory', 'f.txt')
print(type(e).__name__, e.errno, e.strerror, e.filename, repr(e), str(e), e.args)
e = OSError(13, 'denied')
print(type(e).__name__, e.errno, e.strerror, e.filename, repr(e), str(e), e.args)
e = OSError('plain')
print(type(e).__name__, e.errno, e.strerror, e.filename, repr(e), str(e), e.args)
e = OSError()
print(type(e).__name__, e.errno, repr(e), str(e), e.args)
e = OSError(1, 2, 3, 4, 5)
print(type(e).__name__, e.errno, e.strerror, e.filename, e.filename2, repr(e), str(e), e.args)
e = OSError(errno.ENOENT, 'x')
print(type(e).__name__, type(OSError(errno.EACCES, 'x')).__name__, type(OSError(errno.EEXIST, 'x')).__name__, type(OSError(errno.EISDIR, 'x')).__name__,
      type(OSError(errno.ENOTDIR, 'x')).__name__, type(OSError(errno.EPIPE, 'x')).__name__, type(OSError(errno.ECONNREFUSED, 'x')).__name__,
      type(OSError(errno.ETIMEDOUT, 'x')).__name__, type(OSError(errno.EINTR, 'x')).__name__, type(OSError(errno.EAGAIN, 'x')).__name__,
      type(OSError(errno.ESRCH, 'x')).__name__, type(OSError(errno.ECHILD, 'x')).__name__, type(OSError(errno.EPERM, 'x')).__name__,
      type(OSError(errno.ECONNRESET, 'x')).__name__, type(OSError(errno.ECONNABORTED, 'x')).__name__, type(OSError(errno.EINVAL, 'x')).__name__,
      type(OSError(99999, 'x')).__name__, type(OSError(-1, 'x')).__name__)
print(type(FileNotFoundError(2, 'a')).__name__, FileNotFoundError(2, 'a').errno, FileNotFoundError('x').errno, repr(FileNotFoundError('x')), FileNotFoundError.__mro__[1].__name__)
print(IOError is OSError, EnvironmentError is OSError, OSError.__mro__[1].__name__, BlockingIOError(11, 'x').characters_written if hasattr(BlockingIOError(11, 'x'), 'characters_written') else '-')
print(errno.ENOENT, errno.EACCES, errno.EEXIST, errno.EINVAL, errno.errorcode[2], os.strerror(2), os.strerror(13), os.strerror(99999))
try:
    open('/nonexistent_zy_dir/f')
except FileNotFoundError as e:
    print('FNF', e.errno == errno.ENOENT, isinstance(e, OSError))
try:
    open('/nonexistent_zy_dir/f')
except (PermissionError, OSError) as e:
    print('tuple', type(e).__name__)
try:
    open('/nonexistent_zy_dir/f')
except IOError as e:
    print('IOError alias', type(e).__name__)
try:
    os.mkdir('/tmp')
except FileExistsError as e:
    print('FEE', e.errno)
try:
    os.listdir('/etc/hostname')
except NotADirectoryError as e:
    print('NADE', e.errno)
try:
    open('/')
except IsADirectoryError as e:
    print('IADE', e.errno)
"""))
    out.append(block("messages:stopiteration-systemexit", """
e = StopIteration(5)
print(e.value, e.args, repr(e), str(e))
e = StopIteration()
print(e.value, e.args, repr(e))
e = StopIteration(1, 2)
print(e.value, e.args)
try:
    next(iter([]))
except StopIteration as s:
    print(repr(s), s.value, s.args)
def g():
    yield 1
    return 'ret'
it = g()
next(it)
try:
    next(it)
except StopIteration as s:
    print(repr(s), s.value)
e = SystemExit()
print(e.code, e.args, repr(e))
e = SystemExit(3)
print(e.code, e.args)
e = SystemExit('bye', 2)
print(e.code, e.args)
try:
    sys.exit('msg')
except SystemExit as s:
    print(repr(s), s.code)
try:
    sys.exit()
except SystemExit as s:
    print(repr(s), s.code)
try:
    sys.exit(7)
except SystemExit as s:
    print(repr(s), s.code)
try:
    exit()
except SystemExit as s:
    print(repr(s), s.code)
try:
    raise SystemExit
except BaseException as s:
    print(type(s).__name__, isinstance(s, Exception))
try:
    try:
        sys.exit(1)
    except Exception:
        print('no: SystemExit is not an Exception')
except SystemExit:
    print('SystemExit escaped except Exception')
e = UnicodeDecodeError('utf-8', b'ab\\xffcd', 2, 3, 'invalid start byte')
print(e.encoding, e.object, e.start, e.end, e.reason, str(e), repr(e), e.args)
e = UnicodeEncodeError('ascii', 'a\\u20acb', 1, 2, 'ordinal not in range(128)')
print(e.encoding, e.object, e.start, e.end, e.reason, str(e), repr(e))
e = UnicodeTranslateError('a\\u20acb', 1, 2, 'cannot translate')
print(e.object, e.start, e.end, e.reason, str(e), repr(e))
try:
    b'\\xff'.decode('utf-8')
except UnicodeDecodeError as u:
    print(str(u), u.start, u.end, u.reason, u.encoding, u.object, isinstance(u, UnicodeError), isinstance(u, ValueError))
try:
    '\\u20ac'.encode('ascii')
except UnicodeEncodeError as u:
    print(str(u), u.start, u.end, u.reason, u.encoding, u.object)
try:
    b'ab\\xe2\\x82'.decode('utf-8')
except UnicodeDecodeError as u:
    print(str(u), u.start, u.end, u.reason)
try:
    b'\\x80abc'.decode('ascii')
except UnicodeDecodeError as u:
    print(str(u), u.start, u.end, u.reason)
ie = ImportError('msg', name='nm', path='pp')
print(ie.name, ie.path, ie.msg, ie.args, repr(ie), str(ie))
try:
    import nonexistent_zy_module
except ImportError as i:
    print(type(i).__name__, repr(str(i)), i.name, i.path, i.args, isinstance(i, ModuleNotFoundError))
try:
    from os import nonexistent_zy_name
except ImportError as i:
    print(type(i).__name__, repr(str(i)), i.name)
try:
    import os.nonexistent_zy_sub
except ImportError as i:
    print(type(i).__name__, repr(str(i)), i.name)
"""))
    out.append(block("messages:syntaxerror-runtime", """
for src in ('1 +', 'x = (', 'def f(:', 'if 1 print(1)', '1 = 2', 'return 5', 'import', 'f(a=1, 2)', 'lambda: (yield)'):
    try:
        compile(src, 'src', 'exec')
        print(repr(src), 'compiled')
    except SyntaxError as e:
        print(repr(src), type(e).__name__, e.lineno, e.msg)
def rec():
    return rec()
try:
    rec()
except RecursionError as e:
    print(type(e).__name__, str(e), isinstance(e, RuntimeError))
try:
    raise RecursionError
except RuntimeError as e:
    print('caught as RuntimeError', repr(e))
try:
    assert False
except AssertionError as e:
    print(repr(e), e.args, str(e) == '')
try:
    assert 1 == 2, 'math is broken'
except AssertionError as e:
    print(repr(e), e.args)
try:
    assert 0, ('tuple', 'msg')
except AssertionError as e:
    print(repr(e), e.args)
try:
    assert [], [1, 2]
except AssertionError as e:
    print(repr(e), e.args)
try:
    assert None, ValueError('inner')
except AssertionError as e:
    print(repr(e), e.args, type(e.args[0]).__name__)
def side():
    print('message evaluated')
    return 'msg'
assert True, side()
try:
    assert False, side()
except AssertionError as e:
    print(e)
try:
    assert (1, 'always true')
    print('tuple assert passes')
except AssertionError:
    print('no')
try:
    assert False, 5
except AssertionError as e:
    print(repr(e), e.args, str(e))
"""))
    return out


# ---- exception groups -------------------------------------------------------------------------

def groups():
    out = []
    out.append(block("groups:basic", """
eg = ExceptionGroup('top', [ValueError('a'), TypeError('b'), KeyError('c')])
print(repr(eg), str(eg), eg.message, eg.exceptions, eg.args)
print(type(eg).__name__, isinstance(eg, Exception), isinstance(eg, BaseExceptionGroup), ExceptionGroup.__mro__[1].__name__)
m, r = eg.split(ValueError)
print(repr(m), repr(r))
m, r = eg.split((ValueError, KeyError))
print(repr(m), repr(r))
m, r = eg.split(OSError)
print(repr(m), repr(r))
print(repr(eg.subgroup(TypeError)), repr(eg.subgroup(OSError)))
print(repr(eg.subgroup(lambda e: isinstance(e, KeyError))) if False else '-')
nested = ExceptionGroup('outer', [ValueError(1), ExceptionGroup('inner', [TypeError(2), KeyError(3)])])
m, r = nested.split(TypeError)
print(repr(m), repr(r))
print(repr(nested.subgroup(KeyError)))
b = BaseExceptionGroup('b', [KeyboardInterrupt(), ValueError()])
print(type(b).__name__, repr(b))
b2 = BaseExceptionGroup('b', [ValueError(), TypeError()])
print(type(b2).__name__)
for args in ((), ('m',), ('m', []), ('m', ()), ('m', 5), (5, [ValueError()]), ('m', [5]), ('m', [KeyboardInterrupt()]), ('m', [ValueError()], 3)):
    try:
        e = ExceptionGroup(*args)
        print(args, 'OK', repr(e))
    except Exception as x:
        print(args, 'EXC', type(x).__name__, x)
try:
    raise eg
except ExceptionGroup as g:
    print('caught group', len(g.exceptions))
try:
    raise eg
except Exception as g:
    print('caught as Exception', type(g).__name__)
class MyEG(ExceptionGroup):
    pass
m = MyEG('mine', [ValueError('a'), TypeError('b')])
s, r = m.split(ValueError)
print(type(s).__name__, repr(s), type(r).__name__, repr(r))
d = eg.derive([ValueError('d')])
print(type(d).__name__, repr(d))
"""))
    out.append(block("groups:except-star", """
def e1():
    try:
        raise ExceptionGroup('g', [ValueError('a'), TypeError('b'), KeyError('c')])
    except* ValueError as e:
        print('V', repr(e))
    except* TypeError as e:
        print('T', repr(e))
    except* KeyError as e:
        print('K', repr(e))
    print('e1 done')
def e2():
    try:
        raise ExceptionGroup('g', [ValueError('a'), TypeError('b')])
    except* ValueError as e:
        print('V', repr(e))
def e3():
    try:
        raise ValueError('bare')
    except* ValueError as e:
        print('wrapped', repr(e), type(e).__name__)
def e4():
    try:
        raise ExceptionGroup('g', [ValueError('a'), TypeError('b')])
    except* (ValueError, TypeError) as e:
        print('both', repr(e))
def e5():
    try:
        raise ExceptionGroup('g', [ValueError('a'), ExceptionGroup('h', [ValueError('b'), KeyError('c')])])
    except* ValueError as e:
        print('V', repr(e))
    except* KeyError as e:
        print('K', repr(e))
def e6():
    try:
        raise ExceptionGroup('g', [ValueError('a')])
    except* ValueError as e:
        raise TypeError('from handler')
def e7():
    try:
        raise ExceptionGroup('g', [ValueError('a'), KeyError('b')])
    except* ValueError as e:
        raise
def e8():
    try:
        raise ExceptionGroup('g', [ValueError('a')])
    except* ValueError:
        pass
    else:
        print('else not run')
    finally:
        print('finally')
def e9():
    try:
        pass
    except* ValueError:
        print('no')
    else:
        print('else run')
    finally:
        print('finally9')
def e10():
    try:
        raise ExceptionGroup('g', [OSError(2, 'x'), FileNotFoundError(2, 'y')])
    except* FileNotFoundError as e:
        print('FNF', repr(e))
    except* OSError as e:
        print('OS', repr(e))
def e11():
    try:
        try:
            raise ExceptionGroup('g', [ValueError('a'), TypeError('b')])
        except* ValueError as e:
            print('inner V', e.exceptions)
    except ExceptionGroup as rest:
        print('rest', repr(rest), [type(x).__name__ for x in rest.exceptions])
for f in (e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, e11):
    print('--', f.__name__)
    try:
        f()
    except BaseException as x:
        print('escaped', type(x).__name__, repr(x), repr(x.__context__) if x.__context__ is not None else None)
"""))
    out.append(block("groups:except-star-loops", """
def l1():
    out = []
    for i in range(3):
        try:
            raise ExceptionGroup('g', [ValueError(i)])
        except* ValueError as e:
            out.append(e.exceptions[0].args[0])
    return out
print(l1())
"""))
    return out


# ---- with, generators, __del__ ----------------------------------------------------------------

def withs():
    out = []
    out.append(block("with:exit-suppress", """
class Ctx:
    def __init__(self, name, suppress=False, fail_exit=False, fail_enter=False):
        self.name, self.suppress, self.fail_exit, self.fail_enter = name, suppress, fail_exit, fail_enter
    def __enter__(self):
        print('enter', self.name)
        if self.fail_enter:
            raise RuntimeError('enter ' + self.name)
        return self.name
    def __exit__(self, t, v, tb):
        print('exit', self.name, t.__name__ if t else None, repr(v), tb is not None if t else None)
        if self.fail_exit:
            raise KeyError('exit ' + self.name)
        return self.suppress
def w1():
    with Ctx('a', suppress=True) as x:
        print('body', x)
        raise ValueError('suppressed')
    return 'after w1'
def w2():
    with Ctx('a') as x:
        raise ValueError('not suppressed')
def w3():
    with Ctx('a'), Ctx('b', suppress=True):
        raise ValueError('inner suppresses')
    return 'after w3'
def w4():
    with Ctx('a', suppress=True), Ctx('b'):
        raise ValueError('outer suppresses')
    return 'after w4'
def w5():
    with Ctx('a', fail_exit=True):
        raise ValueError('replaced by exit error')
def w6():
    with Ctx('a', fail_enter=True):
        print('never')
def w7():
    with Ctx('a'), Ctx('b', fail_enter=True):
        print('never')
def w8():
    for i in range(3):
        with Ctx(str(i), suppress=True):
            if i == 1:
                continue
            if i == 2:
                break
            print('body', i)
    return 'loop done'
def w9():
    with Ctx('a'):
        return 'returned from with'
def w10():
    with Ctx('a', suppress=True):
        return 'return suppressed? no'
def w11():
    with Ctx('a', suppress=True):
        pass
    return 'clean'
def w12():
    with Ctx('a', suppress=True):
        raise KeyboardInterrupt
    return 'after interrupt'
def w13():
    try:
        with Ctx('a', fail_exit=True):
            pass
    except KeyError as e:
        return repr(e), e.__context__
def w14():
    try:
        with Ctx('a', fail_exit=True):
            raise ValueError('body')
    except KeyError as e:
        return repr(e), repr(e.__context__)
for f in (w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11, w12, w13, w14):
    print('--', f.__name__)
    try:
        print('result', f())
    except BaseException as x:
        print('escaped', type(x).__name__, repr(x), repr(x.__context__))
"""))
    out.append(block("with:odd-managers", """
class NoExit:
    def __enter__(self):
        return self
class NoEnter:
    def __exit__(self, *a):
        return False
class Truthy:
    def __enter__(self):
        return self
    def __exit__(self, *a):
        return 'yes'
class Falsy:
    def __enter__(self):
        return self
    def __exit__(self, *a):
        return 0
class NoneRet:
    def __enter__(self):
        return self
    def __exit__(self, *a):
        pass
for cls in (NoExit, NoEnter, 5, None, 'str', Truthy, Falsy, NoneRet):
    obj = cls() if isinstance(cls, type) else cls
    try:
        with obj:
            raise ValueError('in body')
        print(cls, 'suppressed')
    except BaseException as e:
        print(type(e).__name__, str(e))
class Counter:
    def __enter__(self):
        return self
    def __exit__(self, t, v, tb):
        print('exit sees', t, v)
with Counter():
    pass
with Counter() as c, Counter() as d:
    print(c is d)
import contextlib
with contextlib.suppress(KeyError, ValueError):
    raise ValueError('suppressed by contextlib')
print('after suppress')
try:
    with contextlib.suppress(KeyError):
        raise ValueError('not suppressed')
except ValueError as e:
    print('escaped', e)
@contextlib.contextmanager
def cm(kind):
    print('cm enter')
    try:
        yield kind
    except ValueError as e:
        print('cm caught', e)
    finally:
        print('cm finally')
with cm('x') as v:
    print('body', v)
with cm('x'):
    raise ValueError('swallowed by generator')
try:
    with cm('x'):
        raise KeyError('passes through')
except KeyError as e:
    print('escaped', repr(e))
@contextlib.contextmanager
def cm2():
    yield 1
    yield 2
try:
    with cm2():
        pass
except RuntimeError as e:
    print('RuntimeError', e)
@contextlib.contextmanager
def cm3():
    if False:
        yield
try:
    with cm3():
        pass
except RuntimeError as e:
    print('RuntimeError', e)
with contextlib.ExitStack() as st:
    st.callback(print, 'cb1')
    st.callback(print, 'cb2')
    print('in stack')
"""))
    return out


def generators():
    out = []
    out.append(block("gen:throw-close", """
def g():
    try:
        x = yield 1
        print('got', x)
        yield 2
    except ValueError as e:
        print('caught in gen', e)
        yield 'recovered'
    finally:
        print('gen finally')
it = g()
print(next(it))
print(it.throw(ValueError('boom')))
try:
    next(it)
except StopIteration:
    print('stopped')
it = g()
try:
    it.throw(KeyError('before start'))
except KeyError as e:
    print('KeyError', e)
try:
    next(it)
except StopIteration:
    print('exhausted after throw')
it = g()
next(it)
try:
    it.throw(KeyError('uncaught'))
except KeyError as e:
    print('propagated', repr(e))
def g2():
    try:
        yield 1
    finally:
        print('g2 finally')
it = g2()
next(it)
print(it.close())
print(it.close())
try:
    next(it)
except StopIteration:
    print('closed gen is exhausted')
it = g2()
print(it.close())
def g3():
    try:
        yield 1
    except GeneratorExit:
        print('GeneratorExit seen')
        raise
it = g3()
next(it)
it.close()
def g4():
    try:
        yield 1
    except GeneratorExit:
        yield 'ignored'
it = g4()
next(it)
try:
    it.close()
except RuntimeError as e:
    print('RuntimeError', e)
def g5():
    try:
        yield 1
    except GeneratorExit:
        return 'ret'
it = g5()
next(it)
print(it.close())
def g6():
    yield 1
    raise ValueError('from gen')
it = g6()
next(it)
try:
    next(it)
except ValueError as e:
    print('ValueError', e)
try:
    next(it)
except StopIteration:
    print('exhausted after exception')
it = g()
next(it)
try:
    it.throw(ValueError, ValueError('twice'))
except Exception as e:
    print(type(e).__name__, e)
it = g()
next(it)
print(it.throw(ValueError))
it = g()
next(it)
try:
    it.throw(5)
except TypeError as e:
    print('TypeError', e)
def g7():
    yield 1
it = g7()
try:
    it.send(5)
except TypeError as e:
    print('TypeError', e)
it = g7()
print(it.send(None))
def g8():
    it2 = iter([1])
    yield next(it2)
    yield next(it2)
it = g8()
print(next(it))
try:
    next(it)
except RuntimeError as e:
    print('RuntimeError', e, repr(e.__cause__))
def g9():
    yield 1
    raise StopIteration('explicit')
it = g9()
next(it)
try:
    next(it)
except RuntimeError as e:
    print('RuntimeError', e, repr(e.__cause__))
def g10():
    yield 1
    raise StopIteration
it = g10()
print(list(__import__('itertools').islice(it, 1)))
try:
    list(it)
except RuntimeError as e:
    print('RuntimeError', e)
def g11():
    yield from g12()
def g12():
    yield 1
    raise StopIteration(3)
try:
    list(g11())
except RuntimeError as e:
    print('RuntimeError', e)
"""))
    out.append(block("gen:running-states", """
def g():
    me = yield
    try:
        next(me)
    except ValueError as e:
        print('ValueError', e)
    yield 'ok'
it = g()
next(it)
print(it.send(it))
import types
def h():
    yield 1
it = h()
print(it.gi_running, it.gi_frame is not None)
next(it)
for _ in it:
    pass
print(it.gi_frame)
def inner():
    try:
        yield 1
        yield 2
    finally:
        print('inner finally')
def outer():
    try:
        yield from inner()
    finally:
        print('outer finally')
it = outer()
next(it)
it.close()
it = outer()
next(it)
try:
    it.throw(KeyError('thrown through yield from'))
except KeyError as e:
    print('KeyError', e)
def delegating():
    r = yield from sub()
    print('sub returned', r)
def sub():
    try:
        yield 1
    except ValueError:
        return 'handled in sub'
it = delegating()
next(it)
try:
    it.throw(ValueError)
except StopIteration:
    print('done')
def gen_exc():
    try:
        raise ValueError('a')
    except ValueError:
        yield 1
        print('after yield', sys.exc_info()[0].__name__)
    print('out', sys.exc_info()[0])
it = gen_exc()
next(it)
print('outside', sys.exc_info()[0])
try:
    next(it)
except StopIteration:
    pass
"""))
    out.append(block("gen:del-and-iter", """
class Bad:
    def __del__(self):
        raise ValueError('in del')
b = Bad()
del b
print('survived __del__ exception')
class Log:
    def __init__(self, n):
        self.n = n
    def __del__(self):
        print('del', self.n)
def f():
    x = Log('local')
    return 'f result'
print(f())
l = Log('listed')
l = None
print('after rebinding')
class Iter:
    def __init__(self):
        self.i = 0
    def __iter__(self):
        return self
    def __next__(self):
        self.i += 1
        if self.i > 2:
            raise StopIteration
        return self.i
print(list(Iter()))
class BadIter:
    def __iter__(self):
        return self
    def __next__(self):
        raise ValueError('bad next')
try:
    list(BadIter())
except ValueError as e:
    print('ValueError', e)
class NoNext:
    def __iter__(self):
        return 5
try:
    iter(NoNext())
except TypeError as e:
    print('TypeError', e)
class OldStyle:
    def __getitem__(self, i):
        if i > 2:
            raise IndexError
        return i * 10
print(list(OldStyle()), 20 in OldStyle(), list(reversed([1, 2])))
try:
    reversed(OldStyle())
except TypeError as e:
    print('TypeError', e)
class Raiser:
    def __getitem__(self, i):
        raise KeyError(i)
try:
    list(Raiser())
except KeyError as e:
    print('KeyError propagated', e)
class LenRaises:
    def __len__(self):
        raise RuntimeError('len')
try:
    bool(LenRaises())
except RuntimeError as e:
    print('RuntimeError', e)
class EqRaises:
    def __eq__(self, other):
        raise RuntimeError('eq')
    __hash__ = object.__hash__
try:
    EqRaises() in [1]
except RuntimeError as e:
    print('RuntimeError', e)
try:
    {EqRaises(): 1}[EqRaises()]
except (RuntimeError, KeyError) as e:
    print(type(e).__name__, e)
class HashRaises:
    def __hash__(self):
        raise RuntimeError('hash')
try:
    {HashRaises(): 1}
except RuntimeError as e:
    print('RuntimeError', e)
class StrRaises:
    def __str__(self):
        raise RuntimeError('str')
try:
    print(StrRaises())
except RuntimeError as e:
    print('RuntimeError', e)
try:
    '%s' % StrRaises()
except RuntimeError as e:
    print('RuntimeError', e)
try:
    '{}'.format(StrRaises())
except RuntimeError as e:
    print('RuntimeError', e)
try:
    f'{StrRaises()}'
except RuntimeError as e:
    print('RuntimeError', e)
print(repr(StrRaises())[:14])
"""))
    return out


# ---- misc -------------------------------------------------------------------------------------

def misc():
    out = []
    out.append(block("misc:base-exceptions", """
for cls in (BaseException, Exception, ValueError, KeyError, OSError, SystemExit, StopIteration, KeyboardInterrupt, GeneratorExit):
    e = cls('a', 'b')
    print(cls.__name__, repr(e), str(e), e.args, e.__class__.__name__, cls.__doc__ is not None)
    e = cls()
    print(cls.__name__, repr(e), repr(str(e)), e.args)
    e = cls(None)
    print(cls.__name__, repr(e), repr(str(e)), e.args)
    e = cls((1, 2))
    print(cls.__name__, repr(e), repr(str(e)), e.args)
    e = cls([1], {2: 3})
    print(cls.__name__, repr(e), repr(str(e)), e.args)
    e = cls(b'x')
    print(cls.__name__, repr(e), repr(str(e)), e.args)
    e = cls('multi\\nline')
    print(cls.__name__, repr(e), repr(str(e)))
    e = cls("it's")
    print(cls.__name__, repr(e))
    e = cls('it\\'s "x"')
    print(cls.__name__, repr(e))
try:
    BaseException(a=1)
except TypeError as e:
    print('TypeError', e)
try:
    ValueError(x=1)
except TypeError as e:
    print('TypeError', e)
e = ValueError('a')
e.args = (1, 2)
print(repr(e), str(e))
e.args = []
print(repr(e), e.args)
try:
    e.args = 5
except TypeError as t:
    print('TypeError', t)
print(ValueError('a').with_traceback(None).args, ValueError.__new__(ValueError).args)
print(repr(ValueError.__new__(ValueError, 1, 2)))
print(ValueError.__init__(ValueError('x'), 5))
v = ValueError('x')
ValueError.__init__(v, 'changed', 2)
print(v.args)
class X(Exception):
    def __new__(cls, *a):
        print('new', a)
        return super().__new__(cls, *a)
    def __init__(self, *a):
        print('init', a)
        super().__init__(*a)
x = X(1, 2)
print(x.args)
"""))
    out.append(block("misc:raise-forms", """
def f1():
    raise ValueError
def f2():
    raise ValueError()
def f3():
    raise ValueError('x')
def f4():
    raise ValueError('x', 'y')
def f5():
    raise ValueError(ValueError('inner'))
def f6():
    e = ValueError('prebuilt')
    raise e
def f7():
    raise type('Dyn', (Exception,), {})('dyn')
def f8():
    cls = KeyError
    raise cls('k')
def f9():
    raise (ValueError if True else KeyError)('cond')
def f10():
    raise None
def f11():
    raise 'a string'
def f12():
    raise ValueError, 'py2'
""".replace("def f12():\n    raise ValueError, 'py2'\n", "") + """
def f13():
    raise object()
def f14():
    raise ValueError('x') from None
def f15():
    class NotExc:
        pass
    raise NotExc()
def f16():
    class NotExc2:
        pass
    raise ValueError('x') from NotExc2()
def f17():
    raise KeyboardInterrupt
def f18():
    raise StopIteration
def f19():
    raise GeneratorExit
def f20():
    raise Exception
def f21():
    raise BaseException
for f in (f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f13, f14, f15, f16, f17, f18, f19, f20, f21):
    try:
        f()
    except BaseException as e:
        print(f.__name__, type(e).__name__, repr(e), e.args, repr(str(e)))
"""))
    out.append(block("misc:exception-in-expressions", """
def boom(m):
    raise ValueError(m)
def order():
    log = []
    def a(): log.append('a'); return 1
    def b(): log.append('b'); raise ValueError('b')
    def c(): log.append('c'); return 3
    try:
        a() + b() + c()
    except ValueError:
        pass
    try:
        [a(), b(), c()]
    except ValueError:
        pass
    try:
        {a(): b(), c(): c()}
    except ValueError:
        pass
    try:
        f = lambda x, y: x
        f(a(), b())
    except ValueError:
        pass
    try:
        a() if b() else c()
    except ValueError:
        pass
    try:
        x = a() or b()
        y = 0 and b()
        z = 1 and b()
    except ValueError:
        log.append('and')
    return log
print(order())
def partial():
    l = [1, 2, 3]
    try:
        l[0], l[5] = 10, 20
    except IndexError as e:
        print('IndexError', e, l)
    d = {}
    try:
        d['a'] = 1
        d['b'] = boom('x')
    except ValueError:
        print(d)
    s = [3, 1, 2]
    try:
        s.sort(key=lambda v: boom('key') if v == 1 else v)
    except ValueError:
        print('sorted partially', sorted(s) == [1, 2, 3])
    l = [1, 2]
    try:
        l.extend(x if x < 3 else boom('ext') for x in (1, 2, 3, 4))
    except ValueError:
        print(l)
    t = []
    try:
        for i in range(5):
            t.append(i)
            if i == 2:
                boom('loop')
    except ValueError:
        print(t, i)
    a = [0]
    try:
        a[0] += boom('aug')
    except ValueError:
        print(a)
    try:
        a = [1, 2]
        a[0], a[1] = a[1], boom('swap')
    except ValueError:
        print(a)
    n = 0
    try:
        n += 1 / 0
    except ZeroDivisionError:
        print(n)
    r = 'unset'
    try:
        r = 1 // 0
    except ZeroDivisionError:
        pass
    print(r)
partial()
def comp():
    try:
        print([1 / x for x in (1, 0, 2)])
    except ZeroDivisionError as e:
        print('ZeroDivisionError', e)
    try:
        print({k: 1 // v for k, v in ((1, 1), (2, 0))})
    except ZeroDivisionError as e:
        print('ZeroDivisionError', e)
    try:
        print(sum(1 / x for x in (1, 0)))
    except ZeroDivisionError as e:
        print('ZeroDivisionError', e)
    try:
        print(list(map(lambda v: 10 // v, [5, 0])))
    except ZeroDivisionError as e:
        print('ZeroDivisionError', e)
    try:
        print(max([1, 'a']))
    except TypeError as e:
        print('TypeError', e)
    try:
        print(all(1 / x for x in (1, 0)))
    except ZeroDivisionError as e:
        print('ZeroDivisionError', e)
    print(any(x > 0 or boom('lazy') for x in (1, 2)))
comp()
"""))
    out.append(block("misc:recursion-and-memory", """
def depth(n):
    return depth(n + 1)
try:
    depth(0)
except RecursionError as e:
    print('RecursionError', type(e).__mro__[1].__name__)
print(sys.getrecursionlimit() > 100)
try:
    [0] * (10 ** 20)
except (MemoryError, OverflowError) as e:
    print(type(e).__name__)
try:
    'a' * (10 ** 20)
except (MemoryError, OverflowError) as e:
    print(type(e).__name__)
try:
    bytearray(10 ** 20)
except (MemoryError, OverflowError) as e:
    print(type(e).__name__)
try:
    range(10 ** 30)[10 ** 25]
    print(len(range(10 ** 30)))
except OverflowError as e:
    print('OverflowError', e)
try:
    len(range(10 ** 30))
except OverflowError as e:
    print('OverflowError', e)
try:
    float(10 ** 400)
except OverflowError as e:
    print('OverflowError', e)
try:
    int(float('inf'))
except OverflowError as e:
    print('OverflowError', e)
try:
    math.exp(1000)
except OverflowError as e:
    print('OverflowError', e)
try:
    1.5 ** 10000
except OverflowError as e:
    print('OverflowError', e)
try:
    (-2) ** 0.5 ** 1000 + 10.0 ** 400
except OverflowError as e:
    print('OverflowError', e)
try:
    round(float('inf'))
except OverflowError as e:
    print('OverflowError', e)
try:
    '%c' % 10 ** 20
except OverflowError as e:
    print('OverflowError', e)
try:
    chr(10 ** 20)
except OverflowError as e:
    print('OverflowError', e)
try:
    [1][10 ** 20]
except IndexError as e:
    print('IndexError', e)
try:
    'a'[10 ** 20]
except IndexError as e:
    print('IndexError', e)
try:
    [1].insert(10 ** 20, 1)
    print('insert ok')
except OverflowError as e:
    print('OverflowError', e)
print([1, 2, 3][10 ** 20:], 'abc'[-10 ** 20:2])
"""))
    return out


def programs():
    return [(name, fn()) for name, fn in (("flow", flow), ("chain", chain), ("catch", catch), ("raisers", raisers), ("methods", methods),
                                          ("messages", messages), ("groups", groups), ("with", withs), ("generators", generators), ("misc", misc))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zy", default=os.path.join(ac.ROOT, "zig-out", "bin", "zy"))
    ap.add_argument("--out")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--each", action="store_true", help="every scenario as a program of its own (slow; names the scenario that differs)")
    ap.add_argument("--rows", type=int, default=3, help="rows of a builtin table per scenario (1 names the exact row)")
    a = ap.parse_args()
    ROW_SIZE[0] = a.rows
    progs = [p for p in programs() if a.only in p[0]]
    if a.each:
        progs = [(re.sub(r"\W", "_", label), [(label, code)]) for _, blocks in progs for label, code in blocks]
    if a.list:
        for n, b in progs:
            print(n, len(b))
        return
    out = a.out or tempfile.mkdtemp(prefix="exceptions_")
    bad = ac.check_programs(progs, a.zy, out)
    print(f"programs in {out}; {bad} with differences")


if __name__ == "__main__":
    main()
