# Zython language specification

This document specifies the language Zython compiles and how it relates to
Python. It describes release 0.1.0. Each statement here was checked against the
compiler and its test suites; where a behaviour is covered in more detail by
another page, this one links to it instead of repeating it.

## 1. Definition

**Zython is Python 3.14 plus a small set of extensions.** A program that is
valid Python 3.14 and that the compiler can type is a valid Zython program and
has to give the same output, the same exit status and the same exceptions as
under CPython 3.14. This is the governing rule of the project, and the test
suites enforce it: each test program is run under both implementations and the
results are compared.

The extensions add things Python has no syntax or library for: machine-width
integers, direct memory access, compile-time parameters, parallel loops, GPU
kernels, calls to C, and a layer for programs that run without an operating
system. They are designed so that, wherever possible, the file is still valid
Python (section 7).

What Zython does not do is run arbitrary Python: it is a compiler, not an
interpreter, so a program is analysed as a whole when it is built (section 3).
The places where behaviour or accepted programs differ from CPython are listed
in section 8, and nothing else is meant to differ: any other difference is a
bug (see [Compatibility with CPython](compatibility.md)).

### Source files and tools

A program is one or more `.py` or `.zy` files. A `.zy` file is Python source
with the extensions available; `zy` looks for `main.zy` (then `src/main.zy`,
then any `*.zy` file) when it is given no file. `zy build` compiles, `zy run`
compiles and runs, `zy check` only type-checks. A `build.zy` next to the
program holds project settings (section 9).

## 2. Lexical structure, syntax and statements

The lexical structure and the grammar are those of Python 3.14. Every statement
and expression form that the compiler can type is accepted, including:

- `if`/`while`/`for` with `else`, `break`, `continue`; `match` with literal,
  capture, sequence, mapping (with `**rest`), class (`__match_args__`) and `|`
  patterns, and guards;
- the walrus operator; f-strings (with `{x=}`, nested format specs and
  `!r`/`!s`); `%` formatting and `str.format` with every presentation
  type; `global` and `nonlocal`; `del` of names, items, slices and attributes;
  `assert`; `with` with several managers; star-unpacking in assignments,
  displays and calls;
- `type X = ...` aliases and generic functions and classes (`def f[T]`,
  `class C[T]`, PEP 695). Types are inferred, so a type alias only names a type
  for annotations;
- `try`/`except`/`else`/`finally`, `raise ... from`, `ExceptionGroup` and
  `except*`;
- `async def`, `await`, `async for`, `async with`, asynchronous generators and
  comprehensions.

The feature-by-feature list is in [features.md](features.md).

### Functions

Default, keyword-only, positional-only, `*args` and `**kwargs` parameters;
closures with late binding; `lambda`; functions and builtins as values;
decorators (`functools.wraps`, `lru_cache`, `cache`, `partial`); generators
(`yield from`, `send`, `close`, `yield` inside `try` and `with`) are as in
Python.

### Classes

Single and multiple inheritance, `super()`, `@property`, `@staticmethod`,
`@classmethod`, `__slots__`, `__new__`, `__init_subclass__`,
`__class_getitem__`, the operator, comparison, container, numeric, context and
iteration dunders, `__getattr__`/`__setattr__`, `__dict__`, `vars()`,
`getattr`/`setattr` with computed names, `@dataclass` (with `frozen`, `order`,
`field` and `__post_init__`), `namedtuple`, `NamedTuple`, `Enum`, and abstract
base classes behave as in Python. Methods can be added to a class at run time
(`C.f = ...`) and `type(name, bases, dict)` creates a class.

### Dynamic features

`eval` and `exec` run over the names of the program (section 8.3); `isinstance`,
`issubclass`, `type()`, `callable`, `hasattr`, `globals()` and `locals()` exist.

## 3. Types

### 3.1 Inferred static typing

Zython infers a type for every name and specialises each function for the
argument types it is called with. No annotation is ever required; annotations
are honoured when present (`def f(x: int) -> int`).

