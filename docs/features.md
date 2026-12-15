# Python feature matrix

What of Python each compiler accepts, feature by feature. The Zython column
describes this release and is checked by the test suites, which run every
program under both Zython and CPython and compare the output. The Codon column
describes Codon 0.20.3 as its own documentation and source code present it
(*Differences with Python*, the roadmap and the standard library); where
Codon's documentation says nothing about a feature, the cell says so.

**Yes** means the feature behaves as in CPython. **Partial** says what part. Where a part is
still to come, the cell says what is planned.

## Syntax and statements

| Feature | Zython | Codon |
|---|---|---|
| `if` / `while` / `for` with `else`, `break`, `continue` | Yes | Yes |
| `match` (literal, capture, sequence, mapping with `**rest`, class patterns with `__match_args__`, guards, `|`) | Yes | Partial: class (constructor) patterns are on its roadmap |
| Walrus `:=` | Yes | Yes |
| f-strings, including `{x=}`, nested formats and `!r`/`!s` | Yes | Yes |
| `%` formatting and `str.format` with every presentation type | Yes | Yes |
| `global` / `nonlocal` | Yes | Yes |
| `del` of names, items, slices and attributes | Yes | Yes |
| `assert` | Yes | Yes |
| `with` (several managers, `as` targets) | Yes | Yes |
| `type X = ...` aliases and `def f[T]` / `class C[T]` generics (PEP 695) | Yes; `__type_params__` of an alias is planned | Not documented |
| Star unpacking (`a, *b = xs`, `[*xs, *ys]`, `{**a, **b}`) | Yes | Yes |

## Functions

| Feature | Zython | Codon |
|---|---|---|
| Default, keyword, `*args`, `**kwargs` | Yes | Yes |
| Positional-only `/` and keyword-only `*` parameters | Yes | No: on its roadmap |
| Closures and `lambda`, late binding as in CPython | Yes | Yes |
| Functions (and builtins such as `len` or `int`) as values | Yes | Yes |
| Decorators, `functools.wraps`, `lru_cache`, `cache`, `partial` | Yes; decorators that return a `lambda`, and `wraps` wrappers that mix named parameters with `*args`, are planned | Partial: no `lru_cache` |
| Generators, `yield from`, `send`, `close`, `yield` inside `try` and `with` | Yes | Yes |
| Generator methods and `__iter__` written with `yield` | Yes | Yes |
| Recursion | Yes | Yes |

## Data types

| Feature | Zython | Codon |
|---|---|---|
| `int` of arbitrary precision | Yes | No: 64-bit (`Int[N]` for fixed wider widths) |
| `float`, `complex` and `cmath` | Yes | Yes |
| `str` with full Unicode | Yes | Yes (since 0.20) |
| `bytes`, `bytearray`, `memoryview` | Yes | Partial: no `memoryview` |
| `list`, `dict` (ordered), `set`, `frozenset` | Yes | Partial: no `frozenset` |
| `tuple` built from a sequence of unknown length | Yes | No: tuple lengths are fixed at compile time |
| Collections that mix types (`[1, "a", None]`) | Yes | No |
| `slice` objects, `slice.indices` | Yes | Yes |
| `range`, `enumerate`, `zip`, `map`, `filter`, `reversed`, `sorted` | Yes | Yes |
| `None` and `Optional` values | Yes | Yes |

## Classes

| Feature | Zython | Codon |
|---|---|---|
| Classes, single and multiple inheritance, `super()` | Yes | Yes |
| `@property`, `@staticmethod`, `@classmethod` | Yes | Yes |
| Operator overloading and the comparison, container and numeric dunders (`__add__`, `__radd__`, `__iadd__`, `__matmul__`, `__getitem__` with slices, `__setitem__`, `__delitem__`, `__len__`, `__iter__`, `__reversed__`, `__contains__`, `__bool__`, `__hash__`, `__format__`, `__bytes__`...) | Yes | Yes |
| `__new__` | Yes | Yes |
| `__getattr__`, `__setattr__`, `object.__setattr__`, `super().__setattr__` | Yes | Yes |
| `__slots__` | Yes | No: on its roadmap |
| `__dict__`, `vars()`, `setattr`/`getattr` with names computed at run time | Yes | Partial: `__dict__` is on its roadmap |
| `__init_subclass__` | Yes | Not documented |
| `__class_getitem__` | Yes | Not documented |
| `@dataclass` (with `frozen`, `order`, `field`, `__post_init__`), `namedtuple`, `Enum` | Yes | Partial |
| Abstract base classes (`abc.ABC`, `@abstractmethod`) | Yes | Yes |
| Metaclasses with their own `__new__` | Not supported: class decorators and `__init_subclass__` cover the same uses | No |
| Adding a method to a class at run time (`C.f = ...`), `type(name, bases, dict)` | Yes | No |
| Replacing `__class__` at run time | Not supported | No |

