# Changelog

All notable changes to Zython are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); the project follows
[Semantic Versioning](https://semver.org/) from 1.0.0 on (before that, minor
versions may change tooling and flags; the language syntax is Python's and does
not change).

## [0.1.1] — 2026-12-15

Bug-fix release addressing the first community-reported semantic defects in
dynamic class and method mutation, unified descriptor dispatch, and standard-library
container edge cases — while preserving the zero-overhead direct-call fast path
for unmutated classes.

### Fixed

- **Dynamic class and method mutation (`src/desugar/classes.zig`, `src/mono`, `src/codegen`, runtime):**
  - Removed unsound static method hoisting (`classMethodAssigns`) that rewrote
    class ASTs at compile time and broke temporal ordering (`a.f()` before vs.
    after `A.f = ...`).
  - Added whole-program class mutation & escape analysis (`ClassMutationInfo`)
    covering direct `C.m = ...`, `del C.m`, `setattr`/`delattr`, and classes
    escaping through `type(obj)`, `__mro__`, or `__subclasses__()`, plus
    subclass propagation along the MRO.
  - Unified runtime method, attribute, and descriptor dispatch (`__ZyClass`)
    across direct `obj.m()` calls, `getattr(obj, name)()`, `A.m(obj)`,
    `super().m()`, `hasattr`, `vars(A)`, and `A.__dict__` — eliminating
    inconsistent dual resolution paths.
  - Fixed runtime-branched method patching (e.g. `if cond: A.f = ... else: ...`),
    closure-capturing lambdas and `nonlocal`-stateful functions assigned to
    classes at runtime, and adding brand-new methods to a class after
    instantiation.
  - Fixed dynamic `@staticmethod`, `@classmethod`, `property` (including
    getter/setter/deleter and augmented assignment like `a.val += 5`), custom
    data descriptors (`__get__`/`__set__`/`__delete__` overriding instance
    `__dict__`), instance-level shadowing without spurious `self` binding,
    callable objects without `__get__`, and dynamically patched/deleted dunders
    (`__str__`, `__repr__`, `__len__`, `__add__`, `__call__`, `__getitem__`,
    `__getattr__`).
  - **Zero-overhead unmutated fast path:** classes that are never mutated and
    never escape through dynamic class handles continue to compile to direct
    static calls with no runtime dictionary lookup.
- **Dynamic `set` / `frozenset` method parity on `ZyAny`:** implemented
  `union`, `intersection`, `difference`, `symmetric_difference`, `issubset`,
  `issuperset`, `isdisjoint`, `copy`, and mutating set methods on dynamically
  typed sets, raising a catchable `AttributeError` when mutating a `frozenset`.
- **Enum & custom `__hash__` fixes:** guarded compiler-internal descriptor
  slots (`zy__d_*`) from leaking into `Enum` member discovery, and fixed a
  double-hashing bug in runtime `__hash__` dispatch.

## [0.1.0] — 2026-12-15

The first public release.

### Platform status

- Developed and tested on **Linux x86-64**.
- Prebuilt archives for **macOS** (Intel, Apple silicon), **Linux aarch64** and
  **Windows** (x86-64) are cross-compiled and have **not yet been tested on
  real macOS or Windows hardware**, so platform-specific bugs are expected.

### Compiler and language

- Compiles Python 3.14 syntax to native code through a typed intermediate
  representation: type inference, per-signature specialisation, ownership-based
  memory management with a conservative collector as backstop.
- Classes (single and multiple inheritance, `super()`, properties, slots,
  dataclasses, operator/container/iteration/context dunders), generators,
  closures with `nonlocal`, decorators (with arguments), comprehensions,
  `match`/`case` with the full pattern syntax, walrus, f-strings with the
  complete format mini-language, exceptions with tracebacks, `async`/`await`.
- Arbitrary-precision integers with a 64-bit fast path.
- Parallel loops: `@par` on a `for` loop (or `for i in par(range(...))`) with
  `num_threads`, `schedule` and `chunk_size`; outer variables updated with
  `+=`, `*=`, `|=`, ... are reductions combined in order, so results match the
  serial loop.
- `eval`, `exec`, `getattr`, `setattr`, `vars`, `globals`, `locals`.
- Compile-time errors with file, line and column for undefined names and
  operations that cannot type.

- Generators: `r = yield from sub()` receives the sub-generator's `return`
  value; `yield a, b` yields a tuple; generators defined inside functions and
  methods; `break`/`continue` inside a `try` in a generator's loop; `yield`
  in the `else:` of a `try`; `range(a, b, step)` loops in generators.
- `**kwargs` passed on to a function with keyword-only parameters fills them
  from the dict; `f(*args)` with a dynamic sequence fills fixed parameters.