- A name that holds different types at different points, and a collection that
  mixes types (`[1, "a", None]`), has a **dynamic type** and behaves as in
  Python at the cost of the speed a fixed type has.
- An undefined name, an operation between types that cannot work (`1 + "a"`) or
  a call with the wrong number of arguments is a **compile-time error**, with
  file, line and column, instead of an exception when the line runs.
- Mixed `int` and `float` literals in one list store floats: `[1, 2.5]` is
  `[1.0, 2.5]`. A conditional expression or `and`/`or` keeps the type of each
  branch.

### 3.2 Built-in types

`int` (arbitrary precision, with a 64-bit fast path that promotes
automatically), `float`, `complex`, `bool`, `str` (full Unicode), `bytes`,
`bytearray`, `memoryview`, `list`, `tuple` (including one built from a sequence
of unknown length), `dict` (ordered), `set`, `frozenset`, `range`, `slice`,
`None`. They have the methods and the exceptions of CPython.

### 3.3 Fixed-width integers (extension)

`i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64` are integers of the
machine, and so is any width up to 255 bits: `i128`, `u24`, `u3`, `Int[N]` and
`UInt[N]`. They can be imported by name from `zython.lowlevel` (`from zython.lowlevel
import i128, u200, Int, wrap`) and are also usable without an import. The import
is what makes the same file run under CPython (the reference module in
`tests/pyref` defines every name).

- **Arithmetic is Python's.** With `x: u8 = 250`, `x + 10` is `260`; the result
  of an operation is an ordinary `int`.
- **Storing checks the range.** `y: u8 = x + 10` raises `OverflowError`
  (catchable with `except`).
- **`wrap(T, v)`** keeps the low bits instead, as a C cast does:
  `wrap(u8, 260)` is `4`, `wrap(i8, 200)` is `-56`.

`f32` and `f64` are the machine floats (`float` is `f64`).

### 3.4 Pointers, vectors and compile-time parameters (extension)

`zython.lowlevel` provides `Ptr[T]` (typed pointers with indexing, arithmetic,
`.free()`, `Ptr[T].at(address)`, `Ptr[T].stack(N)` and `addr(x)`), `sizeof`,
`prefetch`, `asm`, `Vec[T, N]` (SIMD vectors with lane-wise operators,
`load_bytes`/`store_bytes`, reductions, masks and `select`), `@checkfree`
(compile-time assertion that every index check in a function is eliminated by
bounds-check elimination, inspectable with `zy check --bce`), and `Static[T]`
with `static_range`. Their semantics are defined in [low-level code](lowlevel.md);
two points matter for the language:

- Nothing in `Ptr` is checked in an optimised build: reading past a buffer or
  using a freed pointer is undefined, as in C. `zy build --safe[=modules]`
  keeps Zig's runtime checks (bounds, machine-integer overflow, null pointers)
  on in the named modules or in all of them.
- A parameter annotated `Static[T]` is known at compile time. Each distinct
  constant argument produces its own instance of the function, an `if` on it is
  decided at compile time (the other branch is not compiled) and
  `static_range(n)` / `static_range(a, b)` unrolls the loop. An argument that
  is only known when the program runs is a compile error.

### 3.5 Layout-controlled classes (extension)

`"clayout"` as the docstring of a class gives it the memory layout of a C
`struct` (see section 6). The `bare.layout` decorators `@c_layout`, `@packed`
and `@c_union`, with `sizeof(C)` and `offsetof(C, "field")`, do the same for
classes used as views of memory through a `Ptr`; `u1`, `u3`, ... are bit fields
inside a `@packed` class.

## 4. Parallelism and accelerators (extensions)

### 4.1 Threads, processes, asyncio

`threading`, `multiprocessing`, `queue`, `subprocess` and `asyncio` follow
CPython. **There is a GIL**, as in CPython. A thread whose target function (and
everything it calls) only computes with numbers, existing lists and arrays and
numeric fields is proved by the compiler not to need the GIL and runs in
parallel; this changes only how fast the program finishes, never what it
prints. See [concurrency.md](concurrency.md).

