# Compatibility with CPython

Zython compiles Python. The rule that governs the design is that a program
gives **the same output, the same exit status and the same exceptions** as under
CPython. The test suites enforce it: every test program is valid Python *and*
valid Zython, and each suite runs both and compares (`./build.sh test-all`).

That is a rule about visible behaviour, not about every implementation detail.
This page lists what stays different and why, so you know what to expect.

## Static typing, inferred

Zython infers a type for every name and specialises each function for the types
it is called with. You never have to write a type, but the compiler needs to be
able to find one.

- A name that holds different types at different points (`x = 1` then
  `x = "a"`) becomes a **dynamic value** and behaves as in Python, at the cost
  of the speed a fixed type would have. The same goes for a collection that mixes
  types (`[1, "a", None]`).
- An undefined name, an operation between types that cannot work (`1 + "a"`) or
  a wrong number of arguments is reported **when you build**, with the file and
  line, instead of when that line runs.
- Mixed `int` and `float` literals in one list store floats: `[1, 2.5]` prints
  `[1.0, 2.5]`. Ternaries and `and`/`or` keep each branch's type
  (`0 if c else 1.5`).
- Integers have arbitrary precision. Small ones use a 64-bit fast path and
  promote automatically, so `2 ** 200` and `sum(x * x for x in range(10**9))`
  are exact.

## Memory

There is no reference counting. The compiler frees what it can prove has one
owner (a list built and dropped in a loop, a temporary passed to a function that
keeps nothing), checks every scheduled free with an independent conservative
ownership verifier (falling back safely to the collector whenever an invariant
cannot be proven), and a conservative collector handles the rest. `zy run
--memcheck` verifies programs against freed-memory accesses with a dual oracle.
What differs:

- `sys.getrefcount`, `gc.*`, `weakref` and `__del__` timing.
- `id()` values and object addresses in default `repr`s.

## Iteration and hashing

- A `set` iterates in insertion order. CPython's order is unspecified and, for
  strings, changes between runs, so no correct program depends on it.
- `hash()` is not randomised and its values differ from CPython's.

## Evaluation

- `map(f, xs)` and `filter(f, xs)` with a builtin `f` (`int`, `str`, `abs`,
  `len`, `bool`, ...) are evaluated eagerly; with a `lambda` or `def` they are
  lazy iterators as in Python.
- `globals()` and `locals()` return a snapshot taken at the call. Later
  assignments do not show in a dictionary you kept. Assigning through
  `globals()["x"]` and then reading `x` by name is planned.
- `eval` and `exec` work on expressions and statements over your program's
  names; a class or function defined by `exec` can be called from other `exec`
  text but not from compiled code. Reading, from compiled code, a name that
  `exec` assigned for the first time is planned.

## Numbers

- `+ - * / // % **` on `int` and `float`, `sqrt`, `float()`/`int()`/`str()` and
  `format()` (every presentation type, with CPython's rounding of the exact
  binary value) match CPython.
- Transcendental functions (`sin`, `cos`, `exp`, `log`, ...) come from the
  platform's math library, which can differ from CPython's in the last bit.
  On WebAssembly `sin` and `cos` are Zython's own routine, under 1 ulp from the
  correctly rounded result.
- Speed comes first where the two collide: `x ** 2` is `x * x`.

## Not supported, by design

These do not fit a compiled, statically specialised model:

- Replacing a class's `__class__` at run time. Adding a method to a class
  (`C.f = ...`), `type(name, bases, dict)` and metaclasses with `__new__` /
  `__init__` work.
- `importlib` and `__import__` with a name computed at run time; imports are
  resolved when you build, and a circular import between your modules is a
  compile error.
- `sys.settrace` and `sys.setprofile`. Of `inspect`, `cleandoc` and the `CO_*`
  flags exist; the rest is planned.

## Standard library and features

What each standard module provides is in [stdlib.md](stdlib.md), and a
feature-by-feature list of the language is in [features.md](features.md).

