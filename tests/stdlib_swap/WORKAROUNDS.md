# Workarounds in Zython's own stdlib modules

Where an own module (the Python stand-in for a C module of CPython) is written in a form other than
CPython's because the compiler did not build the original form. Each entry: where it is, what the
compiler did (a reproduction in `.work/agent_stdlib/pending/` when there is one), and the form to put
back when the repro gives CPython's output (`.work/runpending.sh` prints `FIXED`).

Line numbers are those of the commit that wrote this file.

| File:line | What is written | Why (repro) | CPython's form to restore |
|---|---|---|---|
| `stdlib/_csv.py:321`, `:329`, `:331`, `:354`, `:360`, `:364`, `:366`, `:376`, `:389`, `:401`, `:403`, `:413`, and the call `:438` | The end of a line is the empty string `""`, tested with `c == ""` | With `c is None` (as `_csv.c`'s `EOL`) it builds, but `_process` rebinds its parameter in two branches (`if c is None: c = "\n"`) and that makes every `c is None` of the method wrong: the end of a line leaves the reader in `_EAT_CRNL` instead of `_START_RECORD` (`466_param_rebind_breaks_is_none.py`; in Debug it is `SystemError: attempt to use null value`) | `c is None` |
| `stdlib/_locale.py:255` | `if locale is not None and not isinstance(locale, str): raise TypeError(...)` at the top of `setlocale` | `locale.setlocale(LC_ALL, ("en_US", "UTF-8"))` specialized an own function with the tuple (`cannot box []const []const u8`). `435_locale_tuple_to_own_function.py` (FIXED with the roots compiler: the guard can stay, it is also what C does) | The guard is C's: `setlocale() argument 2 must be str or None, not <type>`; nothing to restore |
| `stdlib/_string.py:16` | `limit = (1 << 63) - 1` inside `_get_integer` | A module-level constant above 63 bits did not build (`unable to resolve comptime value`). `403_module_const_over_63_bits.py` | `_MAXSIZE = 9223372036854775807` at module level |
| `stdlib/_string.py` (`formatter_parser`, `_rest`) | Generators with lazy errors | An exception raised in a user iterator's `__next__` is not caught by the caller (`401_next_raises_in_for.py`): the lazy error is a generator's `raise`, which works | A class with `__iter__`/`__next__` (as C's `formatteriterator`) |
| `stdlib/_random.py:115-119` | `v.to_bytes(...)` and `int.from_bytes(raw[i * 4:i * 4 + 4], "little")` to split a seed into 32-bit words | `w = v & 0xFFFFFFFF` of a big int then `key.append(w)` raised `OverflowError: Python int too large to convert to C ssize_t`. `419_bigint_and_then_append.py` | `key.append(n & 0xFFFFFFFF); n >>= 32` |
| `stdlib/_random.py:86-88`, `:39`, `:97`, `:138` | `_seed_from_os()` instead of `seed(None)` | A parameter `x=None` specialized to `int` received `conv_as(ZyInt, null)`. `420_none_default_in_factory.py` | `self.seed(None)` |
| `stdlib/_random.py:42` | `def __init__(self, x=0)` (a no-op) | `random.Random.__init__` subclasses and `super().__init__(x)`: `__init__(self, *args, **kwargs)` did not build (`423_super_init_with_star_args.py`) | No `__init__` at all (the C type's `__new__` seeds) |
| `stdlib/_random.py:46-49`, `:194` | `_init_genrand` creates `self._mt`; `setstate` fills `new = [0] * _N` by index | The base class's `__new__` is not run for a subclass with its own `__init__` (`421_inherited_new_not_run.py`); a list built with `append` for the same attribute gave `ZyList(ZyAny)` vs `ZyList(ZyInt)` (`424_attr_assigned_lists_of_different_types.py`, FIXED) | `self._mt = [...]` in `__new__`; `new = []` + `append` |
| `stdlib/_random.py` (`setstate`) | No `isinstance(state, tuple)` check | `isinstance(tuple(lst) + (n,), tuple)` was False (`422_isinstance_tuple_of_concat.py`, FIXED) | `if not isinstance(state, tuple): raise TypeError("state vector must be a tuple")` |
| `stdlib/_operator.py:14-16`, `:31-48` | `_is_buffer` with three `isinstance`; `x = b""` / `y = b""` placeholders, then `bytes(a)` | `isinstance(x, bytearray)` is False for a bytearray reached dynamically (`442_isinstance_bytearray_dynamic.py`); the placeholders avoid an optional `x`; `x = memoryview(a)` for a buffer reached dynamically gives `len(x)` of type `ZyAny` (`expected type 'ZyInt', found 'ZyAny'`) | `_compare_digest` working on any buffer object (`memoryview(a)`) |
| `tools/stdlib_swap_usage/*.py` | `lambda: (f(...), 0)[1]` around calls that return `None` and raise | A lambda whose body is such a call does not let the caller catch the error (`439_lambda_of_void_call_raises.py`) | `lambda: f(...)` |

## Not workarounds, but differences from CPython

* `stdlib/_locale.py`: `setlocale` accepts a locale name when it is `C`, `POSIX`, `C.UTF-8`, or a
  directory of `/usr/lib/locale` / an entry of `locale-archive`; glibc asks the C library.
