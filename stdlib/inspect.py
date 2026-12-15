"""inspect: get information about live objects (a minimal part).

A stand-in until CPython's own `inspect.py` compiles: it needs `ast`,
`dis`, `tokenize` and `importlib.machinery`, and through them the C modules
`_tokenize`, `_imp` and `_opcode`. When those exist, this file is replaced
by the original. Each function here is copied from CPython 3.14.7 `Lib/`
unchanged; what is not here is not available yet (reading it is an
AttributeError).
"""

import sys

# The code flags (CPython builds them from `dis.COMPILER_FLAG_NAMES`, which
# needs `dis`; the values are those of CPython 3.14).
CO_OPTIMIZED = 1
CO_NEWLOCALS = 2
CO_VARARGS = 4
CO_VARKEYWORDS = 8
CO_NESTED = 16
CO_GENERATOR = 32
CO_NOFREE = 64
CO_COROUTINE = 128
CO_ITERABLE_COROUTINE = 256
CO_ASYNC_GENERATOR = 512
CO_HAS_DOCSTRING = 67108864
CO_METHOD = 134217728


def unwrap(func, *, stop=None):
    """Get the object wrapped by *func*.

   Follows the chain of :attr:`__wrapped__` attributes returning the last
   object in the chain.

   *stop* is an optional callback accepting an object in the wrapper chain
   as its sole argument that allows the unwrapping to be terminated early if
   the callback returns a true value. If the callback never returns a true
   value, the last object in the chain is returned as usual. For example,
   :func:`signature` uses this to stop unwrapping if any object in the
   chain has a ``__signature__`` attribute defined.

   :exc:`ValueError` is raised if a cycle is encountered.

    """
    f = func  # remember the original func for error reporting
    # Memoise by id to tolerate non-hashable objects, but store objects to
    # ensure they aren't destroyed, which would allow their IDs to be reused.
    memo = {id(f): f}
    recursion_limit = sys.getrecursionlimit()
    while not isinstance(func, type) and hasattr(func, '__wrapped__'):
        if stop is not None and stop(func):
            break
        func = func.__wrapped__
        id_func = id(func)
        if (id_func in memo) or (len(memo) >= recursion_limit):
            raise ValueError('wrapper loop when unwrapping {!r}'.format(f))
        memo[id_func] = func
    return func


def cleandoc(doc):
    """Clean up indentation from docstrings.

    Any whitespace that can be uniformly removed from the second line
    onwards is removed."""
    lines = doc.expandtabs().split('\n')

    # Find minimum indentation of any non-blank lines after first line.
    margin = sys.maxsize
    for line in lines[1:]:
        content = len(line.lstrip(' '))
        if content:
            indent = len(line) - content
            margin = min(margin, indent)
    # Remove indentation.
    if lines:
        lines[0] = lines[0].lstrip(' ')
    if margin < sys.maxsize:
        for i in range(1, len(lines)):
            lines[i] = lines[i][margin:]
    # Remove any trailing or leading blank lines.
    while lines and not lines[-1]:
        lines.pop()
    while lines and not lines[0]:
        lines.pop(0)
    return '\n'.join(lines)


def isclass(obj):
    """Return true if the object is a class."""
    return isinstance(obj, type)


def isfunction(obj):
    """Return true if the object is a user-defined function."""
    return type(obj).__name__ == "function"


def ismethod(obj):
    """Return true if the object is a bound method."""
    return type(obj).__name__ == "method"


def isbuiltin(obj):
    """Return true if the object is a built-in function or method."""
    return type(obj).__name__ == "builtin_function_or_method"


def isroutine(obj):
    """Return true if the object is any kind of function or method."""
    return isfunction(obj) or ismethod(obj) or isbuiltin(obj)


def isgenerator(obj):
    """Return true if the object is a generator."""
    return type(obj).__name__ == "generator"


GEN_CREATED = 'GEN_CREATED'
GEN_RUNNING = 'GEN_RUNNING'
GEN_SUSPENDED = 'GEN_SUSPENDED'
GEN_CLOSED = 'GEN_CLOSED'


def getgeneratorstate(generator):
    """Get current state of a generator-iterator."""
    if generator.gi_running:
        return GEN_RUNNING
    if generator.gi_suspended:
        return GEN_SUSPENDED
    if generator.gi_frame is None:
        return GEN_CLOSED
    return GEN_CREATED


def ismodule(obj):
    """Return true if the object is a module."""
    return type(obj).__name__ == "module"


def _has_code_flag(obj, flag):
    if ismethod(obj):
        obj = getattr(obj, "__func__", obj)
    if not isfunction(obj):
        return False
    code = getattr(obj, "__code__", None)
    if code is None:
        return False
    return bool(getattr(code, "co_flags", 0) & flag)


