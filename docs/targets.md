# Targets

`zy build` and `zy run` take `--target` to choose where the program will run.
Every target is a cross-compilation that works from any host: a Linux machine
builds the Windows and macOS binaries, and the other way round. Nothing but `zy`
needs to be installed.

| Target | Flag | Output |
|---|---|---|
| This machine | `--target native` (default) | `zy-out/program` |
| Linux x86-64 / aarch64 | `--target linux` / `--target linux-arm` | `zy-out/program` |
| macOS Intel / Apple silicon | `--target macos` / `--target macos-arm` | `zy-out/program` |
| Windows x86-64 | `--target windows` | `zy-out/program.exe` |
| Browser | `--target web` | `zy-out/web/` (`index.html`, `zython.js`, `app.wasm`) |
| WebAssembly + WASI | `--target wasi` | `zy-out/program.wasm` |
| No operating system (Zython Core) | `--target x86_64-freestanding` / `aarch64-freestanding` / `riscv64-freestanding` | `zy-out/program` (a static ELF) |
| UEFI application (Zython Core) | `--target x86_64-uefi` / `aarch64-uefi` | `zy-out/BOOTX64.EFI` / `zy-out/BOOTAA64.EFI` |

A native output is a single executable with everything it needs inside. The
`--parallel` flag, when you build several programs together
(`zy build a.py b.py`), gives each one its own heap and its own GIL so they run
on separate cores; without it they run as cooperative fibres inside one
executable.

## Without an operating system

`--target <arch>-freestanding` builds for a machine with no operating system:
a kernel, a boot stage, firmware, a driver. The program is compiled as
**Zython Core**: no libc and no collector, an `int` that has to fit in a
machine word (a larger value stops the machine with `OverflowError`), no
values of no fixed type, and an error that would raise an exception stops the
machine. Execution starts at `_start` with the stack the loader set up and
runs the module code. Memory, devices and the processor are reached through
`zython.lowlevel` (pointers, inline assembly) and `bare`
([low-level code](lowlevel.md)), which can only be imported here.

What needs an operating system or hidden machinery is a compile error with a
plain explanation: `raise`/`except`, `print`/`input`, `open`, threads, `os`,
`time`, sockets, and values of no fixed type (`Any`, lists that mix types).

```console
$ zy build --target x86_64-freestanding kernel.py
$ file zy-out/program
zy-out/program: ELF 64-bit LSB executable, x86-64, statically linked
```

A RISC-V kernel is usually started by OpenSBI: link it at `0x80200000` with
`linker_script` in `build.zy` and give it to QEMU with `-kernel`. Execution
always begins at `_start`, which `zy` puts in the `.text.boot` section and
which sets up a 64 KiB stack of the program's own (so it does not matter what
the loader left in the stack pointer).

`--target x86_64-uefi` (or `aarch64-uefi`) builds the same kind of program as
a UEFI application that the firmware starts directly; `bare.boot.uefi_print`
writes on its console and `bare.boot.uefi_wait_key` reads a key. Copied to
`EFI/BOOT/` on a FAT partition (or given to QEMU with OVMF), it boots:

```python
import bare.boot as boot
boot.uefi_print("Hello from Zython on UEFI\n")
boot.uefi_wait_key()
```

## The browser

```console
$ zy build app.py --target web
$ python3 -m http.server -d zy-out/web 8000
```

The page, the JavaScript glue (`zython.js`, about 40 KB, no dependencies) and the
module are all there is. A program that only prints writes to the page; a
program that uses the `web`, `webgl` and `webaudio` modules drives the DOM,
events, timers, storage, `fetch`, WebSocket, the 2D canvas, WebGL2 and Web Audio
directly.

```python
import web

def web_frame(t: float) -> None:
    "export: web_frame"          # called every animation frame
    web.set_text("clock", f"{t / 1000:.1f} s")

def main():
    web.request_frames()

main()
```

Two docstring markers connect the program with the page:

- `"export: name"` on a function makes it callable from JavaScript
  (`exports.name(...)`). Integers cross as numbers, strings as pointer and
  length.
- `"js: name"` on a function with no body declares a JavaScript function the
  page provides. Pass it in `start('app.wasm', { imports: ... })`.

In any other target, or in plain Python, the same program runs: the functions of
`web` fall back to a Python body that does nothing visible or imitates the
browser (storage is a dictionary, the clock is the system clock), so the program
can be tested anywhere.