## Exceptions

| Feature | Zython | Codon |
|---|---|---|
| `try` / `except` / `else` / `finally`, `raise ... from` | Yes | Yes |
| User exception classes and hierarchies | Yes | Yes |
| Exceptions as values (`e = ValueError("x")`, stored, raised later) | Yes | Yes |
| `ExceptionGroup` and `except*` | Yes; `BaseExceptionGroup` is planned | Not documented |
| Tracebacks in CPython's format | Yes for uncaught exceptions; the frames of chained (`raise ... from`) tracebacks are planned | Not documented |

## Dynamic features

| Feature | Zython | Codon |
|---|---|---|
| `eval` and `exec` | Yes, over the program's names; reading a name that `exec` assigned for the first time is planned | No |
| `isinstance`, `issubclass`, `type()`, `callable`, `hasattr` | Yes; `type(C)` of a class (giving `type`) and catching the `TypeError` of `isinstance(3, 4)` are planned | Yes |
| `globals()` / `locals()` | Yes (a snapshot); reading `x` after `globals()["x"] = ...` is planned | Not documented |

## Concurrency

| Feature | Zython | Codon |
|---|---|---|
| `threading` with CPython's semantics (a GIL), plus GIL-free parallel threads for code that only computes | Yes; `threading.local` is planned | Partial: threads without a GIL; locking is up to the program |
| `multiprocessing` (`Process`, `Pool`, `Queue`, `Pipe`) | Yes | No: on its roadmap |
| `async`/`await`, `asyncio` | Yes | Yes |
| `async for`, `async with`, asynchronous generators and comprehensions | Yes | Not documented |
| Explicit parallel loops (`@par`, with `num_threads`, `schedule`, `chunk_size` and reductions) | Yes, plus automatic parallelism (threads and arrays) | Yes |
| GPU | Automatic for array expressions, and hand-written kernels (`@gpu.kernel`: threads and blocks, shared memory, barriers, atomics), on CUDA, ROCm, Metal and Vulkan, or on the CPU cores when there is no GPU | Explicit kernels (`@gpu.kernel`), NVIDIA |

## Modules and interoperability

| Feature | Zython | Codon |
|---|---|---|
| Your own modules and packages, relative imports | Yes | Yes |
| Standard library | See [stdlib.md](stdlib.md) | Partial (its own list) |
| CPython C extension modules (`.so` / `.pyd`) | Yes, loaded natively | Through its CPython bridge |
| Calling any installed CPython module | Not supported: pure-Python modules are compiled with the program | Yes (`from python import`) |
| Calling C functions | Yes (`extern:` declarations, `zy bindgen`) | Yes |
| Compiling a function from inside CPython (a JIT decorator) | No | Yes (`@codon.jit`) |

## Platforms and tools

| Feature | Zython | Codon |
|---|---|---|
| Linux, macOS | Yes | Yes |
| Windows | Yes | No: on its roadmap |
| WebAssembly (browser) | Yes | No |
| Cross-compiling to another system | Yes | Not documented |
| Single self-contained executable | Yes | Partial: depends on its runtime library |
| Desktop interfaces in HTML and CSS | Yes ([lumo](lumo.md)) | No |
| Native window, 2D graphics, font, UI, audio, codecs and terminal (`curses`) libraries | Yes (`zython.*`, `curses`) | No |
| Language server (`zy lsp`) and debug adapter (`zy dap`) | Yes | No |
| Jupyter kernel | No | Yes |
| License | MIT | Apache 2.0 |