### 4.2 `@par`: parallel `for` loops

`@par` placed before a `for` loop over a `range` distributes the iterations
over the cores:

```python
@par(num_threads=8, schedule="dynamic", chunk_size=64)
for i in range(n):
    total += f(i)
```

The decorator is read by the parser as a rewrite into
`for i in par(range(n), ...)`, which is valid Python as long as the program
defines a stand-in `par(it, **kw)` returning `it`; the test suites use that
form, so the same file runs serially under CPython. The loop rules are:

- The iterations must be independent. An outer variable updated with `+=`,
  `*=`, `|=`, `&=`, `^=`, or `x = max(x, e)` / `x = min(x, e)` is a
  **reduction**, combined in iteration order, so the result is the one the
  serial loop gives.
- Options: `num_threads=N`, `schedule="static" | "dynamic" | "guided"`,
  `chunk_size=N`, `collapse=2` (two nested `range` loops as one), `ordered=True`
  (the loop runs in series) and `gpu=True`.
- `with critical():` in the body runs a block in one thread at a time.
- A body with `break`, `return` or `yield`, or that assigns a variable defined
  outside it other than as a reduction, runs in series with the same result.
- `gpu=True` turns a loop of the form `out[i] = expr(x[i], ..., i)` over `math`
  arrays into one GPU kernel when a GPU is present; any other body runs on the
  CPU cores.

### 4.3 `@gpu.kernel`: GPU kernels

A function decorated with `@gpu.kernel` (from `import gpu`) runs once per GPU
thread; a call gives the launch shape as `grid=` and `block=` (a number or a
tuple of up to three). Arguments are `math` arrays (one to three dimensions)
and numbers, and the kernel writes its result into the arrays. Inside it, the
language is restricted to what can run on a GPU: numbers, `math` functions,
`abs`, `min`, `max`, `int`, `float`, `len(a)` and `a.shape[k]`, element access,
`if`, `for ... in range(...)`, `while`, `break`, `continue`, `return`, calls to
the program's own straight-line functions (inlined), and the `gpu` primitives
`thread`, `block`, `grid`, `syncthreads`, `shared` and `atomic_*`. Anything else
is a compile error that says what cannot run on a GPU.

The same kernel is compiled for CUDA, ROCm (HIP), Metal and Vulkan and for the
CPU; with no GPU it runs on all cores with the same results. Array expressions
on `math` arrays are fused and run on the cores and the GPU automatically. The
backends, environment variables and the `gpu` module are described in
[math.md](math.md). `import gpu` is Zython's own module: a program that uses it
is not a CPython program.

## 5. Modules and the standard library

Your own modules, packages and relative imports work as in Python. Imports are
resolved when the program is built; a circular import between your own modules
is a compile error. The standard library is Python 3.14's, compiled with the
program, with the exceptions of section 8; the module-by-module list is in
[stdlib.md](stdlib.md). Pure-Python and platform C-API wheel packages from PyPI
can be installed into `zy_packages/` with `zy add`.

`math` additionally provides arrays, linear algebra, random numbers, 2D plotting
(`math.plot`) and automatic differentiation ([math.md](math.md)); `curses` and
`zython.{window,gfx2d,font,ui,textbuf,codecs,audio,gameloop}` provide native
terminal, windowing, 2D vector graphics, TrueType font rendering, UI, text
buffer, image/audio codecs, audio mixer and fixed-timestep game loop primitives;
`web`, `webgl` and `webaudio` drive the browser; `lumo` builds desktop interfaces
in HTML and CSS ([lumo.md](lumo.md)).

## 6. Interoperability

### 6.1 `extern:` declarations

A function whose docstring is `"extern: symbol"` calls the native symbol
`symbol`. Its body is what plain Python would run, so the file stays a valid
Python program:

```python
def strlen(s: str) -> u64:
    "extern: strlen"
    return len(s)
```