Memory: the module frees what the program stops using. A frame that builds
temporary lists (a projection matrix, a formatted string) leaves nothing behind;
`tests/web_tests/09_frame_memoria.py` checks it. The collector runs when control
returns to JavaScript, at the end of an exported call, because WebAssembly code
cannot see the program's own locals while it runs.

Threads in the browser run on the spot (the main thread cannot block waiting for
another). In WASI on Node each `threading.Thread` is a Worker sharing the same
memory.

## WebAssembly with WASI

```console
$ zy build app.py --target wasi
$ node zy-out/run_wasi.mjs zy-out/program.wasm     # a small runner `zy` writes next to it
$ wasmtime zy-out/program.wasm                     # or any WASI runtime
$ zy run app.py --target wasi                      # builds and runs it with node
```

## Calling C

A function whose docstring is `"extern: symbol"` calls a native symbol; its body
is what a plain Python interpreter would run, so the file stays a valid Python
program. `zy bindgen lib.h -o lib.py` writes those declarations from a C header.
Link flags for a library go in a `build.zy` next to the program:

```
project = "myapp"
version = "0.1.0"

link:
  -lsqlite3
  -L/opt/lib
```

One flag or object file per line; relative paths are resolved against the
folder that holds the `build.zy`.

CPython extension modules (`.so` / `.pyd` files named like
`m.cpython-314-x86_64-linux-gnu.so`) next to the program are loaded through
Zython's implementation of the CPython C API; see [stdlib.md](stdlib.md).

## Building a library

`zy build --lib mylib.py` builds the program as a library that C (and any
language with a C foreign-function interface) can call: the functions marked
`@export` become C functions.

```python
@export
def add(a: int, b: int) -> int:
    return a + b

@export
def greet(name: str) -> str:
    return "hello, " + name
```

The build writes, in `zy-out/`:

- `libmylib.so` (`.dylib` on macOS, `.dll` on Windows), the shared library;
- `libmylib.a`, the static library;
- `mylib.h`, the C declarations of the exported functions.

Every parameter of an exported function needs a type annotation. At the C
boundary `int` is `int64_t`, `float` is `double`, `bool` is `bool` and `str`
is a NUL-terminated `const char *` (a returned string stays owned by the
library); the fixed-width types (`i32`, `u8`, `f32`, ...) keep their width.
The module code runs once, on the first call into the library, with
`__name__` set to the library's name, so an `if __name__ == "__main__":`
block does not run.

```c
#include "mylib.h"
int main(void) { return (int)add(2, 40); }
```

```
cc main.c -Izy-out -Lzy-out -lmylib     # or: cc main.c zy-out/libmylib.a
```

From Python, `ctypes.CDLL("zy-out/libmylib.so")` loads the same library.

## Building a CPython extension module

`zy build --pyext mymod.py` builds `zy-out/mymod.so` (`.pyd` on Windows), a
CPython extension module: `import mymod` in CPython loads it, and its
functions are the ones marked `@export`, with the same annotated types as for
`--lib`. The module code runs on import; an exception raised inside a
function reaches the Python caller as the same exception type
(`ValueError`, `ZeroDivisionError`, ...), and an argument of the wrong type
raises `TypeError`.

```
zy build --pyext fastmath.py
cd zy-out && python3 -c "import fastmath; print(fastmath.fib(90))"
```

With `setuptools`, a small `build_ext` builds the module with `zy` and puts it
where `pip install .` or `python setup.py build_ext --inplace` expect it:

```python
# setup.py
import os, shutil, subprocess
from setuptools import Extension, setup
from setuptools.command.build_ext import build_ext


class ZythonExtension(Extension):
    """An extension module written in Zython: `sources` is its .py file."""


class build_zython(build_ext):
    def build_extension(self, ext):
        if not isinstance(ext, ZythonExtension):
            return super().build_extension(ext)
        work = os.path.join(self.build_temp, ext.name)
        os.makedirs(work, exist_ok=True)
        subprocess.check_call(["zy", "build", "--pyext", os.path.abspath(ext.sources[0])], cwd=work)
        built = os.path.join(work, "zy-out", ext.name + (".pyd" if os.name == "nt" else ".so"))
        target = self.get_ext_fullpath(ext.name)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copyfile(built, target)


setup(
    name="fastmath",
    version="0.1.0",
    ext_modules=[ZythonExtension("fastmath", sources=["fastmath.py"])],
    cmdclass={"build_ext": build_zython},
)
```