def isgeneratorfunction(obj):
    """Return true if the object is a user-defined generator function."""
    return _has_code_flag(obj, CO_GENERATOR)


def iscoroutinefunction(obj):
    """Return true if the object is a coroutine function."""
    return _has_code_flag(obj, CO_COROUTINE)


def isasyncgenfunction(obj):
    """Return true if the object is an asynchronous generator function."""
    return _has_code_flag(obj, CO_ASYNC_GENERATOR)


def getmembers(obj, predicate=None):
    """Return all members of an object as (name, value) pairs sorted by name."""
    results = []
    for key in sorted(dir(obj)):
        try:
            value = getattr(obj, key)
        except AttributeError:
            continue
        if predicate is None or predicate(value):
            results.append((key, value))
    return results


class _empty:
    """Marker object for Signature.empty and Parameter.empty."""


class Parameter:
    POSITIONAL_ONLY = 0
    POSITIONAL_OR_KEYWORD = 1
    VAR_POSITIONAL = 2
    KEYWORD_ONLY = 3
    VAR_KEYWORD = 4
    empty = _empty

    def __init__(self, name, kind, *, default=_empty, annotation=_empty):
        self.name = name
        self.kind = kind
        self.default = default
        self.annotation = annotation

    def __repr__(self):
        return f'<Parameter "{self}">'

    def __str__(self):
        prefix = ""
        if self.kind == Parameter.VAR_POSITIONAL:
            prefix = "*"
        elif self.kind == Parameter.VAR_KEYWORD:
            prefix = "**"
        out = prefix + self.name
        if self.default is not _empty:
            out += "=" + repr(self.default)
        return out


class Signature:
    empty = _empty

    def __init__(self, parameters=None, *, return_annotation=_empty):
        self.parameters = {}
        if parameters is not None:
            for p in parameters:
                self.parameters[p.name] = p
        self.return_annotation = return_annotation

    def __str__(self):
        parts = []
        pos_only = False
        kw_only = False
        for p in self.parameters.values():
            if p.kind == Parameter.POSITIONAL_ONLY:
                pos_only = True
            elif pos_only:
                parts.append("/")
                pos_only = False
            if p.kind == Parameter.KEYWORD_ONLY and not kw_only:
                parts.append("*")
                kw_only = True
            if p.kind == Parameter.VAR_POSITIONAL:
                kw_only = True
            parts.append(str(p))
        if pos_only:
            parts.append("/")
        return "(" + ", ".join(parts) + ")"

    def __repr__(self):
        return f"<Signature {self}>"


def signature(obj, *, follow_wrapped=True):
    """Get a signature object for the passed callable."""
    if follow_wrapped:
        obj = unwrap(obj)
    if ismethod(obj):
        func = getattr(obj, "__func__", obj)
        skip_self = True
    else:
        func = obj
        skip_self = False
    code = getattr(func, "__code__", None)
    if code is None:
        raise ValueError(f"no signature found for builtin or unsupported object {obj!r}")
    varnames = code.co_varnames
    posonly = code.co_posonlyargcount
    argcount = code.co_argcount
    kwonly = code.co_kwonlyargcount
    flags = getattr(code, "co_flags", 0)
    defaults = getattr(func, "__defaults__", None) or ()
    kwdefaults = getattr(func, "__kwdefaults__", None) or {}
    ann = getattr(func, "__annotations__", None) or {}

    params = []
    pos_default_start = argcount - len(defaults)
    for i in range(argcount):
        name = varnames[i]
        kind = Parameter.POSITIONAL_ONLY if i < posonly else Parameter.POSITIONAL_OR_KEYWORD
        dflt = defaults[i - pos_default_start] if i >= pos_default_start else _empty
        p_ann = ann[name] if name in ann else _empty
        params.append(Parameter(name, kind, default=dflt, annotation=p_ann))

    idx = argcount
    kw_names = []
    for _ in range(kwonly):
        kw_names.append(varnames[idx])
        idx += 1

    if flags & CO_VARARGS:
        name = varnames[idx]
        idx += 1
        p_ann = ann[name] if name in ann else _empty
        params.append(Parameter(name, Parameter.VAR_POSITIONAL, annotation=p_ann))

    for name in kw_names:
        dflt = kwdefaults[name] if name in kwdefaults else _empty
        p_ann = ann[name] if name in ann else _empty
        params.append(Parameter(name, Parameter.KEYWORD_ONLY, default=dflt, annotation=p_ann))

    if flags & CO_VARKEYWORDS:
        name = varnames[idx]
        p_ann = ann[name] if name in ann else _empty
        params.append(Parameter(name, Parameter.VAR_KEYWORD, annotation=p_ann))

    if skip_self and params:
        params = params[1:]
    ret_ann = ann["return"] if "return" in ann else _empty
    return Signature(params, return_annotation=ret_ann)
