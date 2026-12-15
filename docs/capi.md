# C libraries and CPython extensions

Zython programs can call C libraries directly, and they can load the compiled
extension modules written for CPython. Both are native calls: there is no
interpreter in between.

## Calling a C function

Declare the function in Python, with the C types in the annotations and its C
name in a docstring that starts with `extern:`. The body is what CPython runs
if it ever executes the file; under Zython the call goes straight to C.

```python
def strlen(s: str) -> u64:
    "extern: strlen"
    return len(s)

print(strlen("hello"))
```

Types at the C boundary:

| Annotation | C type |
|---|---|
| `i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64` | the integer of that width |
| `f32`, `f64` (or `float`) | `float`, `double` |
| `bool` | `bool` |
| `str` | `const char *` (a NUL-terminated copy is passed) |
| `bytes` | `const uint8_t *` |
| `bytearray` | `uint8_t *` (C can write into it) |
| `list[f32]`, `list[i32]`... and `math` arrays | a pointer to the elements |
| `ptr` | an opaque pointer (`void *`), for handles a library returns |
| `Callable[[i32, f32], i32]` | a C function pointer: pass a module-level Python function by name |
| `None` | `void` |

A class whose docstring is `"clayout"` has the memory layout of a C `struct`,
field by field, so it can be passed by pointer:

```python
class Vec3:
    "clayout"
    def __init__(self, x: f32, y: f32, z: f32):
        self.x = x
        self.y = y
        self.z = z
```

### Linking: `build.zy`

Libraries, include paths and object files go in a `build.zy` next to the
program, in its `link:` section:

```
link:
  -lSDL3
  -L/opt/homebrew/lib
  mylib.o
```

C and C++ sources can be compiled as part of the build:

```
link:
  -cflags
  -O2
  -Iinclude
  --
  src/*.c
```

### Generating the declarations: `zy bindgen`

For a whole library, let `zy bindgen` write the declarations from its header:

```sh
zy bindgen geo.h -o geo.py
```

It produces a module with the functions, constants (`#define` and enums) and
structs (as `clayout` classes). Functions whose signature has no direct
equivalent (variadic functions, structs passed by value) are listed at the end
of the file: call those through a small C wrapper.

## CPython extension modules

A compiled CPython extension (`name.cpython-314-x86_64-linux-gnu.so`, or
`.pyd` on Windows) placed next to your program, or on its import path, is
imported like any module:

```python
import zlib
print(zlib.crc32(b"hello"))
```

Zython implements the CPython C API, so the extension runs unchanged and
calls into Zython's objects. This covers:

- your own extensions, built the way setuptools builds them (against CPython's
  headers);
- platform wheels (`.whl`) installed from PyPI with `zy add pkg` into
  `zy_packages/`, including dotted C-API submodules (`from pkg._cext import ...`);
- extensions copied from a CPython 3.14 installation (its `lib-dynload`
  folder). Tested: `zlib`, `binascii`, `_struct`, `array`, `unicodedata`,
  `_csv`, `_heapq`, `_bisect`, `_statistics`, `_random`, `_md5`, `_sha2`,
  `_blake2`, `_bz2`, `fcntl`, `_tkinter`.

Arguments and results are converted at the boundary (ints, floats, strings,
bytes, lists, tuples, dicts, `None`, and your own objects, which the extension
sees as Python objects with their attributes and methods). Exceptions raised
in the extension arrive as Python exceptions that `try`/`except` catches.

## WebAssembly

On the web target, `"js: name"` declares a function implemented in
JavaScript, and `"export: name"` makes a Python function callable from
JavaScript. See [targets.md](targets.md).
