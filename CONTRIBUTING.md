# Contributing to Zython

Thanks for helping. You don't need to know compilers to contribute: a small
Python program that behaves differently under Zython than under CPython is one
of the most useful things you can send.

## Getting the code running

```sh
git clone https://github.com/zython-lang/zython
cd zython
./build.sh              # Windows: .\build.ps1
```

`build.sh` sets up everything it needs on the first run (the Zig toolchain
Zython is written in, pinned to the exact version the project uses, checked
against its SHA-256) and builds the compiler into `zig-out/bin/zy`.

```sh
./build.sh install      # build and install into ~/.zython, on your PATH
./build.sh test         # unit tests of the compiler (fast)
./build.sh test-all     # unit tests plus every parity suite (slow)
```

The parity suites need CPython 3.14 (`python3`). A few of them need extra
tools and say so when those are missing: Node.js for WebAssembly, Firefox for
the browser tests, `clang` for the GPU emulation.

## How the tests work

Every test program is valid Python **and** valid Zython. A suite runs each
program with both and requires the same standard output and the same exit
status. There is no expected-output file to maintain: CPython is the
reference.

| Suite | What it covers |
|---|---|
| `tests/fase_a_tests` | Syntax and core semantics |
| `tests/perf_tests` | Optimisations that must not change results |
| `tests/module_tests` | Imports, packages, `__name__` |
| `tests/mem_tests` | Memory stays bounded in long loops |
| `tests/array_tests`, `tests/plot_tests` | Arrays and plots in `math` |
| `tests/capi_tests` | CPython C extensions loaded through Zython's C API |
| `tests/playground_tests` | The in-browser compiler used by the website |
| `tests/web_tests`, `tests/wasm_hilos_tests` | WebAssembly targets |
| `tests/gpu_emu` | GPU backends, emulated on the CPU |

To add a test, drop a `.zy` (or `.py`) file in the suite that fits and run
that suite's `run.sh`, optionally with a name prefix:

```sh
./tests/perf_tests/run.sh 120     # only the tests whose name starts with 120
```

## Reporting a bug

Open an issue with:

1. The smallest program that shows the problem.
2. What CPython prints and what Zython prints (or the error).
3. `zy version` and your operating system.

If CPython and Zython disagree, it is a bug in Zython — even when the program
does something unusual.

## Pull requests

- Keep them small and focused on one change.
- Include a test that fails before your change and passes after it.
- Run the suite your change touches; run `./build.sh test-all` for changes to
  the code generator or the runtime.
- Performance work must keep results identical to CPython. The rule the
  compiler follows everywhere: specialise behind a guard, and always keep the
  exact version as the fallback.
- New standard library modules are welcome. Match CPython's behaviour and
  error messages for the part you implement, and list what is left out.

Larger changes (a new target, a change to the language surface, a new
subsystem) start as an issue so the design can be discussed first.

## Repository layout

| Path | Contents |
|---|---|
| `src/lexer`, `src/parser` | Source text to syntax tree |
| `src/modules` | Import resolution |
| `src/typechecker`, `src/mono` | Type inference and specialisation |
| `src/codegen` | Code generation and the runtime linked into every program |
| `src/cli` | The `zy` command |
| `src/wasmgen`, `src/play` | The playground's compiler and runtime |
| `stdlib/` | Standard library modules written in Python |
| `tests/` | Test suites and benchmarks |

The website (`zython-lang.org`) is maintained separately from the compiler
repository.

Many comments and some internal names in the compiler are in Spanish, the
language the project started in. Everything user-facing — messages, the
command line, documentation — is in English. New code may use either
language for comments; user-facing text is always English.

## Code of conduct

Everyone taking part is expected to follow the
[code of conduct](CODE_OF_CONDUCT.md).

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE), like the rest of Zython. The CPython standard-library
files in `stdlib/cpython` are under the PSF License (see
[stdlib/cpython/LICENSE](stdlib/cpython/LICENSE)); a change to one of them must
be listed in [stdlib/cpython/CHANGES.md](stdlib/cpython/CHANGES.md).