- `if obj.attr is not None:` narrows the field in the branch, as for names.
- A `None` default rebound in the body (`if args is None: args = ...`) also
  works when a caller passes `None` explicitly.
- Local aliases of bound methods (`append = out.append`), `cls = type(x)`
  then `cls.__name__`, `global` names created only inside a function,
  `try: name / except NameError:` probes, annotations naming a `TypeVar` or a
  `typing` alias.

- Modules used as values (`m = keyword`, `return email.base64mime`);
  `import` statements inside functions run their module's code after the
  module that contains them, as Python does when the function is called.
- Enumerations with a `__new__` of their own and tuple values
  (`HTTPStatus`), `@_simple_enum`, members that alias another member.
- Subclasses of `list`, `dict` and `str` with `super().__new__(cls, value)`,
  operators against built-in values and `isinstance(x, list)`.
- `getattr` with a computed name only reaches the classes of its object;
  methods named in the class body (`ROUND_DOWN = _round_down`);
  `super(C, self).__setattr__`; `object.__new__(C)` and `object.__hash__`
  anywhere; `del` of a `bytearray` slice; `divmod` results in arithmetic;
  chained comparisons with objects (`200 <= self <= 299`).

- Callables kept in attributes (`self.handler(x)` with a bound method or a
  function, a method hidden by an instance attribute and restored with
  `del`), and built-in functions and types as values (`factory=list`,
  `Q(dict)`, `{"i": int}`).
- A name rebound with another type inside a loop (`v = str(v)`), unpacking
  a dynamic value, `while 1:` loops, `self.x += value` with a dynamic value,
  local variables named like a type (`type`, `bool`), and a module global
  rebuilt from itself (`X = {... for ... in X}`).
- Exception classes: `ValueError.__init__(self, msg)`, `__init__(self,
  *args)`, `super().__init__(a, b)` setting `args`, and attributes of the
  raised object read through a built-in base (`except KeyError as e: e.k`).
- `dict(self)`, `list(self)`, `set(self)` in subclasses of the built-in
  containers, which also work when their `__init__` does not call
  `super().__init__()`.
- Classes used as values and called later, also with keyword arguments
  (`Parser(_class=HTTPMessage)`, a dict of classes); `del obj[k]` through a
  `__delitem__` that raises; `print(..., file=obj)` with any object that has
  `write` (a `StringIO`); `**kw: Any` with values of several types; a field
  set to None after holding an object; nested functions defined differently
  in each branch of an `if` and used after it.
- Objects held as dynamic values: `x[k]`, `x[k] = v`, `del x[k]`, `k in x`,
  `len(x)` and `x(args)` use the class's dunders (also inherited ones);
  `**kw` passed on through several calls keeps its entries; objects with a
  `__call__` that raises; `str(b, encoding)`; `isinstance(len,
  types.BuiltinFunctionType)`; `x.__contains__` as a value; `for x in None`
  raises TypeError when it runs; `__slots__` only restricts attributes when
  every base declares them, as in CPython.
- Closures called with keyword arguments; `bytes((c,))`; `<`/`<=` between
  bytes; `ord(b"A")`; `open(p, "w").write(s)` as a statement closes the
  file at once, as in CPython; `__repr__` of an object inside a container
  runs on the object itself (its `id`); `isinstance(x, frozenset)` on
  values of no fixed type; `x is float` with built-ins as values.
- `str.encode(encoding, errors)` and `bytes.decode` with every error
  handler (`surrogateescape` keeps undecodable bytes as lone surrogates and
  gives them back); `UnicodeEncodeError` with CPython's message. The
  functional `Enum('Color', 'RED GREEN')` API and
  `globals().update(Color.__members__)`; `zip(*[iter(xs)] * n)`.
- `calendar` and `collections.abc` (built-in types as virtual subclasses of
  the ABCs); `IntEnum` members as indexes and with every arithmetic
  operator; calls in a class body (`_months.insert(0, f)`); a class's
  methods and attributes hide module names inside its body; `super` and more
  built-ins as values; lambdas called through values of no fixed type.
- Exceptions: a `finally` runs when an `except` handler raises; `except NAME`
  matches by value in generators and imported modules, and never catches what
  is not `NAME`; unpacking a sequence of another length, calling `None` or an
  object with no `__call__`, and `len()` of a value with no length raise
  Python's catchable errors; `sys.exception()` and `sys.exc_info()`; every
  exception has an identity, and `__cause__`, `__context__` and
  `__suppress_context__` can be set and read back; what an iterator, closure or
  lambda raises reaches the `except` around its call.
