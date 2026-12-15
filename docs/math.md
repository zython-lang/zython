# math: numbers, arrays and the GPU

`import math` gives you everything CPython's `math` has, and on top of that
n-dimensional arrays, linear algebra, random numbers, 2D plotting (`math.plot`),
and automatic differentiation. Array expressions are compiled into fused
loops that use every CPU core and, when there is one, the GPU.

## Scalars

All of CPython's `math` works on ints and floats with CPython's results and
exceptions: `sqrt`, `cbrt`, `exp`, `exp2`, `log`, `log2`, `log10`, `log1p`, `expm1`, `pow`,
the trigonometric and hyperbolic functions and their inverses, `atan2`,
`hypot`, `dist`, `floor`, `ceil`, `trunc`, `fabs`, `copysign`, `fmod`,
`remainder`, `modf`, `frexp`, `ldexp`, `fsum`, `prod`, `sumprod`, `isqrt`, `gcd`, `lcm`,
`factorial`, `comb`, `perm`, `isclose`, `isfinite`, `isinf`, `isnan`,
`nextafter`, `ulp`, `degrees`, `radians`, `erf`, `erfc`, `gamma`, `lgamma`, and
the constants `pi`, `e`, `tau`, `inf`, `nan`.

```python
import math
print(math.sqrt(2), math.factorial(30), math.comb(10, 3))
math.sqrt(-1)          # ValueError: math domain error, as in CPython
```

Complex numbers and `cmath` are described in [stdlib.md](stdlib.md).

## Arrays

```python
import math

a = math.array([[1.0, 2.0], [3.0, 4.0]])
b = math.ones((2, 2))
print(a + b * 2)              # element-wise
print(a @ a)                  # matrix product
print(a.sum(), a.mean(axis=0), a.max(axis=1))
print(a[0], a[:, 1], a[a > 2])
```

**Creating:** `array`, `asarray`, `zeros`, `ones`, `full`, `empty`, `eye`,
`identity`, `arange`, `linspace`, `meshgrid`, `zeros_like`, `ones_like`,
`empty_like`, `copy`, `ascontiguousarray`, `bincount`, `fill_diagonal` (in place).

**Element types (`dtype`):** `float64` (the default for floats), `float32`,
`int64` (the default for ints), `int32`, `uint8`, `bool`. `a.astype(math.float32)`
converts. Integer arrays use 64-bit integers.

**Element-wise:** every arithmetic and comparison operator, with
broadcasting; `abs`, `sqrt`, `square`, `exp`, `exp2`, `expm1`, `log`, `log2`,
`log10`, `log1p`, `sin`, `cos`, `tan`, `arcsin`, `arccos`, `arctan`,
`arctan2`, `sinh`, `cosh`, `tanh`, `floor`, `ceil`, `trunc`, `rint`, `round`,
`sign`, `negative`, `power`, `hypot`, `maximum`, `minimum`, `clip`, `where`,
`isclose`, `deg2rad`, `rad2deg`.

**Reductions** (all take `axis=` and `keepdims=`): `sum`, `prod`, `mean`,
`std`, `var`, `min`, `max`, `amin`, `amax`, `argmin`, `argmax`, `median`,
`percentile`, `quantile`, `all`, `any`, `count_nonzero`, `cumsum`, `diff`.

**Shape:** `shape`, `ndim`, `size`, `reshape`, `ravel`, `flatten`,
`transpose` / `.T`, `concatenate`, `stack`, `vstack`, `hstack`, `tile`,
`repeat`, `flip`, `sort`, `argsort`, `unique`, `nonzero`, `argwhere`,
`tolist`, `item`.

**Indexing:** integers, slices with steps, negative indices, `a[i, j]`,
`a[:, 1]`, boolean masks (`a[a > 0]`), and assignment through any of them
(`a[a < 0] = 0`). Errors are CPython's (`IndexError`, `ValueError` for shapes
that do not broadcast).

**Planned:** some argument forms of `math.array(...)` and `math.ones_like(...)`,
as used by array code inside classes.

**Linear algebra:** `a @ b`, `dot`, `outer`, `trace`, and `math.linalg.det`,
`inv`, `solve`, `norm`.

## Random numbers

```python
rng = math.random.default_rng(42)
x = rng.normal(0.0, 1.0, 1000)
i = rng.integers(0, 10, size=5)
```

`math.random` has `default_rng` (with `random`, `integers`, `uniform`,
`normal`, `standard_normal`, `exponential`, `choice`, `shuffle`,
`permutation`) and the module-level `seed`, `rand`, `randn`, `randint`,
`random`, `uniform`, `normal`, `choice`, `shuffle`, `permutation`. For single
numbers, the `random` module behaves like CPython's.

