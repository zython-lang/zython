# Low-level code: `zython.lowlevel`

`zython.lowlevel` gives a Zython program direct access to memory: typed
pointers, machine types, buffers in the stack frame. It is the layer drivers,
kernels and tight numeric loops are written on. Nothing in it is checked:
reading past a buffer or using a freed pointer is undefined, as in C.

```python
from zython.lowlevel import Ptr, addr, sizeof, prefetch, wrap, u8, i32

p = Ptr[float](1000)          # 1000 zeroed doubles, outside the collector
for i in range(1000):
    p[i] = i * 0.5
q = p + 10                    # moves by elements
print(q[0], q - p)            # 5.0 10
p.free()
```

## Pointers

| Expression | Meaning |
|---|---|
| `Ptr[T](n)` | `n` zeroed elements of `T`, reserved outside the collector |
| `Ptr[T]()` | the null pointer |
| `Ptr[T](q)` | the address of pointer `q`, seen as `T` (reinterpret) |
| `Ptr[T].at(address)` | the memory at a numeric address (`Ptr[u8].at(0xB8000)`) |
| `Ptr[T].stack(N)` | `N` zeroed elements in the current frame (`buf = Ptr[T].stack(N)`, `N` a number); valid while the block runs. `Ptr[T].stack(N, zero=False)` leaves them as they are, as a C array without an initializer (write before reading) |
| `addr(x)` | the address of a variable or a field; `x` needs a machine type (`x: i64 = 0`) |
| `p[i]`, `p[i] = v` | read and write element `i` (negative `i` reads before `p`) |
| `p + k`, `p - k` | the pointer `k` elements further / back |
| `p - q` | the distance in elements |
| `p == q`, `if p:` | same address; not null |
| `p.address()` | the address as an `int` |
| `p.free()`, `free(p)` | release what `Ptr[T](n)` reserved |
| `prefetch(p)` | a hint that `p[0]` will be read soon |
| `sizeof(T)` | the size of `T` in bytes |

`T` is a machine type (`i8` … `i64`, `u8` … `u64`, `f32`, `f64`, `bool`) or
`int`/`float`, which in a pointer mean `i64`/`f64`. Reading an element gives
a Python `int` or `float`; writing one stores its low bits, as a C cast would.
The machine types can be imported from `zython.lowlevel` by name, so the same
program also runs under CPython with the reference implementation in
`tests/pyref` (everything but `addr`).

Pointers go in annotations like any type: `def fill(p: Ptr[f32], n: int)`.

`@noalias` on a function is C's `restrict`: while it runs, the memory its
`Ptr` parameters reach is reached through no other parameter, so its loops
need no checks for overlapping buffers and vectorize as C's do.
`@noalias("out", "tmp")` makes the promise for those parameters only. It is a
promise, not a check: passing two pointers that overlap to such a function
gives wrong results, as in C. (The promise is passed on for the first 32
parameters.)

```python
from zython.lowlevel import Ptr, f32, noalias

@noalias
def axpy(n: int, k: f32, x: Ptr[f32], y: Ptr[f32]):
    for i in range(n):
        y[i] += k * x[i]
```

## Machine integers

`i8` … `i64`, `u8` … `u64`, `i128`, and any width with `Int[N]` / `UInt[N]`
(or `i24`, `u3`...) are integers of the machine. Arithmetic on them is
Python's: `x + 10` with `x: u8 = 250` is 260. Storing a value in one checks
that it fits (`y: u8 = 260` raises `OverflowError`, which `except` catches).
`wrap(u8, v)` keeps the low bits instead, as a C cast does
(`wrap(u8, 260)` is 4, `wrap(i8, 200)` is -56).

## Inline assembly

```python
from zython.lowlevel import asm, u64, u32

def add1(x: u64) -> int:
    return asm[u64]("mov %[a], %[ret]\n add $1, %[ret]", a=x)

lo = asm[u32]("rdtsc", out="={eax}", clobbers="edx")
asm("pause")
```

`asm[T](template, name=value, ...)` runs the assembly in `template` (AT&T
syntax on x86) and gives the value it leaves in `%[ret]`, of machine type `T`,
as a Python `int` or `float` (its register is none of the inputs', so the
template may write it before reading them); `asm(template, ...)` has no result. Each keyword
argument is an input register `%[name]`; `name=("{rdi}", value)` fixes the
register. `out="={eax}"` fixes the output register and
`clobbers="rdx,memory"` lists what the code changes besides its output. The
block is always kept in place (`volatile`). A program that uses `asm` is
compiled with LLVM, also in debug builds.

## SIMD vectors

```python
from zython.lowlevel import Vec, Ptr, select, f32

a = Vec[f32, 8](list(range(8)))   # 8 lanes from a list
b = Vec[f32, 8](0.5)              # every lane 0.5
c = a * b + 1.0                   # lane by lane; scalars go to every lane
print(c.sum(), c.max())           # horizontal reductions
m = a > 3.0                       # a mask: Vec[bool, 8]
print(select(m, a, b))            # a where the mask is true, b elsewhere
```

