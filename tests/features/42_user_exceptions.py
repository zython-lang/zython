# user exception classes and hierarchies
class AppError(Exception):
    code = 1
    def __init__(self, msg, extra=None):
        super().__init__(msg)
        self.extra = extra
class DbError(AppError):
    code = 2
class NetError(AppError):
    code = 3
class Timeout(NetError, TimeoutError):
    pass
for cls in (AppError, DbError, NetError, Timeout):
    try:
        raise cls("boom", extra=cls.__name__)
    except DbError as e:
        print("db", e, e.code)
    except NetError as e:
        print("net", e, e.code, e.extra, isinstance(e, OSError))
    except AppError as e:
        print("app", e, e.args)
print(Timeout.__mro__[1].__name__, issubclass(Timeout, Exception))
class Plain(Exception):
    pass
try:
    raise Plain
except Exception as e:
    print(repr(e), str(e) == "")
class Custom(Exception):
    def __str__(self): return "custom!"
print(Custom("x"), repr(Custom("x")))
try:
    raise Custom("q")
except Exception as e:
    print(e)

# A class derived from OSError: errno, strerror, filename and its text, as
# OSError's (`socket.gaierror(-2, "...")`).
class Gai(OSError):
    pass
g = Gai(-2, "Name or service not known")
print(g, g.errno, g.strerror, g.args)
try:
    raise Gai(2, "missing", "f.txt")
except OSError as e:
    print(e, e.errno, e.filename, type(e).__name__)
print(OSError(5, "io"), Gai("just text"), Gai("just text").errno)
