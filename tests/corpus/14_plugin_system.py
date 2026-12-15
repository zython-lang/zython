"""A plugin and event system: plugins register themselves through
__init_subclass__, typed settings are descriptors with validation, hooks are
decorators with arguments and priorities, middleware is a chain of context
managers, a generator-based scheduler runs cooperative tasks, and a
functools-based cache tracks hits.
"""
import contextlib
import functools
import time
from collections import defaultdict


class SettingError(ValueError):
    pass


class Setting:
    """A validated attribute stored on the instance."""

    def __init__(self, kind, default, *, minimum=None, choices=None):
        self.kind = kind
        self.default = default
        self.minimum = minimum
        self.choices = choices

    def __set_name__(self, owner, name):
        self.name = name
        owner._settings = getattr(owner, "_settings", ()) + (name,)

    def __get__(self, obj, owner=None):
        if obj is None:
            return self
        return obj.__dict__.get(self.name, self.default)

    def __set__(self, obj, value):
        if not isinstance(value, self.kind):
            raise SettingError(f"{self.name} must be {self.kind.__name__}, not {type(value).__name__}")
        if self.minimum is not None and value < self.minimum:
            raise SettingError(f"{self.name} must be at least {self.minimum}")
        if self.choices is not None and value not in self.choices:
            raise SettingError(f"{self.name} must be one of {', '.join(map(str, self.choices))}")
        obj.__dict__[self.name] = value


class Registry:
    plugins = {}
    hooks = defaultdict(list)

    @classmethod
    def emit(cls, event, payload):
        results = []
        for priority, name, fn in sorted(cls.hooks[event], key=lambda h: (-h[0], h[1])):
            result = fn(payload)
            if result is not None:
                results.append((name, result))
        return results


def hook(event, priority=0):
    def decorate(fn):
        fn._hook = (event, priority)
        return fn
    return decorate


class Plugin:
    enabled = Setting(bool, True)

    def __init_subclass__(cls, name=None, **kwargs):
        super().__init_subclass__(**kwargs)
        cls.plugin_name = name or cls.__name__.lower()
        Registry.plugins[cls.plugin_name] = cls

    def __init__(self, **settings):
        for k, v in settings.items():
            if k not in type(self)._settings and k != "enabled":
                raise SettingError(f"unknown setting {k!r} for {self.plugin_name}")
            setattr(self, k, v)
        for attr in dir(self):
            fn = getattr(self, attr)
            info = getattr(fn, "_hook", None)
            if info and self.enabled:
                Registry.hooks[info[0]].append((info[1], self.plugin_name, fn))

    def describe(self):
        cfg = ", ".join(f"{s}={getattr(self, s)!r}" for s in type(self)._settings)
        return f"{self.plugin_name}({cfg})"


class Uppercase(Plugin, name="upper"):
    min_length = Setting(int, 3, minimum=1)

    @hook("message", priority=10)
    def shout(self, msg):
        if len(msg) >= self.min_length:
            return msg.upper()


class Censor(Plugin):
    words = Setting(tuple, ("darn",))
    mode = Setting(str, "stars", choices=("stars", "drop"))

    @hook("message", priority=20)
    def clean(self, msg):
        for w in self.words:
            if w in msg:
                return msg.replace(w, "*" * len(w) if self.mode == "stars" else "")

    @hook("stats")
    def report(self, data):
        return len(self.words)


class Counter(Plugin):
    @hook("message")
    def count(self, msg):
        return len(msg.split())

    @hook("stats", priority=5)
    def report(self, data):
        return sum(data.values())


@contextlib.contextmanager
def timing(log, name):
    start = time.perf_counter()
    log.append(f"enter {name}")
    try:
        yield
    except KeyError as e:
        log.append(f"{name} swallowed KeyError {e}")
    finally:
        took = time.perf_counter() - start
        log.append(f"exit {name} ({'ok' if took >= 0 else 'clock?'})")


class Transaction:
    def __init__(self, store, log):
        self.store = store
        self.log = log

    def __enter__(self):
        self.snapshot = dict(self.store)
        self.log.append("begin")
        return self

    def __exit__(self, exc_type, exc, tb):
        if exc_type is not None:
            self.store.clear()
            self.store.update(self.snapshot)
            self.log.append(f"rollback ({exc_type.__name__}: {exc})")
            return exc_type is ValueError
        self.log.append("commit")
        return False


def scheduler(tasks):
    ready = list(tasks)
    trace = []
    while ready:
        name, gen = ready.pop(0)
        try:
            value = next(gen)
            trace.append(f"{name}:{value}")
            ready.append((name, gen))
        except StopIteration as stop:
            trace.append(f"{name} done -> {stop.value}")
    return trace


def countdown(n):
    while n:
        yield n
        n -= 1
    return "liftoff"


def fib_gen(limit):
    a, b = 0, 1
    total = 0
    while a < limit:
        yield a
        total += a
        a, b = b, a + b
    return total


@functools.lru_cache(maxsize=32)
def slow_square(n):
    return n * n


def main():
    plugins = [Uppercase(min_length=5), Censor(words=("darn", "heck"), mode="stars"), Counter()]
    for p in plugins:
        print("loaded", p.describe())
    for bad in ({"min_length": 0}, {"min_length": "3"}, {"colour": 1}):
        try:
            Uppercase(**bad)
        except SettingError as e:
            print("rejected:", e)
    try:
        Censor(mode="loud")
    except SettingError as e:
        print("rejected:", e)
    print("plugins:", sorted(Registry.plugins))
    for msg in ["hi", "well darn it", "what the heck is this darn thing"]:
        print(repr(msg), "->", Registry.emit("message", msg))
    print("stats:", Registry.emit("stats", {"a": 2, "b": 3}))

    log = []
    store = {"x": 1}
    with timing(log, "outer"):
        with Transaction(store, log):
            store["x"] = 2
        with Transaction(store, log):
            store["y"] = 3
            raise ValueError("bad y")
        with timing(log, "inner"):
            {}["missing"]
        log.append(f"store {sorted(store.items())}")
    try:
        with Transaction(store, log):
            store["z"] = 0
            raise RuntimeError("fatal")
    except RuntimeError as e:
        log.append(f"propagated {e}")
    with contextlib.suppress(ZeroDivisionError):
        log.append(str(1 / 0))
    for line in log:
        print(" ", line)

    print(scheduler([("count", countdown(3)), ("fib", fib_gen(10)), ("empty", iter(()))]))
    print([slow_square(n % 7) for n in range(20)], slow_square.cache_info())
    with contextlib.ExitStack() as stack:
        names = [stack.enter_context(contextlib.nullcontext(f"res{k}")) for k in range(3)]
        stack.callback(print, "exit stack closed with", names)


if __name__ == "__main__":
    main()
