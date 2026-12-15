# Zython

**Python's syntax, compiled.** Zython takes ordinary Python source and turns it
into a native executable, a WebAssembly module or a program that runs in the
browser. There are no new keywords, no type declarations you have to add and no
second language to learn: if it is valid Python syntax, it is valid Zython.

```python
# hello.py
def greet(name: str) -> str:
    return f"hello, {name}"

print(greet("world"))
```

```console
$ zy run hello.py
hello, world
$ zy build hello.py        # a standalone binary, nothing else needed to run it
$ zy build hello.py --target web
```

> **Status: 0.1.0, the first public release.** The syntax will not change
> (it is Python's); tooling, flags and the standard library still will. See
> [Coming next](#coming-next) before you rely on it.

- [Install](#install)
- [Using it](#using-it)
- [Speed](#speed)
- [What works](#what-works)
- [Differences from CPython](#differences-from-cpython)
- [Coming next](#coming-next)
- [Targets](#targets)
- [Building from source](#building-from-source)
- [Documentation, contributing, license](#documentation-contributing-license)

## Install

**Linux and macOS**

```sh
curl -fsSL https://zython-lang.org/install.sh | sh
```

**Windows** (PowerShell)

```powershell
irm https://zython-lang.org/install.ps1 | iex
```

The installer puts `zy` in `~/.zython/bin` (`%USERPROFILE%\.zython\bin` on
Windows), puts that folder on your `PATH` and verifies every download against
its SHA-256. **That is all you install.** The first time `zy` builds a program
it sets up the compiler backend it uses, once, into `~/.zython/zig`; from then
on it is offline. Programs you build are standalone: they need nothing
installed where they run.

Variables: `ZYTHON_HOME` (install somewhere else), `ZYTHON_VERSION`,
`ZYTHON_NO_MODIFY_PATH=1` (leave your shell files alone). To update in place to
the latest release, run `zy upgrade` (alias `zy update`, or `zy upgrade --check`
to check without installing). To uninstall, delete the `.zython` folder and the
`# Zython` line the installer added to your shell profile (on Windows, remove
the folder from your user `PATH`).

Prebuilt archives for every platform, with checksums, are on the
[releases page](https://zython-lang.org/releases/): Linux and macOS (x86-64 and
aarch64) and Windows (x86-64).

> **Platform status:** Zython 0.1.0 is developed and tested on **Linux x86-64**.
> The **macOS** (Intel and Apple silicon), **Linux aarch64** and **Windows**
> (x86-64) packages are cross-compiled and have not yet been tested on real
> macOS or Windows hardware, so platform-specific issues are expected. If you
> hit a problem on macOS or Windows, please
> [open an issue](https://github.com/zython-lang/zython/issues).

## Using it

| Command | Does |
|---|---|
| `zy run file.py` | Compile and run. Use it while you work. |
| `zy build file.py` | Write a standalone binary to `zy-out/program` (`program.exe` on Windows). |
| `zy check file.py` | Type-check only (with colored diagnostics, `--json` multi-error output, and `--bce` bounds-check elimination report). |
| `zy lsp` | Language server for editors (stdio): multi-error diagnostics, hover with inferred types (including locals), go to definition, find references, rename, completion, document symbols. |
| `zy dap` | Debug adapter for editors (stdio, portable TCP loopback on Linux/macOS/Windows): breakpoints, step in/over/out, call stack, locals, and expression `evaluate` on the `.py` source. |
| `zy doc file.py` | The program's API in Markdown: functions and classes with the inferred types and their docstrings. |
| `zy fmt [paths]` | Format `.py` files in place to the standard layout (indentation, spacing, blank lines) without changing what they mean; `--check` only reports, for CI. |
| `zy add pkg` | Install pure-Python and platform C-API wheel packages (and their PEP 508 dependencies) from PyPI into `zy_packages/`, where imports find them. |
| `zy test [paths]` | Run the tests: `test_*.py` / `*_test.py` files, their `unittest` cases or `test_*` functions, with a summary. |
| `zy build --lib file.py` | Build a C library (`.so`/`.a` and its `.h`) from the functions marked `@export`. |
| `zy build --pyext file.py` | Build a CPython extension module from the functions marked `@export`. |
| `zy emit file.py` | Print the generated code (for the curious). |
| `zy bindgen lib.h -o lib.py` | Generate declarations for a C library from its header. |
| `zy upgrade` | Update `zy` and its standard library to the latest release (alias `zy update`; `--check` only checks; `--version X.Y.Z` pins a version). |
| `zy version` | Print the version. |

Add `--target` to `build` and `run` to build for another system. Every target is
a cross-compilation that works from any host:

`native` (default) · `linux` · `linux-arm` · `macos` · `macos-arm` · `windows` ·
`web` (a browser page + `.wasm`) · `wasi` (`.wasm` for Node, Deno, wasmtime)

Type hints you already write (`int`, `list[float]`, `dict[str, int]`) give the
compiler more to work with; they are optional. Without them it infers each type
from how the code uses it and builds a specialised version of every function for
the types it is called with. A variable that really holds different types
(a number in one branch, an object in another) becomes a dynamic value and
behaves as it does in Python.

A program can be several files: `import m`, `from m import x`, packages with
`__init__.py`. Modules are found next to the importing file, then next to the
entry file, then in Zython's standard library, and are compiled together into
one binary.

Compiled pieces are kept in `~/.cache/zython` (`%LOCALAPPDATA%\zython` on
Windows), so rebuilding a program you already built is fast. The cache keeps
itself small: after each build it drops the oldest entries (about 2 GB at
most). `ZY_CACHE_DIR` moves it and `ZY_CACHE_ENTRIES` changes how many entries
each part keeps (default 600). Deleting the folder is always safe.

## Speed

Wall-clock seconds, best of 7, on an AMD Ryzen 3 PRO 2200G. Outputs are checked
against CPython's. Lower is better.

| Program | CPython 3.14 | Codon 0.20 | Mojo 1.0 | Zig 0.16 | **Zython** |
|---|---:|---:|---:|---:|---:|
| n-body | 42.3 | 0.541 | 0.411 | 0.357 | **0.365** |
| spectral-norm | 38.6 | 0.256 | 0.367 | 0.213 | **0.098** |
| fannkuch-redux | 8.03 | 0.203 | 0.291 | 0.223 | **0.170** |
| binary-trees | 43.4 | doesn't compile | 3.24 | 2.02 | **0.947** |
| sieve (10⁸) | 6.66 | 1.51 | 1.63 | 0.898 | **0.906** |
| sum of squares (10⁹) | 100+ | 0.006 ¹ | 0.008 | 0.001 | **0.002** |

¹ Codon prints a wrong result: its integers are 64 bits and the sum overflows.
Zython integers have arbitrary precision (a 64-bit fast path with automatic
promotion).

The Mojo and Zig versions are the same algorithms written with types. The
benchmarks and the script that produces this table are in
[`tests/bench/clasicos`](tests/bench/clasicos) (`./tests/bench/clasicos/tabla.sh`);
Codon and Mojo are optional there.

In the browser, the animation step of a 1 600-cube WebGL scene
([`examples/web/cubes`](examples/web/cubes)) runs in about the same time as
hand-written JavaScript.

## What works

**Language.** Everything up to and including Python 3.14 syntax that the
compiler can type: classes with single and multiple inheritance, `super()`,
`@property`, `@staticmethod`, `@classmethod`, `__slots__`, dataclasses and the
operator, container, iteration and context-manager dunders; generators,
closures with `nonlocal`, decorators (with arguments), lambdas, comprehensions,
`match`/`case` with the full pattern syntax (sequences, mappings, classes,
`|`, `as`, guards), the walrus operator, f-strings and `format()` with the
complete format mini-language, `try`/`except`/`else`/`finally`, `raise ... from`,
`with`, `assert`, `del`, `global`, `async`/`await` with `asyncio`.

**Types.** `int` (arbitrary precision), `float`, `bool`, `str`, `bytes`,
`bytearray`, `list`, `dict`, `set`, `frozenset`, `tuple`, `range`, `None`,
your own classes, and dynamic values when a name or a collection holds mixed
types.

**Dynamic features.** `getattr`, `setattr`, `hasattr`, `vars`, `globals`,
`locals`, `eval` and `exec` work over your program's names (see
[docs/compatibility.md](docs/compatibility.md) and [docs/features.md](docs/features.md) for the
parts still planned).

**Standard library.** Native: `math` (including n-dimensional arrays with
vectorised operations, `linalg`, `random`, `plot` and automatic differentiation of
float functions), `random`, `time`, `sys`, `os`, `os.path`, `json`, `hashlib`,
`secrets`, `copy`, `collections`, `dataclasses`, `logging`, `threading`,
`queue` (with a static lock-free SPSC ring fast path), `multiprocessing`,
`subprocess`, `socket`, `asyncio` and `requests`.
Zython's own modules, compiled with your program: `abc`, `argparse`,
`base64`, `binascii`, `cmath` (and the `complex` type), `codecs`, `contextlib`,
`csv`, `curses`, `datetime`, `errno`, `fractions`, `gc`, `glob`, `grp`, `hmac`,
`inspect`, `io`, `itertools`, `pathlib`, `platform`, `pwd`, `pyexpat`, `re`,
`shutil`, `statistics`, `string`, `tempfile`, `types`, `typing`,
`unicodedata`, `unittest`, `uuid`, `warnings`, `weakref`, `zlib`, and native
application libraries under `zython.*` (`window`, `gfx2d`, `font`, `ui`,
`textbuf`, `codecs`, `audio`, `gameloop`). CPython
3.14's own modules, shipped unchanged: `bisect`, `bz2`, `calendar`,
`colorsys`, `contextvars`, `enum`, `fileinput`, `fnmatch`, `functools`,
`genericpath`, `getpass`, `heapq`, `html`, `keyword`, `mimetypes`, `netrc`,
`operator`, `pickle`, `pprint`, `quopri`, `reprlib`, `shlex`, `stat`, `stringprep`,
`struct`, `textwrap`, `this` and `token`. Each module's scope is listed in
[docs/stdlib.md](docs/stdlib.md).

**Concurrency.** `threading` with a real GIL and CPython's semantics (a thread
whose function only computes runs without it, in parallel), and
`multiprocessing` on real processes.

**C and CPython extensions.** Call C libraries with a docstring
(`"extern: name"`) or generate the declarations with `zy bindgen`. CPython
extension modules (`m.cpython-314-*.so`) next to the program load through
Zython's implementation of the C API, without recompiling; `_heapq`,
`_bisect`, `zlib`, `_csv`, `array`, `unicodedata`, `binascii`, `_struct` and
others are tested against the real ones.

**GPU.** Array expressions in `math` run on the GPU when it pays off: CUDA
(NVIDIA), ROCm/HIP (AMD), Metal (Apple) or Vulkan, chosen when the program
starts, with the CPU as the fallback. The same program runs everywhere; without
a GPU nothing changes. CUDA, ROCm and Metal were validated with emulators and
offline compilers, not on real hardware yet.

**Web.** `--target web` produces a page plus a `.wasm` that runs in any modern
browser, with the DOM, events, canvas, WebGL2, audio and `fetch`/WebSocket
available as ordinary Python modules (`web`, `webgl`, `webaudio`). The
[playground](https://zython-lang.org/playground/) is Zython running in your
tab.

## Differences from CPython

Zython aims for the same results, the same exceptions and the same visible
output as CPython. It is a compiler, not an interpreter, so some things are
different by design. These are the ones you may meet:

- **Types are resolved at compile time.** A program with a real type error or
  an undefined name is rejected when you build it, not when the bad line runs.
- **Mixed `int`/`float` list literals store floats.** `[1, 2.5, 3]` prints
  `[1.0, 2.5, 3.0]`. Lists that mix other types (`[1, "a"]`) keep every
  element's own type.
- **No reference counting.** Memory is managed by ownership analysis plus a
  collector. `sys.getrefcount`, `gc`, `weakref` and the timing of `__del__` do
  not behave as in CPython. `id()` returns addresses that differ from CPython's.
- **Iteration order of a `set` is insertion order** and `hash()` values differ
  (there is no hash randomisation). Programs cannot rely on either in CPython
  either.
- **`map(f, xs)` and `filter(f, xs)` with a builtin function** (`int`, `str`,
  `abs`, `len`...) are evaluated eagerly, as if written as a comprehension.
- **`globals()` and `locals()` return a snapshot** taken at the call, not a live
  view.
- **Floating point.** Results match CPython to the last digit for `+ - * /`,
  `sqrt` and `format()`; transcendental functions (`sin`, `exp`, `log`...) come
  from the platform's math library and can differ from CPython's in the last
  bit. On WebAssembly `sin` and `cos` use Zython's own routine (under 1 ulp).
- **Error messages and tracebacks** follow CPython's format and wording; the
  frames of chained (`raise ... from`) tracebacks are planned.
- **Not supported by design**, because they do not fit a compiled, statically
  specialised model: replacing a class's `__class__`, `exec` that defines new
  classes and functions used from compiled code, `sys.settrace`/`sys.setprofile`,
  and `__import__` with a name computed at run time. Adding a method to a class
  (`C.f = ...`), `type(name, bases, dict)` and metaclasses with `__new__` /
  `__init__` work.
- **Circular imports** between your own modules are a compile error.

Anything else that behaves differently from CPython is a bug: please
[open an issue](https://github.com/zython-lang/zython/issues).

## Coming next

The standard library grows with every release. The next modules are
`decimal`, `sqlite3`, `urllib`, `http`, `email`, `xml`, `zipfile`,
`gzip`, `tomllib` and `traceback`.
Until each one lands:

- A pure-Python module can be copied next to your program and imported like
  your own code.
- CPython extension modules (`zlib`, `_csv`, `binascii`, `_struct`, `array`,
  `unicodedata`...) load as they are through Zython's implementation of the C
  API; see [docs/stdlib.md](docs/stdlib.md) and [docs/capi.md](docs/capi.md).

An `import` of a module that is not available stops the build with a message
that names it.

## Targets

| Target | Output | Notes |
|---|---|---|
| native | `zy-out/program` | The machine you are on (tested on Linux x86-64). |
| linux, linux-arm | `zy-out/program` | x86-64 (tested), aarch64 (cross-compiled). |
| macos, macos-arm | `zy-out/program` | Intel, Apple silicon (cross-compiled, not yet tested on macOS hardware). |
| windows | `zy-out/program.exe` | x86-64 (cross-compiled, not yet tested on Windows hardware). |
| web | `zy-out/web/` | `index.html`, `zython.js`, `app.wasm`. |
| wasi | `zy-out/program.wasm` | Node, Deno, wasmtime; threads supported in Node. |

Details, including calling into JavaScript and exporting functions to it, are in
[docs/targets.md](docs/targets.md).

## Building from source

```sh
git clone https://github.com/zython-lang/zython
cd zython
./build.sh            # Windows: .\build.ps1
./build.sh install    # install into ~/.zython and add it to your PATH
./build.sh test       # unit tests of the compiler
./build.sh test-all   # every parity suite (slow)
```

The script sets up everything it needs on the first run. The compiler itself is
written in Zig; you never call it directly.

## Documentation, contributing, license

- [zython-lang.org/docs](https://zython-lang.org/docs/) · [tour](https://zython-lang.org/learn/) ·
  [benchmarks](https://zython-lang.org/benchmarks/) · [roadmap](https://zython-lang.org/roadmap/)
- Guides: [compatibility](docs/compatibility.md) · [standard library](docs/stdlib.md) ·
  [targets and the web](docs/targets.md) · [math, arrays and the GPU](docs/math.md) ·
  [concurrency](docs/concurrency.md) · [C and CPython extensions](docs/capi.md) ·
  [lumo desktop interfaces](docs/lumo.md) · [low-level code](docs/lowlevel.md) ·
  [Python feature matrix](docs/features.md)
- Questions and help: [Discord](https://discord.gg/BdYBGuXcGz) · [issues](https://github.com/zython-lang/zython/issues)
- [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) ·
  [SECURITY.md](SECURITY.md) · [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)

Zython is released under the [MIT License](LICENSE). The CPython
standard-library files shipped in `stdlib/cpython` are under the PSF License
(see [stdlib/cpython/LICENSE](stdlib/cpython/LICENSE)). Programs you build are
yours, under whatever license you choose. A few other components the standard
library embeds (`lumo`'s HTML layout, image and SVG loaders, a font) keep their
own licenses; they are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