The annotations decide the C types: `i8` ... `u64`, `f32`, `f64` (`float` is
`double`), `bool`, `str` (`const char *`, a NUL-terminated copy), `bytes`
(`const uint8_t *`), `bytearray` (`uint8_t *`, writable by C), `list[T]` of a
machine type and `math` arrays (a pointer to the elements), `ptr` (`void *`),
`Callable[...]` (a C function pointer, given a module-level function by name)
and `None` (`void`). Link flags go in the `link:` section of `build.zy`.
`zy bindgen lib.h -o lib.py` writes the declarations of a C header. See
[capi.md](capi.md).

### 6.2 CPython extension modules and the C API

Compiled CPython extension modules (`name.cpython-314-<platform>.so`, `.pyd` on
Windows) next to the program or on its import path are loaded natively through
Zython's implementation of the CPython C API; they run unchanged. Conversely
`zy build --pyext mod.py` builds a CPython extension from the functions marked
`@export`, and `zy build --lib` builds a C-callable shared and static library
and its header. `@export` functions need annotated parameters; `int` is
`int64_t`, `float` is `double`, `str` is `const char *`, and the fixed-width
types keep their width.

### 6.3 What is not interoperable

Pure-Python modules installed in a CPython environment are not called through
an interpreter: they are compiled with the program, so they must be available
as source. Arbitrary installed CPython modules cannot be called by name at run
time.

## 7. Writing a file that is also valid Python

The extensions are meant to degrade to ordinary Python:

| Extension | Under CPython |
|---|---|
| `i32`, `u8`, `i128`, `Int[N]`, `Ptr`, `Vec`, `Static`, `wrap`, ... | import them from `zython.lowlevel`; `tests/pyref` has a reference implementation on `ctypes` (everything but `addr`) |
| `for i in par(range(n), ...)` | define `par(it, **kw)` as `return it` |
| `@par` before a `for` | not valid Python syntax; use the `par(...)` form |
| `"extern: sym"` | the function body runs |
| `web` module | falls back to Python bodies that imitate the browser |
| `gpu`, `bare` | Zython only |

## 8. Differences from CPython

Programs accepted by both give the same output; this section lists everything
that is not identical.

### 8.1 Programs the compiler rejects

- Metaclasses with their own `__new__`, and assigning to `__class__` at run
  time. Class decorators and `__init_subclass__` cover what metaclasses are
  normally written for.
- `importlib` and `__import__` with a name computed at run time (imports are
  resolved at build time), and circular imports between your own modules.
- `sys.settrace` and `sys.setprofile`.
- Names and types the compiler cannot resolve: reported when you build.

### 8.2 Behaviours that differ

- **Memory.** There is no reference counting. The compiler frees what it can
  prove has one owner and a conservative collector handles the rest.
  `sys.getrefcount`, `gc.*`, `weakref` and the timing of `__del__` therefore
  differ, and `id()` values and the addresses in a default `repr` are not
  CPython's.
- **Hashing and sets.** `hash()` is not randomised and its values differ from
  CPython's. A `set` iterates in insertion order (CPython's order is
  unspecified).
- **Lazy builtins.** `map(f, xs)` and `filter(f, xs)` with a builtin `f`
  (`int`, `str`, `abs`, `len`, `bool`, ...) are evaluated eagerly; with a
  `lambda` or `def` they are lazy iterators.
- **Numbers.** `+ - * / // % **`, `float()`, `int()`, `str()` and `format()`
  match CPython, with CPython's rounding of the exact binary value.
  Transcendental functions (`sin`, `exp`, `log`, ...) come from the platform's
  math library and can differ in the last bit; on WebAssembly `sin` and `cos`
  are Zython's own routines, within 1 ulp of the correctly rounded result.
  `x ** 2` is evaluated as `x * x`.
- **Vector sums.** `Vec.sum()` adds lanes in the order the hardware prefers,
  which can round differently in the last bit from a sequential `sum()`.
  `@par` reductions are combined in iteration order and match the serial loop.

### 8.3 `eval`, `exec`, `globals()` and `locals()`