## Tracebacks and messages

Uncaught exceptions print a traceback in CPython's format, with the same message
text for the built-in exceptions and ANSI colors controlled by `PYTHON_COLORS`,
`NO_COLOR`, `FORCE_COLOR` and `TERM=dumb` (both in compiler diagnostics and in
runtime tracebacks). The frames of a chained traceback (`raise ... from`) are
planned, as are exact column carets and the wording of some rarely seen errors.

## Compatibility guarantee

This applies to the 0.x series. Zython follows [Semantic Versioning](https://semver.org/)
from 1.0.0; before that, the rules below say what a program or a script can rely
on. The language itself is specified in [spec.md](spec.md).

**Kept stable across 0.x releases.** A change to any of these is made only in a
minor release (0.N to 0.N+1), is listed in `CHANGELOG.md` under its own
heading, and never happens in a patch release (0.N.x):

- **The `zy` command line.** The commands `build`, `run`, `check`, `emit`,
  `bindgen`, `test`, `fmt`, `doc`, `add`, `lsp`, `dap`, `upgrade` (alias
  `update`), `version` and `help`;
  the options `--target` (with the target names in [targets.md](targets.md)),
  `--lib`, `--pyext`, `--parallel`, `--safe`, `--memcheck`, `--bce` and `--json`;
  the layout of the output (`zy-out/program`, `zy-out/web/`, the library files
  and header of `--lib`); and the exit status (zero on success, non-zero on a
  build error).
- **`extern:` declarations.** The `"extern: symbol"` docstring form, the mapping
  from annotations to C types, `"clayout"` classes, the `link:` section of
  `build.zy` and the files `zy bindgen` writes keep their meaning.
- **The C API.** The CPython C API that Zython implements keeps loading the
  extension modules it loads today, unchanged; the C functions, types and header
  that `zy build --lib` produces from `@export` functions (the C types of
  section 6.1 of the specification) keep their signatures; and `--pyext` modules
  keep importing in CPython.
- **`bare` mode.** The `--target <arch>-freestanding` and `-uefi` targets, the
  Zython Core rules (section 10.1 of [spec.md](spec.md)),
  the `bare.*` modules and the `zython.lowlevel` names documented in
  [lowlevel.md](lowlevel.md), the `unsafe:` section and `linker_script` in
  `build.zy`.
- **The language.** A program that is valid Python 3.14, compiles today and runs
  with the same output as CPython keeps doing so; the Zython extensions
  (fixed-width types, `@par`, `@gpu.kernel`, `Static`) keep their syntax and
  meaning.

**May change in any release.**

- Anything listed as *planned* in these pages: it gains behaviour, and a program
  that relied on the absence of a feature may stop being rejected.
- Behaviour where Zython differs from CPython, and that this page lists as
  different: `hash()` values, `id()` values, set order, memory-management
  details, the last bit of transcendental functions.
- The wording of compile-time errors, and the text of tracebacks and messages
  that CPython itself does not define.
- Performance, memory use, compile time and the size of the executable, and
  which function the compiler specialises or inlines.
- The generated code (`zy emit`), the cache, the internal runtime and the
  contents of `zy-out/` that are not listed above.
- The standard-library modules and `math` features that are not yet complete;
  adding behaviour is not a break, but a module's coverage can change.
- The language server and debug adapter protocols' optional capabilities, the
  `lumo`, `web`, `webgl` and `webaudio` modules' own APIs, and the `math`
  array and GPU backends and environment variables (`ZY_GPU*`).

A change to something in the stable list that cannot be avoided (a bug whose
fix changes behaviour, a security fix) is called out in `CHANGELOG.md` with the
version that makes it.

## Reporting a difference

If a program behaves differently under Zython and CPython and it is not listed
here, that is a bug. Open an issue with the smallest program that shows it, the
output of each, and `zy version`.