| Expression | Meaning |
|---|---|
| `Vec[T, N](x)` | N lanes of machine type `T`: every lane `x`, or the first N items of a list, or another vector converted |
| `Vec[T, N].load(p)` / `v.store(p)` | N elements from / into a `Ptr` |
| `Vec[T, N].load_bytes(buf, offset)` / `v.store_bytes(buf, offset)` | unaligned N-lane load from `bytes`/`bytearray` or store into `bytearray` at byte offset `offset` |
| `v + w`, `-`, `*`, `/`, `//`, `%`, `&`, `\|`, `^` | lane by lane (`/` on integer lanes truncates) |
| `v < w`, `<=`, `>`, `>=`, `==`, `!=` | a mask (`Vec[bool, N]`) |
| `v.sum()`, `v.min()`, `v.max()` | horizontal reductions |
| `m.any()`, `m.all()` | whether some / every lane of a mask is true |
| `select(m, a, b)` | per lane, `a` where `m` is true and `b` elsewhere |
| `v.add_sat(w)`, `v.sub_sat(w)` | saturating arithmetic (integer lanes) |
| `v.abs()`, `v.sqrt()`, `v.floor()`, `v.ceil()` | lane by lane |
| `v[i]`, `v.tolist()` | one lane, all lanes as a list |

A vector maps to the machine's SIMD registers (`@Vector` in Zig): the lanes
of `f32` × 8 are one AVX register. A sum of floating-point lanes adds them in
the order the hardware prefers, which can round differently from a sequential
`sum()` in the last bit.

## Compile-time parameters and unrolled loops

```python
from zython.lowlevel import Static, static_range

def power(x: float, n: Static[int]) -> float:
    r = 1.0
    for i in static_range(n):     # unrolled: n multiplications in a row
        r *= x
    return r

power(2.0, 10)                    # an instance of power for n = 10
```

A parameter annotated `Static[T]` is known when compiling: each value it is
called with gets its own instance of the function, an `if` on it is decided
then (the other branch is not compiled), and `static_range(n)` /
`static_range(a, b)` unrolls the loop. The argument has to be a constant (or
another `Static` parameter); a value only known when running is a compile
error.

## Thread-local variables

```python
from zython.lowlevel import Ptr, ThreadLocal, i64, u8

hits: ThreadLocal[i64] = 0
cache: ThreadLocal[Ptr[u8]] = Ptr[u8]()
```

A module variable annotated `ThreadLocal[T]` has one copy per thread, as
C's `_Thread_local`: every thread (one of `threading`, a worker of a `@par`
loop) starts with the value written, which has to be known when compiling
(a number, a null `Ptr`), and what a thread stores in it only that thread
sees. In CPython it is an ordinary variable.

## `bare`: the machine itself

Only in programs built with `--target <arch>-freestanding` (see
[targets](targets.md)). Addresses are integers or `Ptr` values.

| Module | Functions |
|---|---|
| `bare.mem` | `read8/16/32/64(addr)`, `write8/16/32/64(addr, value)` (volatile: each access happens, in order, with its width), `copy(dst, src, n)`, `fill(dst, byte, n)` |
| `bare.cpu` | `halt()`, `wait()` (until an interrupt), `pause()`, `cli()`, `sti()`, `cycles()`, `cache_flush(addr)`; on x86 `outb/outw/outl(port, v)`, `inb/inw/inl(port)`, `rdmsr(msr)`, `wrmsr(msr, v)`, `read_cr3()`, `write_cr3(v)`, `invlpg(addr)`, `cache_flush_all()`; on aarch64 `current_el()`, `read_sctlr()`, `write_sctlr(v)`; on riscv `read_satp()`, `write_satp(v)` |
| `bare.atomic` | on a `Ptr`: `load`, `store`, `fetch_add`, `fetch_sub`, `fetch_or`, `fetch_and`, `exchange` (each with `order="relaxed"`/`"acquire"`/`"release"`/`"acq_rel"`/`"seq_cst"`), `cas(p, expected, new)`, `spin_lock`, `spin_unlock`, seqlocks (`seq_write_begin/end`, `seq_read_begin`, `seq_read_retry`); `fence()` |
| `bare.irq` | `@handler` / `@handler(error_code=True)` functions taking the interrupt frame (`Ptr[u64]`: rip, cs, rflags, rsp, ss), `address(handler)`, `set_gate(idt, vector, address)`, `load_idt(idt, entries)`, `enable()`, `disable()` (x86-64) |
| `bare.alloc` | `Arena(base, size)` (`alloc(n, align)`, `reset()`), `Pages(base, count, page_size)` (`alloc_page()`, `free_page(a)`), `Slab(base, size, obj_size)` (`alloc()`, `free(a)`), `set_heap(base, size)`, `heap_used()`, `@noalloc` |
| `bare.boot` | `uefi_print(s)`, `uefi_wait_key()` (UEFI applications), `multiboot2_header(...)`, `limine_header(...)`, `@section(".name")` for a function; `linker_script = "file.ld"` in build.zy |
| `bare.cap` | `mint(id, rights)` → a `Cap`; `c.rights()`, `c.has(r)`, `c.derive(mask)` (only drops rights), `c.same(other)` |
| `bare.layout` | `@c_layout`, `@packed` and `@c_union` classes, `sizeof(C)`, `offsetof(C, "field")` (also in programs with an operating system) |