## Automatic differentiation

Write a function with ordinary floats; `math.grad` gives its
derivative, computed exactly in reverse mode:

```python
import math

def f(x):
    return x * math.sin(x) + math.exp(x) / x

df = math.grad(f)                 # derivative with respect to the first argument
print(df(1.5))
value, slope = math.value_and_grad(f)(1.5)
```

The function needs no annotations and is written once: the compiler
specialises it for the values that carry derivatives.

Planned: `math.grad` over functions of `math` arrays.

## Plots

`math.plot` renders 2D figures (line, scatter, bar, histogram, subplots, titles,
labels, grids, legends) to PNG or SVG (`savefig`) and opens a native preview
window via `zython.window` on `show()` when a display server is available.

## The GPU

Array expressions run on the GPU when it pays off: big enough arrays, a
backend available, and for `float64` a GPU that computes doubles at a useful
speed. The backend is chosen when the program starts, in this order:

| Backend | Hardware | What it needs at run time |
|---|---|---|
| CUDA | NVIDIA | The NVIDIA driver (`libcuda`); no CUDA toolkit. `a @ b` uses cuBLAS when it is installed. |
| ROCm (HIP) | AMD | ROCm (`libamdhip64` and `libhiprtc`). The kernels are compiled for your GPU on the first run and cached in `~/.cache/zython`. |
| Metal | Apple | macOS (always present). `float64` stays on the CPU because Apple GPUs do not support doubles. |
| Vulkan | Any GPU with a Vulkan driver | The Vulkan loader. The dedicated GPU is preferred; software renderers are never used. |

Nothing is linked at build time: the same executable runs on a machine with
any of these, or with none, in which case everything runs on the CPU cores.
The results are the same either way.

Environment variables:

- `ZY_GPU=0` — never use the GPU.
- `ZY_GPU=1` — use it for small arrays too.
- `ZY_GPU=2` — report which backend was chosen and why.
- `ZY_GPU_BACKEND=cuda|hip|metal|vulkan|cpu` — force one.

Each dispatch is short (large arrays are split into chunks), so a long
computation never freezes the desktop. If the GPU stops responding, the
program prints a notice and continues on the CPU.

### Writing your own kernels

When an array expression is not enough, write the kernel yourself: a
function marked `@gpu.kernel` runs once per GPU thread, and a launch says
how many blocks of how many threads.

```python
import gpu
import math

@gpu.kernel
def saxpy(a, x, y, out):
    i = gpu.block.x * gpu.block.dim.x + gpu.thread.x
    if i < len(out):
        out[i] = a * x[i] + y[i]

x = math.arange(1_000_000).astype(math.float32)
y = math.ones(1_000_000, dtype=math.float32)
out = math.zeros(1_000_000, dtype=math.float32)
saxpy(2.0, x, y, out, grid=(len(out) + 255) // 256, block=256)
```

`grid=` and `block=` are a number or a tuple of up to three (`(16, 16)`).
Arguments are `math` arrays (one to three dimensions) and numbers; the
kernel writes its results into arrays. Inside a kernel:

| | |
|---|---|
| `gpu.thread.x`, `.y`, `.z` | this thread's position in its block |
| `gpu.block.x`, `.y`, `.z` | the block's position in the grid |
| `gpu.block.dim.x`, ... | threads per block |
| `gpu.grid.dim.x`, ... | blocks in the grid |
| `gpu.syncthreads()` | wait until every thread of the block gets here |
| `t = gpu.shared(math.float32, 256)` | memory shared by the block's threads (its size a number) |
| `gpu.atomic_add(a, i, v)` | add to `a[i]` atomically and return the old value; also `atomic_sub`, `atomic_min`, `atomic_max`, `atomic_exchange` |

A kernel computes: numbers (`int` is 64-bit, `float` takes the precision of
the kernel's arrays, so `float32` arrays compute in `float32`), the
functions of `math`, `abs`, `min`, `max`, `int`, `float`, `len(a)` and
`a.shape[k]`, elements `a[i]` and `a[i, j]` (negative indices count from
the end), `if`, `for ... in range(...)`, `while`, `break`, `continue` and
`return`. It can call the program's own functions whose body is
assignments and a final `return`; they are inlined. Anything else is a
compile error that says what cannot run on a GPU.

The kernel is compiled for every backend of the table above, and for the
CPU: with no GPU the same program runs its kernels on all cores (blocks in
parallel, the threads of a block as real threads when the kernel calls
`gpu.syncthreads()`), with the same results. `ZY_GPU=2` reports where each
kernel ran. `zy emit --gpu file.py` prints the code generated for each
backend.
