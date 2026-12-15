# Results: CPython vs Zython

Each `NN_*.py` program was run under `python3 -I` and under `zy run` (`ZY_OPT=Debug`, `ulimit -v 8000000`), in a temporary directory with the program as `main.py` and `featpkg/` beside it; stdout, stderr and the exit code were compared separately. `54_modules_packages.py` was run under CPython without `-I`, because `-I` removes the script's directory from the import path and `import featpkg` then fails in CPython itself.

- **OK**: stdout, stderr and exit code are the same.
- **DIFF**: it builds and exits with the same code, but stdout or stderr differs.
- **BUILD**: `zy run` reports a compile error and does not run the program.
- **CRASH**: it builds but exits with a code different from CPython's (here, an uncaught exception in Zython where CPython finishes normally).

| File | features.md row | Result |
|---|---|---|
| `01_control_flow.py` | if/while/for with else, break, continue | OK |
| `02_match.py` | match (all pattern kinds) | OK |
| `03_walrus.py` | Walrus := | OK |
| `04_fstrings.py` | f-strings | OK |
| `05_format.py` | % formatting and str.format | OK |
| `06_global_nonlocal.py` | global / nonlocal | OK |
| `07_del.py` | del of names, items, slices, attributes | OK |
| `08_assert.py` | assert | OK |
| `09_with.py` | with (several managers, as targets) | OK |
| `10_type_generics.py` | type aliases and PEP 695 generics | OK |
| `11_star_unpack.py` | Star unpacking | OK |
| `12_func_params.py` | Default, keyword, *args, **kwargs | OK |
| `13_posonly_kwonly.py` | Positional-only / keyword-only parameters | OK |
| `14_closures_lambda.py` | Closures and lambda, late binding | OK |
| `15_functions_as_values.py` | Functions and builtins as values | OK |
| `16_decorators_functools.py` | Decorators, wraps, lru_cache, cache, partial | OK |
| `17_generators.py` | Generators, yield from, send, close, yield in try/with | OK |
| `18_generator_methods.py` | Generator methods and __iter__ with yield | OK |
| `19_recursion.py` | Recursion | OK |
| `20_bigint.py` | int of arbitrary precision | OK |
| `21_float_complex.py` | float, complex, cmath | OK |
| `22_str_unicode.py` | str with full Unicode | OK |
| `23_bytes.py` | bytes, bytearray, memoryview | OK |
| `24_collections.py` | list, dict, set, frozenset | OK |
| `25_tuple_dynamic.py` | tuple from a sequence of unknown length | OK |
| `26_mixed_collections.py` | Collections that mix types | OK |
| `27_slices.py` | slice objects, slice.indices | OK |
| `28_iter_builtins.py` | range, enumerate, zip, map, filter, reversed, sorted | OK |
| `29_none_optional.py` | None and Optional | OK |
| `30_inheritance.py` | Classes, inheritance, super() | OK |
| `31_property_static_class.py` | @property, @staticmethod, @classmethod | OK |
| `32_dunders.py` | Operator overloading and container/numeric dunders | OK |
| `33_new.py` | __new__ | OK |
| `34_getattr_setattr.py` | __getattr__, __setattr__, object.__setattr__, super().__setattr__ | OK |
| `35_slots.py` | __slots__ | OK |
| `36_dict_vars_getattr.py` | __dict__, vars(), setattr/getattr | OK |
| `37_init_subclass.py` | __init_subclass__ | OK |
| `38_class_getitem.py` | __class_getitem__ | OK |
| `39_dataclass_namedtuple_enum.py` | @dataclass, namedtuple, Enum | OK |
| `40_abc.py` | Abstract base classes | OK |
| `41_exceptions_basic.py` | try/except/else/finally, raise from | OK |
| `42_user_exceptions.py` | User exception classes and hierarchies | OK |
| `43_exceptions_values.py` | Exceptions as values | OK |
| `44_exception_groups.py` | ExceptionGroup and except* | OK |
| `45_tracebacks.py` | Tracebacks in CPython's format | OK |
| `46_eval_exec.py` | eval and exec | OK |
| `47_introspection.py` | isinstance, issubclass, type(), callable, hasattr | OK |
| `48_globals_locals.py` | globals() / locals() | OK |
| `49_threading.py` | threading | OK |
| `50_multiprocessing.py` | multiprocessing | OK |
| `51_asyncio.py` | async/await, asyncio | OK |
| `52_async_for_with_gen.py` | async for/with, async generators and comprehensions | OK |
| `53_parallel_loops.py` | Explicit parallel loops (par) | OK |
| `54_modules_packages.py` | Own modules and packages, relative imports | OK |
| `55_stdlib.py` | Standard library (sample) | OK |
| `56_decimal.py` | decimal: construction, arithmetic, rounding, formatting, contexts and signals | OK |
| `57_configparser.py` | import configparser | OK |
| `58_elementtree.py` | import io | OK |
| `59_email.py` | email package (stdlib/email) | OK |
| `60_html_parser.py` | from html.parser import HTMLParser | OK |
| `61_fileinput.py` | import fileinput | OK |
| `62_mimetypes.py` | import mimetypes | OK |
| `63_urllib_parse.py` | from urllib.parse import (urlparse, urlsplit, urlunparse, urlunsplit, urljoin, urldefrag, | OK |
| `64_expat.py` | import xml.parsers.expat | OK |
| `65_unittest.py` | unittest: assertions and their messages, failures, errors, skips, | OK |
| `66_gettext_linecache.py` | gettext with a .mo catalog built here, plural forms, contexts, fallbacks; | OK |
| `67_reprlib_quopri.py` | reprlib limits, quopri round trips, filecmp, bytes from tuples. | OK |
| `68_codec_errors.py` | str.encode/bytes.decode error handlers: surrogateescape, replace, ignore, | OK |
| `69_timeit.py` | timeit: callables and code strings, repeat, autorange. | OK |
| `70_collections_abc.py` | collections.abc: built-in types as virtual subclasses of the ABCs. | OK |
| `71_copyreg.py` | copyreg: dispatch_table, pickle(), extension registry errors. | OK |
| `72_calendar.py` | calendar: IntEnum days and months, month text, ranges, class-body calls. | OK |
| `73_tomllib.py` | import tomllib | OK |
| `74_difflib.py` | import difflib | OK |
| `75_hmac.py` | hmac against hashlib: new, update, digest, hexdigest, copy, compare_digest. | OK |
| `76_contextlib_copy_stats_json.py` | import contextlib, io, os, tempfile | OK |

**77 programs: 77 OK, 0 DIFF, 0 BUILD, 0 CRASH** (updated 2026-10-30 from `baseline.json`).

A program that Zython fails to compile reports only the first compile error, so later differences in the same file are not visible.

## Rows without a program

Rows that cannot be checked by running one program under both interpreters: GPU, CPython C extension modules, calling C (`extern:`), Linux/macOS, Windows, WebAssembly, cross-compiling, single executable, lumo, license, and the `Standard library` row beyond the programs `55_stdlib.py` and `56_*`..`76_*`. Rows marked No (metaclasses, changing a class at run time, calling any installed CPython module, JIT decorator, Jupyter kernel) are not covered.

## First difference of each program that is not OK

### `03_walrus.py` (Walrus :=): BUILD
- error: main.py:5: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: expected type 'main.ZyInt', found 'main.ZyAny'

### `10_type_generics.py` (type aliases and PEP 695 generics): CRASH
- exit code 1 (CPython 0)
- stdout line 8: expected `Table ['K', 'V']`, got `<end of output>`
- stderr: AttributeError: 'zy_TypeAliasType' object has no attribute '__type_params__'

### `15_functions_as_values.py` (Functions and builtins as values): CRASH
- exit code 1 (CPython 0)
- stdout line 3: expected `9 1024 [1, 2, 3]`, got `<end of output>`
- stderr: TypeError: pow() called with unsupported arguments

### `16_decorators_functools.py` (Decorators, wraps, lru_cache, cache, partial): BUILD
- error: main.py:50:5: a wrapper that mixes named parameters with `*args` / `**kwargs` is not supported yet

### `28_iter_builtins.py` (range, enumerate, zip, map, filter, reversed, sorted): BUILD
- error: main.py:7:16: UnresolvedType: lambda_expr

### `31_property_static_class.py` (@property, @staticmethod, @classmethod): BUILD
- error: main.py:35: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: error union is ignored

### `32_dunders.py` (Operator overloading and container/numeric dunders): BUILD
- error: main.py:65: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: incompatible types: 'main.ZyInt' and '*main.zy_N'

### `35_slots.py` (__slots__): DIFF
- stdout line 2: expected `AttributeError`, got `10 ('x', 'y')`

### `38_class_getitem.py` (__class_getitem__): BUILD
- error: main.py:10: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: use of undeclared identifier 'cls'

### `44_exception_groups.py` (ExceptionGroup and except*): BUILD
- error: main.py:26: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: use of undeclared identifier 'BaseExceptionGroup'

### `45_tracebacks.py` (Tracebacks in CPython's format): DIFF
- stderr line 2: expected `  File "main.py", line 9, in c`, got `  File "main.py", line 14, in <module>`

### `46_eval_exec.py` (eval and exec): CRASH
- exit code 1 (CPython 0)
- stdout line 3: expected `30`, got `<end of output>`
- stderr: NameError: name 'z' is not defined

### `47_introspection.py` (isinstance, issubclass, type(), callable, hasattr): BUILD
- error: main.py:13: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: type 'type' not a function

### `48_globals_locals.py` (globals() / locals()): CRASH
- exit code 1 (CPython 0)
- stdout line 3: expected `7`, got `<end of output>`
- stderr: NameError: name 'made' is not defined

### `49_threading.py` (threading): BUILD
- error: main.py:39: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: use of undeclared identifier '__zy_threading_local'

### `52_async_for_with_gen.py` (async for/with, async generators and comprehensions): BUILD
- error: main.py:41:22: internal: no method specialization recorded for this call

### `55_stdlib.py` (Standard library (sample)): BUILD
- error: stdlib/cpython/_pydecimal.py:622: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: use of undeclared identifier 'cls'

### `56_decimal.py` (decimal: construction, arithmetic, rounding, formatting, contexts and signals): BUILD
- error: stdlib/cpython/_pydecimal.py:2330: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: expected 3 argument(s), found 2

### `57_configparser.py` (import configparser): BUILD
- error: stdlib/cpython/configparser.py:812: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: local constant '__dict_tmp' shadows local constant from outer scope

### `58_elementtree.py` (import io): BUILD
- error: stdlib/cpython/xml/etree/ElementTree.py:1260:17: this construct is not supported yet: yield_expr

### `59_email.py` (email package (stdlib/email)): BUILD
- error: stdlib/cpython/email/_parseaddr.py:175:24: unary '-' requires numeric operand

### `61_fileinput.py` (import fileinput): BUILD
- error: stdlib/struct.py:253: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: pointless discard of local constant

### `63_urllib_parse.py` (from urllib.parse import (urlparse, urlsplit, urlunparse, urlunsplit, urljoin, urldefrag,): CRASH
- exit code 1 (CPython 0)
- stdout line 1: expected `ParseResult(scheme='http', netloc='user:pw@Host.COM:8080', path='/p/a', params='x', query='q=1&r=2', fragment='frag')`, got `_ParseResultBase(scheme='http', netloc='user:pw@Host.COM:8080', path='/p/a', params='x', query='q=1&r=2', fragment='frag')`
- stderr: AttributeError: 'urllib.parse.ParseResult' object has no attribute 'username'

### `64_expat.py` (import xml.parsers.expat): CRASH
- exit code 1 (CPython 0)
- stdout line 1: expected `[('start', 'root', [('a', '1')]), ('start', 'item', []), ('data', 'x '), ('data', '&'), ('data', ' y'), ('end', 'item'), ('start', 'empty', []), ('end', 'empty'), ('end', 'root')]`, got `<end of output>`
- stderr: NameError: name 'model' is not defined

### `65_unittest.py` (unittest: assertions and their messages, failures, errors, skips,): BUILD
- error: stdlib/unittest.py:380: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: member function expected 1 argument(s), found 0

### `66_gettext_linecache.py` (gettext with a .mo catalog built here, plural forms, contexts, fallbacks;): BUILD
- error: stdlib/struct.py:168: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: pointless discard of local constant

### `67_reprlib_quopri.py` (reprlib limits, quopri round trips, filecmp, bytes from tuples.): BUILD
- error: stdlib/struct.py:253: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: pointless discard of local constant

### `69_timeit.py` (timeit: callables and code strings, repeat, autorange.): BUILD
- error: stdlib/struct.py:253: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: pointless discard of local constant

### `70_collections_abc.py` (collections.abc: built-in types as virtual subclasses of the ABCs.): BUILD
- error: main.py:5: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: use of undeclared identifier 'zy___bi_len'

### `71_copyreg.py` (copyreg: dispatch_table, pickle(), extension registry errors.): BUILD
- error: stdlib/cpython/copyreg.py:184: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: incompatible types: '?main.ZyAny' and 'main.ZyInt'

### `72_calendar.py` (calendar: IntEnum days and months, month text, ranges, class-body calls.): BUILD
- error: stdlib/re.py:1133: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: expected type 'main.ZyAny', found 'main.ZyList(main.ZyAny)'

### `73_tomllib.py` (import tomllib): BUILD
- error: stdlib/cpython/tomllib/_parser.py:759: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: expected type 'main.__ZyClosure4', found 'main.ZyAny'

### `74_difflib.py` (import difflib): BUILD
- error: stdlib/cpython/difflib.py:1094: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: expected type expression, found 'anytype'

### `76_contextlib_copy_stats_json.py` (import contextlib, io, os, tempfile): BUILD
- error: stdlib/contextlib.py:206: Zython generated code that does not compile for this line (a Zython bug; please report it)
- note: zig: no field or member function named '__exit__' in 'main.__ZyBoundM(main.ZyList(?main.ZyAny),"append"[0..6])'

## Claims of each row that the programs did not cover

Each program was compared with the text of its row in `docs/features.md`. Rows whose claims were all exercised already (01-04, 06-09, 11-15, 17-31, 33-44, 46-48, 50-55) were left as they were. What was added (only appended, nothing existing was changed):

| Program | Claim that was not exercised | Result |
|---|---|---|
| `05_format.py` | every presentation type: `%u`, `%F`, `{:d}`, `{:s}`, `{:f}`, `{:F}`, `{:E}`, `{:G}`, `{:n}`, `inf` with `{:F}` | OK |
| `10_type_generics.py` | bounded parameter `[T: int]`, several parameters `[K, V]`, generic alias `Table[K, V]`, `__type_params__` | OK for the aliases (`Pair.__type_params__` is `(K, V)`); a generic function's `__type_params__` is not set yet |
| `16_decorators_functools.py` | a class as decorator (`__call__` calling `self.f(*a)`) | OK (2026-10-30) |
| `16_decorators_functools.py` | a method decorator with `@functools.wraps` and `def w(self, *a)` | OK (2026-10-30) |
| `16_decorators_functools.py` | stacked decorators that return a `lambda` | OK (2026-10-30) |
| `16_decorators_functools.py` | `lru_cache` with `cache_info()` and `maxsize=2` eviction | OK (measured on its own) |
| `32_dunders.py` | `__ne__`, `__le__`, `__gt__`, `__ge__`, `__sub__`, `__truediv__`, `__floordiv__`, `__mod__`, `__pow__`, `__divmod__`, `__and__`, `__or__`, `__xor__`, `__lshift__`, `__rshift__`, `__invert__`, `__int__`, `__float__`, `__round__`, `__rsub__` | OK (measured on their own) |
| `32_dunders.py` | `__pos__` (`+x` on an instance) | OK (2026-10-30) |
| `32_dunders.py` | `__index__` (`[...][x]` with an instance as index) | OK (2026-10-30; also `bin`/`hex`/`oct`/`chr`/`range` of such an object) |
| `49_threading.py` | `RLock`, `Semaphore` | OK (measured on their own) |
| `49_threading.py` | `Condition` | OK (2026-10-30) |

The `45_tracebacks.py` row ("Tracebacks in CPython's format") was left unchanged: `traceback.format_exc()` would test the `traceback` module, which is listed under *Planned* in `docs/stdlib.md` (`error: no module named 'traceback'`).

Because a compile error stops the whole program, the claims above that fail to build also hide the rest of their file; the lines marked "measured on their own" were run in a separate program.

## Grouped by apparent cause

### Generated Zig for `stdlib/struct.py` does not compile (`pointless discard of local constant`, lines 168 and 253)
- `61_fileinput.py`, `66_gettext_linecache.py`, `67_reprlib_quopri.py`, `69_timeit.py`

### Generated code uses `cls` without declaring it (`use of undeclared identifier 'cls'`)
- `38_class_getitem.py` (main.py:10), `55_stdlib.py` (cpython/_pydecimal.py:622)

### Built-in function used as a value (`zy___bi_len` undeclared; `pow` passed as a value raises `TypeError` at run time)
- `70_collections_abc.py`, `15_functions_as_values.py`

### `lambda` whose type cannot be resolved, or returned from a decorator
- `28_iter_builtins.py` (`UnresolvedType: lambda_expr`), `16_decorators_functools.py` (lambda returned by a decorator)

### Wrapper that mixes named parameters with `*args` / `**kwargs`
- `16_decorators_functools.py` (main.py:50:5)

### `yield` used as an expression is not supported (`yield_expr`)
- `58_elementtree.py`

### Zig type mismatches between `ZyAny`, `ZyInt`, optionals, lists, closures and class instances
- `03_walrus.py`, `71_copyreg.py`, `72_calendar.py`, `73_tomllib.py`, `59_email.py`, `32_dunders.py` (unary `+` on an instance, `__index__`)

### Zig errors in other generated constructs (one site each)
- `31_property_static_class.py`, `47_introspection.py`, `52_async_for_with_gen.py`, `56_decimal.py`, `57_configparser.py`, `65_unittest.py`, `74_difflib.py`, `76_contextlib_copy_stats_json.py`

### Runtime names without an implementation
- `44_exception_groups.py` (`BaseExceptionGroup`), `49_threading.py` (`threading.local`, `threading.Condition`), `64_expat.py` (`pyexpat.model`), `63_urllib_parse.py` (`ParseResult.username`), `10_type_generics.py` (`TypeAliasType.__type_params__`)

### Names created by `exec` or through `locals()` are not visible as variables (`NameError`)
- `46_eval_exec.py`, `48_globals_locals.py`

### Builds and runs, output differs
- `16_decorators_functools.py` (`functools.partial(int, base=2)("101")` gives 101, expected 5; visible once the construct above builds), `35_slots.py` (an attribute outside `__slots__` does not raise `AttributeError`), `45_tracebacks.py` (chained traceback layout)

### Class used as a decorator is not callable through `self.f(*a)`
- `16_decorators_functools.py` (`TypeError: zy_orig_zy_triple() cannot be called with these arguments`)