`eval` and `exec` run expressions and statements over the names of the
program. A class or function defined by `exec` can be called from other `exec`
text but not from compiled code. `globals()` and `locals()` return a snapshot
taken at the call. See [compatibility.md](compatibility.md) for what is planned.

### 8.4 Concurrency

The GIL semantics of `threading` are CPython's. `threading.local` is not yet
available. In the browser, threads run on the spot (the main thread cannot block
waiting for another); on Windows, `multiprocessing.Process` runs on a thread of
its own with its own copy of the arguments.

### 8.5 Tracebacks and messages

Uncaught exceptions print a traceback in CPython's format with the message text
of the built-in exceptions. The frames of chained (`raise ... from`) tracebacks,
exact column carets and the wording of some rarely seen errors are still to
come.

## 9. Project files

`build.zy` is a plain-text project file. A key = value line outside a section
sets `project`, `version` or `linker_script`; a section header (`types:`,
`deps:`, `link:`, `unsafe:`) introduces a section:

| Section | Contents |
|---|---|
| `types:` | `name = type` hints for variables the compiler cannot infer |
| `deps:` | `package = version` |
| `link:` | one linker flag, library or object file per line; C and C++ sources are compiled with `-cflags` ... `--` ... |
| `unsafe:` | the modules (file stems; a trailing `*` matches a prefix) allowed to import `bare` or `zython.lowlevel`; without the section every module may |

Relative paths are resolved against the folder that holds the `build.zy`.

## 10. Targets and Zython Core

`zy build --target` chooses where the program runs: native (default), Linux
(x86-64, aarch64), macOS (Intel, Apple silicon), Windows x86-64, the browser
(`web`), WebAssembly with WASI, bare machines (`x86_64-freestanding`,
`aarch64-freestanding`, `riscv64-freestanding`) and UEFI applications
(`x86_64-uefi`, `aarch64-uefi`). Every target cross-compiles from any host. See
[targets.md](targets.md).

### 10.1 Zython Core (`--target <arch>-freestanding` / `-uefi`)

For a machine with no operating system the program is compiled as **Zython
Core**, a subset of the language:

- no libc and no collector; objects and strings come from a heap that only grows
  (1 MiB in the program's data by default, or the region given to
  `bare.alloc.set_heap`);
- an `int` has to fit in a machine word; a larger value stops the machine with
  `OverflowError`;
- no values of no fixed type (`Any`, lists that mix types);
- `raise`/`except`, `print`/`input`, `open`, threads, `os`, `time` and sockets
  are compile errors with an explanation; an error that would raise stops the
  machine;
- `Ptr[T](n)` is a compile error (there is no allocator); use `Ptr[T].static(N)`
  or the allocators in `bare.alloc` over a region the program owns;
- execution starts at `_start` with a 64 KiB stack of the program's own.

### 10.2 The `bare` package

`bare` can only be imported in these targets and reaches the machine itself:
`bare.mem` (volatile reads and writes of fixed width, `copy`, `fill`),
`bare.cpu` (halt, interrupts, ports, MSRs, control registers, per architecture),
`bare.atomic` (atomic operations with memory orders, `cas`, spin locks,
seqlocks, `fence`), `bare.irq` (`@handler`, IDT management on x86-64),
`bare.alloc` (`Arena`, `Pages`, `Slab`, `set_heap`, `heap_used`, `@noalloc`),
`bare.boot` (UEFI console, `@section`, Multiboot2 and Limine boot headers), `bare.cap` (unforgeable capabilities:
a `Cap` has no numeric value, `int`, `hex`, `hash` and `Ptr` conversions are
compile errors, and only an `unsafe:` module can `mint` one) and `bare.layout`
(`@c_layout`, `@packed`, `@c_union`, which is also allowed in programs with an
operating system). The function lists and their semantics are in
[low-level code](lowlevel.md).

## 11. Conformance

A feature behaves as specified when the test suites, which run each program
under CPython 3.14 and under Zython and compare the output, pass
(`./build.sh test-all`). A program that behaves differently under Zython and is
not described in section 8 is a bug; report it as described in
[compatibility.md](compatibility.md#reporting-a-difference).