- Descriptors and attribute protocols: functions as descriptors (`C.m`,
  `obj.m`, `staticmethod`, `classmethod`, `__get__`, `__set_name__` with its
  owner), property deleters, `__getattr__`, `__setattr__` and `__delattr__`
  through the class, `object.__setattr__` as the raw store, `dir()` of
  objects, classes and built-in types, `next(obj)` through `__next__`,
  `__index__`, `__format__`, `__pos__`, `!=` derived from `__eq__`, and
  `-`, `&`, `|`, `^` on `dict.keys()` and `dict.items()`.
- `obj.__dict__` and `vars(obj)` are the object's own dict, live in both
  directions; functions have attributes (`f.x = v`, `f.calls += 1`,
  `f.__dict__`); annotations are evaluated lazily when the program reads
  them (PEP 649).
- Classes defined inside functions and blocks, with captured variables;
  classes made when the program runs (`type(name, bases, ns)`,
  `types.new_class`, built-in types and program classes as bases);
  metaclasses with class-statement keywords, `__new__`/`__init__` and
  dunders that act on the class; `__mro__`, `__bases__`, `type(x).__mro__`;
  `namedtuple` with arguments computed at run time; `__slots__` built from
  another class's; a `tuple` annotation of any length.
- Closures and calls: `nonlocal` names in nested functions defined under
  `if`, loops and `try`; lambdas and nested functions specialised per call;
  defaults evaluated once, when the `def` runs; decorator wrappers with
  `*args`/`**kwargs`; `f(*xs, **d)` through function values, bound methods and
  built-ins; `functools.wraps`.
- `from m import *` follows `__all__`; a module's code runs on its first
  import; f-strings as PEP 701 reads them (nested quotes, nested f-strings,
  comments and newlines in replacement fields); `{**x}` with any mapping;
  `print(..., file=f)` with any object that has `write`.

### Targets

- Linux, macOS and Windows native executables (x86-64 and aarch64 where
  applicable), WebAssembly for the browser and for WASI, all cross-compiled from
  any host.
- Browser target with the DOM, events, timers, storage, `fetch`, WebSocket,
  canvas, WebGL2 and Web Audio as Python modules; an in-browser playground that
  is Zython compiled to WebAssembly.
- Threads in WebAssembly on WASI (Node) with a GIL, and program fusion in
  compartments.

### Standard library

- `math` (with n-dimensional arrays, `linalg`, `random`, automatic
  differentiation of float functions), `random`, `time`, `datetime`, `sys`, `os`,
  `os.path`, `json`, `hashlib`, `secrets`, `copy`, `logging`, `threading`,
  `queue`, `multiprocessing`, `subprocess`, `socket`, `asyncio`, `requests`,
  `dataclasses`.
- Unicode 16 character database: `str.upper`/`lower`/`casefold`/`title` with
  full case mappings (`"ß".upper()` is `"SS"`, final sigma), `isalpha`,
  `isdigit`, `isidentifier` and the other predicates for every code point,
  `\N{NAME}` escapes, `int()`/`float()` of any Unicode digits, and the
  `unicodedata` module (names, properties, `normalize` in the four forms).
- `string.Template` and `string.Formatter`; `functools.lru_cache` with a
  bounded size, `cache_info()`, `cache_clear()`, `cache_parameters()`.
- `zlib` and `bz2`: compression and decompression in memory and the
  incremental compressor/decompressor objects; the streams interoperate with
  the `zlib` and `bzip2` tools.
- `logging` with the `Logger` hierarchy, handlers (`StreamHandler`,
  `FileHandler`, `NullHandler`), formatters in the `%`, `{` and `$` styles,
  filters, `LoggerAdapter` and `basicConfig`.
- `argparse` (positionals, options, `nargs`, `choices`, counts, mutually
  exclusive groups, sub-commands, help and usage wrapped as CPython does),
  `calendar` constants as module names
  (`@enum.global_enum`), `os.PathLike`, `os.O_*` flags, `sys.prefix` and
  `sys.base_prefix`, `bytearray` slice assignment (`io.BytesIO.write`).
- `weakref` (references that keep their object),
  `sys.hash_info`/`float_info`/`int_info`/`flags`, `os.fstat`/`open`/`read`/
  `write`/`close`/`chmod`/`fdopen`.
- Own implementations of `codecs` and `pyexpat`/`xml.parsers.expat` (events
  and errors as Expat's); `html.parser`, `fileinput` (including
  `inplace=True`), `mimetypes` and `reprlib` from CPython;
  `os.fsencode`/`fsdecode`/`path.splitdrive`.
- `re` with bytes patterns (`re.compile(rb"...")`, `sub` with bytes or a
  function, groups as bytes); `io.BytesIO` iteration; the interpreter types
  of `types` (`FunctionType`, `BuiltinFunctionType`, `GeneratorType`...)
  for `isinstance`; `datetime.replace(tzinfo=...)`.