```python
import bare.mem as mem

UART = 0x09000000          # QEMU's virt board

def puts(s: str):
    for ch in s:
        mem.write8(UART, ord(ch))
```

### Fixed layouts

```python
from zython.lowlevel import Ptr, u8, u16, u32
from bare.layout import packed, c_layout, offsetof

@c_layout                  # the layout a C compiler gives it
class Header:
    magic: u32
    kind: u8
    size: u16

@packed                    # no padding: u1, u3... are bit fields
class PageFlags:
    present: u1
    writable: u1
    user: u1
    rest: u5

h = Ptr[Header](buf)       # the structure over some memory
h[0].magic = 0xCAFEBABE
print(offsetof(Header, "size"), h[0].kind)
```

The fields are the class's annotations, in order. Such a class is used
through a `Ptr` (a view of memory: a device's registers, a disk block, a
network header); `sizeof` and `offsetof` give its size and a field's offset
in bytes.

### Interrupts

```python
from zython.lowlevel import Ptr, u64
import bare.irq as irq

ticks = 0

@irq.handler
def on_timer(frame: Ptr[u64]):     # frame[0] is the interrupted rip
    global ticks
    ticks += 1

idt = Ptr[u64].static(512)          # 256 gates of 16 bytes, for the whole run
irq.set_gate(idt, 32, irq.address(on_timer))
irq.load_idt(idt, 256)
irq.enable()
```

A handler runs with the registers of the interrupted code saved and returns
with `iretq`. Inside one, waiting for a lock (`spin_lock`) is a compile
error: the interrupted code may hold it. `Ptr[T].static(N)` gives memory in
the program's data that lasts as long as it runs; in Zython Core there is no
heap, so `Ptr[T](n)` is a compile error there.

### Memory in Zython Core

Objects and strings come from a heap that only grows: 1 MiB in the program's
data by default, or the region `bare.alloc.set_heap(base, size)` gives (the
memory map the boot loader reports). Memory that has to be given back goes
through an allocator of `bare.alloc` over a region the program owns:

```python
from zython.lowlevel import Ptr, u8
from bare.alloc import Arena, Pages, Slab, noalloc

region = Ptr[u8].static(1 << 20)
pages = Pages(region.address(), 256)       # 4 KiB pages, a bitmap inside
frame = pages.alloc_page()
pages.free_page(frame)

@noalloc                                   # a compile error if it reserves
def checksum(p: Ptr[u8], n: int) -> int:
    s = 0
    for i in range(n):
        s += p[i]
    return s
```

## Where unsafe code may go

In a project with a `build.zy`, an `unsafe:` section lists the modules (file
names without `.py`/`.zy`; `name*` matches a prefix) that may import `bare` or
`zython.lowlevel`. Any other module that does stops with a
`ModuleNotFoundError` that names the module when the import runs (reporting it
at build time is planned), so the unsafe part of a program stays small and
known:

```
project = "kernel"

unsafe:
    boot
    drivers*
```

Without an `unsafe:` section every module may. `bare.layout` is not unsafe
by itself and is allowed everywhere.

## Bounds-check elimination (`@checkfree` and `zy check --bce`)

The compiler runs a difference-constraint bounds-check elimination pass across
indexed loops (`for i in range(len(xs)):`, `0 <= i < len(xs)`, slice bounds).
`zy check --bce file.py` reports every eliminated and kept index check, and
`@checkfree` (from `zython.lowlevel`) asserts at compile time that no runtime
bounds checks remain inside the decorated function.

## Runtime checks per module

An optimized build trusts the code: Zig's runtime checks (array bounds,
integer overflow of machine types, null pointers) are off. `zy build
--safe=drivers,parser` keeps them on in those modules only, and `--safe` in
every module; a failed check stops the program with its message. The modules
not listed keep the optimized code.

## Capabilities

A `Cap` (from `bare.cap`) is the right to use one object, with a set of
rights. It has no numeric value: `int(cap)`, `hex(cap)`, `hash(cap)` or a
`Ptr` made from one are compile errors, so a capability cannot be forged from
a number or read out of one. Only an unsafe module (see `unsafe:`) can `mint`
one; everyone else receives them, narrows them with `derive` and checks them
with `has`.

Planned: a complete freestanding program that uses `bare.cap`.