- CPython 3.14's own `enum` (with `FlagBoundary`), `functools`
  (`lru_cache(typed=True)`, `cached_property`, `wraps`, `partial`), `pprint`,
  `struct`, `bisect`, `heapq`, `operator`, `bz2` and `contextvars`, shipped
  unchanged; `inspect.cleandoc` and the `CO_*` code flags.
- `datetime`: exact `timedelta`, CPython's errors and comparisons,
  `isoformat(timespec)`, `fromisoformat` (basic, week and time forms), a real
  `strptime` and `timetuple().tm_yday`.
- `io`: `BufferedReader`, `BufferedWriter`, `BufferedRandom`,
  `BufferedRWPair`, the `IOBase` hierarchy and `DEFAULT_BUFFER_SIZE`; `codecs`
  incremental encoders and decoders.
- `json.loads` of `bytes` and `bytearray`; `shutil.copytree`; `itertools`
  with CPython's error messages; `math.fsum` rounded as CPython rounds it;
  `hashlib.new` and `file_digest`; `types.SimpleNamespace`;
  `unicodedata.ucd_3_2_0`.
- `asyncio`: `Semaphore`, `BoundedSemaphore`, `PriorityQueue`, `LifoQueue`
  and `CancelledError`; `threading` threads with `current_thread`,
  `main_thread` and `Condition`.
- CPython C API: real CPython 3.14 extension modules load without recompiling.
- C FFI with `"extern:"` declarations and `zy bindgen`.
- The standard library is partial; see `docs/stdlib.md` for what is missing.

### Performance

- Faster than or level with Codon and Mojo on the classic benchmarks, and within
  a few percent of hand-written Zig (see the README table).
- Array expressions on the GPU (CUDA, ROCm, Metal, Vulkan) with a CPU fallback.
- Fused reductions over generator expressions, native loops with range
  analysis, difference-constraint bounds-check elimination (`@checkfree`,
  `zy check --bce`), constant propagation of module constants, forward
  substitution of integer temporaries, hoisted list storage in call-free loops,
  1-char ASCII string interning, thread-local bump arena, and lock-free SPSC
  `queue.Queue` lowering.
- Pure-Zig CPU SPIR-V 1.5 compute emulator (`zig build gpu-emu`) validating
  `@gpu.kernel` SPIR-V shaders alongside NVPTX/host.
- Native application infrastructure modules: `curses` (zero-terminfo VT100/ANSI),
  `math.plot`, and `zython.{window,gfx2d,font,ui,textbuf,codecs,audio,gameloop}`.
- `Vec[T, N].load_bytes`/`store_bytes` and `bare.boot` Multiboot2/Limine headers.
- Neumaier compensated float summation for dynamic (`ZyAny`) sequences in
  `sum()`, and full 30/30 real-world corpus parity (`tests/corpus/RESULTS.md`).
- Independent conservative compile-time ownership verifier (`ZY_MEM_REPORT=1`)
  and differential compiler fuzzer (`tools/fuzz.py`).
- WebAssembly: `sin`/`cos` routine tuned for the target, JavaScript glue that
  allocates nothing per frame, frames that leave no memory behind.

### Tooling

- `zy run`, `build`, `check` (with colored diagnostics, `--json` multi-error
  recovery, and `--bce`), `emit`, `bindgen`, `test`, `fmt`, `doc`, `add`
  (pure-Python and platform C-API wheels with PEP 508 markers), `lsp` (hover on
  locals, definition, references, rename, completion, document symbols,
  multi-diagnostics), `dap` (portable TCP loopback on Linux/macOS/Windows,
  locals, `evaluate`), `upgrade` (alias `update`, self-update with SHA-256
  verification), `version`.
- One-line installers for Linux, macOS and Windows that verify SHA-256 and put
  `zy` on the `PATH`. `zy` sets up its compiler backend by itself the first time
  it builds a program; the only thing users install is `zy`.
- `zy run` and `zy build` take `--memcheck`, which checks the program for uses
  of freed memory and prints `memcheck: ok` when it finds none; building Zython from source keeps only the newest three
  `zy` outputs in the local cache.
- `build.sh` / `build.ps1` build the project from source with no prerequisites.

### Known differences from CPython

See [docs/compatibility.md](docs/compatibility.md). The main ones: types are
resolved at compile time; mixed `int`/`float` list literals store floats; no
reference counting; `set` iteration is insertion-ordered; `globals()` is a
snapshot.

[0.1.1]: https://github.com/zython-lang/zython/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/zython-lang/zython/releases/tag/v0.1.0
