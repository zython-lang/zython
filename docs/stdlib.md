# Standard library

A module is either **native** (built into the compiler and its runtime, so it
costs nothing to import), **written in Python** (a file in `stdlib/` that is
compiled together with your program, like your own modules) or **taken from
CPython** (a file of CPython 3.14's own standard library, shipped unchanged in
`stdlib/cpython/` and compiled the same way). All three behave like
CPython's: the same results, the same exceptions and the same output. Using a
member that a module does not have raises `AttributeError` when the program
runs, as in CPython, with the same message.

## Native modules

| Module | What is there |
|---|---|
| `math` | The scalar functions and constants `acos`, `acosh`, `asin`, `asinh`, `atan`, `atan2`, `atanh`, `cbrt`, `ceil`, `comb`, `copysign`, `cos`, `cosh`, `degrees`, `dist`, `e`, `erf`, `erfc`, `exp`, `exp2`, `expm1`, `fabs`, `factorial`, `floor`, `fmod`, `frexp`, `fsum`, `gamma`, `gcd`, `hypot`, `inf`, `isclose`, `isfinite`, `isinf`, `isnan`, `isqrt`, `lcm`, `ldexp`, `lgamma`, `log`, `log10`, `log1p`, `log2`, `modf`, `nan`, `nextafter`, `perm`, `pi`, `pow`, `prod`, `radians`, `remainder`, `sin`, `sinh`, `sqrt`, `sumprod`, `tan`, `tanh`, `tau`, `trunc`, `ulp`, plus n-dimensional arrays: vectorised arithmetic, reductions with `axis`, indexing, slicing and masks, `@`, `math.linalg`, `math.random`, `math.plot` (2D plots saved as PNG/SVG or displayed via `zython.window`) and `math.grad` (automatic differentiation of float functions). Planned: `math.grad` over arrays. Array work runs on the GPU when one is available (CUDA, ROCm, Metal or Vulkan) and on all CPU cores otherwise. See [math.md](math.md). |
| `random` | `seed`, `random`, `uniform`, `randint`, `randrange`, `choice`, `choices`, `sample`, `shuffle`, `getrandbits`, `gauss`, `normalvariate`, `lognormvariate`, `expovariate`, `triangular`. Sequences for a given seed come from Zython's own generator. |
| `time` | `time`, `time_ns`, `monotonic`, `perf_counter`, `sleep`, `localtime`, `gmtime`, `mktime`, `strftime`, `asctime`, `ctime`, `timezone`; the time tuples returned by `localtime` and `gmtime` have their fields and indexing. |
| `sys` | `argv`, `exit`, `platform`, `byteorder`, `version`, `version_info`, `hexversion`, `api_version`, `maxsize`, `maxunicode`, `path`, `modules`, `executable`, `prefix`, `base_prefix`, `exec_prefix`, `base_exec_prefix`, `platlibdir`, `flags`, `float_info`, `float_repr_style`, `hash_info`, `int_info`, `dont_write_bytecode`, `monitoring`, `stdin`, `stdout`, `stderr`, `getrecursionlimit`, `setrecursionlimit`, `get_int_max_str_digits`, `set_int_max_str_digits`, `getfilesystemencoding`, `getfilesystemencodeerrors`, `intern`. |
| files (`open`) | Every mode (`r w a x`, `+`, `b`), `read(n)`, `readline`, `readlines`, iteration, `write`, `writelines`, `seek`, `tell`, `truncate`, `flush`, `close`, `closed`, `name`, `mode`, universal newlines and `with`. |
| `os`, `os.path` | `os`: `getcwd`, `getcwdb`, `chdir`, `listdir`, `scandir`, `mkdir`, `makedirs`, `remove`, `unlink`, `rmdir`, `rename`, `replace`, `walk`, `stat`, `lstat`, `fstat`, `chmod`, `open`, `close`, `read`, `write`, `fdopen`, `isatty`, `DirEntry`, the `O_*` flags (`O_RDONLY`, `O_WRONLY`, `O_RDWR`, `O_APPEND`, `O_CREAT`, `O_EXCL`, `O_TRUNC`, `O_NONBLOCK`), `SEEK_SET`, `SEEK_CUR`, `SEEK_END`, `fspath`, `fsencode`, `fsdecode`, `getenv`, `environ`, `system`, `strerror`, `cpu_count`, `urandom`, `getpid`, `getppid`, `getuid`, `geteuid`, `getgid`, `getegid`, `fork`, `wait`, `waitpid`, `register_at_fork`, `_exit`, `name`, `sep`, `pathsep`, `extsep`, `curdir`, `pardir`, `linesep`, `devnull`; `os.path`: `join`, `split`, `splitext`, `splitdrive`, `splitroot`, `basename`, `dirname`, `exists`, `lexists`, `isfile`, `isdir`, `islink`, `ismount`, `isabs`, `isjunction`, `isdevdrive`, `abspath`, `normpath`, `normcase`, `realpath`, `relpath`, `commonpath`, `commonprefix`, `expanduser`, `expandvars`, `getsize`, `getatime`, `getmtime`, `getctime`, `samefile`, `sameopenfile`, `samestat`, `supports_unicode_filenames` and the separator constants. Errors are CPython's (`FileNotFoundError: [Errno 2] No such file or directory: 'x'`). |
| `json` | `loads`, `load`, `dumps`, `dump` (with `indent`, `sort_keys`, `separators`, `ensure_ascii`), integer, float and `None` keys, big integers, `inf` and `nan`, `bytes` input, and `JSONDecodeError` with `msg`, `pos`, `lineno` and `colno`. |
| `hashlib` | `md5`, `sha1`, `sha224`, `sha256`, `sha384`, `sha512`, `sha3_224`, `sha3_256`, `sha3_384`, `sha3_512`, `shake_128`, `shake_256`, `blake2b`, `blake2s`, `new`, `file_digest`, `algorithms_available`, `algorithms_guaranteed`: `update`, `digest`, `hexdigest`, `copy`, `digest_size`, `block_size`, `name`. |
| `secrets` | `randbelow`, `token_hex`, `choice`. |
| `copy` | `copy`, `deepcopy`, `replace` and `Error`; `copy` and `deepcopy` of user objects, lists, dicts and tuples. |
| `collections.abc` | The abstract classes, with the built-in types as their virtual subclasses (`isinstance({}, Mapping)`). |
| `collections` | `deque` (with `maxlen`, `append`, `appendleft`, `extend`, `extendleft`, `pop`, `popleft`, `rotate`, `insert`, `remove`, `index`, `count`, `reverse` and slicing operations), `Counter` (`most_common`, `elements`, `total`, `update`, `subtract`, `+ - & |`), `defaultdict`, `ChainMap` (`maps`, `parents`, `new_child`, deletion), `OrderedDict` (`move_to_end`, `popitem(last=)`, `reversed`) and `namedtuple` (defaults, `rename`, `_asdict`, `_replace`, `_fields`). |
| `dataclasses` | `@dataclass` (with `frozen`, `order`, `eq`, `repr`, `init`), `field` (`default`, `default_factory`, `init`, `repr`, `compare`, `kw_only`), `asdict`, `astuple`, `fields`, `replace`, `is_dataclass`, `FrozenInstanceError`. |
| `logging` | The levels (`DEBUG` ... `CRITICAL`, `NOTSET`, `FATAL`, `WARN`), `basicConfig`, `getLogger`, `Logger`, `LoggerAdapter`, `Handler`, `StreamHandler`, `FileHandler`, `NullHandler`, `Formatter`, `Filter`, `LogRecord`, `makeLogRecord`, `debug`, `info`, `warning`, `warn`, `error`, `exception`, `critical`, `fatal`, `log`, `disable`, `shutdown`, `addLevelName`, `getLevelName`, `getLevelNamesMapping`, `getLoggerClass`, `captureWarnings`, `BASIC_FORMAT`, `lastResort`, `raiseExceptions`. |
| `threading`, `queue` | `Thread`, `Lock`, `RLock`, `Semaphore`, `BoundedSemaphore`, `Condition`, `Event`, `Barrier`, `active_count`, `current_thread`, `main_thread`, `get_ident`; `Queue` (`put`, `get`, `get_nowait`, `qsize`, `empty`, with a lock-free SPSC ring fast path when statically proven single-producer/single-consumer), `SimpleQueue`, `LifoQueue`, `PriorityQueue`, `Empty`, `Full`. Zython has a real GIL; threads that only compute run in parallel without it. See [concurrency.md](concurrency.md). |
| `multiprocessing` | `Process`, `Pool`, `Queue`, `SimpleQueue`, `Pipe`, `cpu_count`, on real processes. |
| `subprocess` | `run`, `Popen`, `call`, `check_call`, `check_output`, `getoutput`, `PIPE`, `STDOUT`, `DEVNULL`, `CalledProcessError`, `SubprocessError`, `TimeoutExpired`. Children that are Python or Zython programs run inside the executable, without starting another interpreter. |
| `requests` | HTTP and HTTPS clients: `get`, `post`, `put`, `delete`, `head`. |
| `asyncio` | `run`, `gather`, `sleep`, `create_task`, `wait_for`, `Queue`, `LifoQueue`, `PriorityQueue`, `QueueFull`, `QueueEmpty`, `Event`, `Lock`, `Semaphore`, `BoundedSemaphore`, `CancelledError`, `InvalidStateError`, `TimeoutError`, `open_connection`, `start_server`. `async def`, `await`, `async for`, `async with` and asynchronous comprehensions are supported. |

## Modules written in Python

Zython's own modules. They are compiled with your program, so the parts you do
not use cost nothing. Each row lists what a usage program for the module
(`tools/stdlib_swap_usage/`) runs with exactly the output CPython 3.14 gives.

| Module | What is there |
|---|---|
| `_opcode` | `stack_effect` (with `jump`), `has_arg`, `has_const`, `has_name`, `has_jump`, `has_free`, `has_local`, `has_exc`, `is_valid`, `get_intrinsic1_descs`, `get_intrinsic2_descs`, `get_nb_ops`, `get_special_method_names`, with CPython's answers for every opcode. `ENABLE_SPECIALIZATION` is 0, `get_specialization_stats()` returns `None` and `get_executor` raises `RuntimeError`, as in a CPython built without them. |
| `abc` | `ABC`, `ABCMeta`, `abstractmethod`, `abstractclassmethod`, `abstractstaticmethod`, `abstractproperty`, `get_cache_token`. |
| `argparse` | `ArgumentParser` with positional and optional arguments (`type`, `default`, the `store_true` and `append` actions), `parse_args`, `format_usage`, and CPython's error text and exit status 2 (`invalid int value: 'zz'`). |
| `base64` | `b64encode`, `b64decode` (with `altchars` and `validate`), `urlsafe_*`, `standard_*`, `encodebytes`, `decodebytes`, `b32encode`, `b32decode`, `b16encode`, `b16decode`. |
| `binascii` | `a2b_base64`, `a2b_hex`, `a2b_qp`, `a2b_uu`, `b2a_base64`, `b2a_hex`, `b2a_qp`, `b2a_uu`, `crc32`, `crc_hqx`, `hexlify`, `unhexlify`, `Error`, `Incomplete`. |
| `cmath` | The `complex` type (also written `3+4j`): arithmetic with ints and floats, `abs`, `conjugate`, `real`, `imag`, parsing from strings and CPython's formatting; and `acos`, `acosh`, `asin`, `asinh`, `atan`, `atanh`, `cos`, `cosh`, `e`, `exp`, `inf`, `infj`, `isclose`, `isfinite`, `isinf`, `isnan`, `log`, `log10`, `nan`, `nanj`, `phase`, `pi`, `polar`, `rect`, `sin`, `sinh`, `sqrt`, `tan`, `tanh`, `tau`. |
| `codecs` | `lookup` (with CPython's normalized names), `encode`, `decode`, the error handlers (`strict`, `replace`, `ignore`, `backslashreplace`, `xmlcharrefreplace`, `surrogateescape`), `register_error`, `lookup_error`, the byte order marks (`BOM_UTF8`, `BOM_UTF16_LE`, `BOM_UTF32_BE`...), and the incremental classes (`IncrementalEncoder`, `IncrementalDecoder`, `BufferedIncrementalEncoder`, `BufferedIncrementalDecoder`, `getincrementalencoder`, `getincrementaldecoder`). |
| `contextlib` | `contextmanager` (the generator's code runs around the `with` block exactly as in CPython, including `try`/`finally` around the `yield`), `suppress`, `closing`, `nullcontext`, `redirect_stdout`, `ExitStack` (`enter_context`, `callback`). |
| `csv` | `reader` and `writer` (`delimiter`, `quotechar`, `skipinitialspace`, `escapechar`, `strict`, `csv.Error`), `DictReader` (`fieldnames`, `restval`) and `DictWriter` (`extrasaction`, `writeheader`, `writerows`). |
| `curses` | Zero-terminfo VT100/ANSI terminal UI: `initscr`, `endwin`, `isendwin`, `wrapper`, `newwin`, `subwin`, `derwin`, double-buffered diff rendering, `start_color`, `init_pair`, `color_pair`, `has_colors`, `box`, `border`, `KEY_*`, `ACS_*`, `A_*`. |
| `datetime` | `date`, `time`, `datetime` and `timedelta` with CPython's arithmetic (exact integer `timedelta`, `//`, `%`, `divmod`), comparisons, hashing and error messages; `date` and `datetime` ordering rules; `replace`, `fromordinal`, `toordinal`, `weekday`, `isocalendar`, `fromisocalendar`, `combine`, `min`, `max`, `resolution`; `isoformat(timespec=)` and `fromisoformat` (basic, week and time forms, `Z` and offsets); `strftime` (`%a %A %b %B %d %e %j %U %W %w %y %I %p %% %c %x %X %f`) and `strptime` (`%Y %y %m %d %H %I %M %S %f %j %p %a %A %b %B %z %Z %%`); `timezone.utc`, fixed offsets, `astimezone`, `timestamp`, `fromtimestamp`, and the `TypeError`s of mixing naive and aware values; `timetuple().tm_yday`. |
| `errno` | The 135 public names of CPython's `errno` on this platform: the error constants and `errorcode`. |
| `fractions` | `Fraction`: exact arithmetic (`+ - * / // % **`, unary operators) with ints and floats, comparisons, parsing from strings, floats and ints, `limit_denominator`, `round`, `floor`, `ceil`, `int`, `as_integer_ratio`, `from_float`, `is_integer`, `numerator`, `denominator`, and CPython's `ZeroDivisionError` and `ValueError` messages. |
| `gc` | `collect`, `enable`, `disable`, `isenabled`, `freeze`, `unfreeze`, `get_freeze_count`, `get_count`, `get_debug`, `set_debug`, `get_threshold`, `set_threshold`, `get_objects`, `get_referents`, `get_referrers`, `get_stats`, `is_tracked`, `is_finalized`, `callbacks`, `garbage`, `DEBUG_COLLECTABLE`, `DEBUG_LEAK`, `DEBUG_SAVEALL`, `DEBUG_STATS`, `DEBUG_UNCOLLECTABLE`. |
| `glob` | `glob` (`*`, `?`, `[ranges]`, `[!ranges]`, `include_hidden`, and `recursive=True` with `**/` patterns), `iglob`, `escape`, `has_magic`, `translate`. |
| `grp`, `pwd` | `grp`: `getgrall`, `getgrgid`, `getgrnam`, `struct_group`; `pwd`: `getpwall`, `getpwnam`, `getpwuid`, `struct_passwd`. |
| `hmac` | `new`, `HMAC` (`update`, `digest`, `hexdigest`, `copy`), `digest` and `compare_digest`. |
| `inspect` | `cleandoc` and the `CO_*` code flags (`CO_OPTIMIZED`, `CO_VARARGS`, `CO_GENERATOR`, `CO_COROUTINE`, `CO_ASYNC_GENERATOR`, `CO_NESTED`, `CO_NOFREE`...). |
| `io` | `StringIO` and `BytesIO` (`read`, `readline`, `readlines`, `write`, `seek`, `tell`, `truncate`, `getvalue`, iteration, `with`), `BufferedReader` (`peek`), `BufferedWriter`, `BufferedRandom`, `BufferedRWPair`, the `IOBase`, `RawIOBase`, `BufferedIOBase` and `TextIOBase` classes, `UnsupportedOperation`, `DEFAULT_BUFFER_SIZE`, `SEEK_SET`, `SEEK_CUR`, `SEEK_END`. |
| `itertools` | `count`, `cycle`, `repeat`, `accumulate`, `batched`, `chain`, `chain.from_iterable`, `compress`, `dropwhile`, `takewhile`, `filterfalse`, `islice` (with CPython's argument errors), `pairwise`, `starmap`, `tee`, `zip_longest`, `product` (with `repeat`), `permutations`, `combinations`, `combinations_with_replacement` (with `ValueError` for a negative `r`), `groupby`. |
| `pathlib` | `Path`, `PurePath`, `PosixPath` and `PurePosixPath`: `/`, `name`, `stem`, `suffix`, `suffixes`, `parent`, `parents`, `parts`, `with_name`, `with_suffix`, `relative_to`, `match`, `exists`, `is_file`, `is_dir`, `iterdir`, `glob`, `rglob`, `mkdir`, `rmdir`, `unlink`, `rename`, `touch`, `read_text`, `write_text`, `read_bytes`, `write_bytes`, `stat`, `cwd`, `home`, `resolve`. |
| `platform` | `system`, `machine`, `node`, `release`, `version`, `processor`, `architecture`, `python_version`, `python_version_tuple`, `uname`; `python_implementation()` returns `"Zython"`. |
| `pyexpat`, `xml.parsers.expat` | `ParserCreate` (with `namespace_separator`), every handler (`StartElementHandler`, `CharacterDataHandler`, `CommentHandler`, `ProcessingInstructionHandler`, CDATA, XML and DOCTYPE declarations, entity declarations, namespace declarations...), `buffer_text`, `ordered_attributes`, `namespace_prefixes`, `Parse`, `ParseFile`, the current and error positions, `ExpatError` with CPython's codes and messages, `ErrorString`, `errors` and `model`. The events, their splitting of text and the errors match CPython's. |
| `re` | Regular expressions with CPython's syntax and results: groups, named groups, backreferences, lookahead and lookbehind, lazy and possessive quantifiers, classes, `\b \d \w \s` (Unicode-aware), inline and scoped flags, `IGNORECASE`, `MULTILINE`, `DOTALL`, `VERBOSE`, `ASCII`. `compile`, `match`, `fullmatch`, `search`, `findall`, `finditer`, `sub` and `subn` (with a template or a function), `split`, `escape`, and `Match` objects (`group`, `groups`, `groupdict`, `start`, `end`, `span`, `expand`, `lastindex`, `lastgroup`, `m[1]`). |
| `shutil` | `copy`, `copytree`, `move`, `which`, `rmtree`. |
| `statistics` | `fmean`, `median`, `median_low`, `median_high`, `median_grouped`, `mode`, `multimode`, `pvariance`, `variance`, `pstdev`, `stdev`, `quantiles` (`exclusive` and `inclusive`), `covariance`, `correlation`, `geometric_mean`; `mean` of ints, `range`s, `Fraction`s and `Decimal`s. |
| `string` | The character constants, `capwords`, `Template` (`substitute`, `safe_substitute`, `get_identifiers`, `is_valid`) and `Formatter` (`format`, `vformat`, `parse`, `get_field`, `get_value`, `format_field`, `convert_field`). |
| `tempfile` | `mkdtemp`, `NamedTemporaryFile` (with `dir`, `suffix`, `delete`), `TemporaryDirectory`, `gettempdir`. |
| `types` | `SimpleNamespace`, `MappingProxyType`, `GenericAlias`, and the interpreter types for `isinstance`: `FunctionType`, `LambdaType`, `BuiltinFunctionType`, `BuiltinMethodType`, `MethodType`, `GeneratorType`, `CoroutineType`, `ModuleType`, `NoneType` and the others of the module. |
| `typing` | The names `Any`, `Optional`, `Union`, `List`, `Dict`, `Tuple`, `Callable`, `Literal`, `Final`, `Protocol`, `TypedDict`, `NamedTuple`, `TypeVar`, `Generic`, `NewType`, `cast` and `get_type_hints` import, and annotations that use `Optional` run as in CPython; `TypeVar` and user classes deriving from `Generic[T]` are supported. |
| `unicodedata` | The Unicode 16.0 character database (`unidata_version` is `"16.0.0"`): `lookup`, `name`, `category`, `bidirectional`, `combining`, `east_asian_width`, `mirrored`, `decomposition`, `decimal`, `digit`, `numeric`, `normalize` and `is_normalized` with the four normal forms (NFC, NFD, NFKC, NFKD), `UCD` and `ucd_3_2_0`. |
| `unittest` | `TestCase` (`setUp`/`tearDown`, `setUpClass`/`tearDownClass`, the `assert*` methods with CPython's messages and diffs, `assertRaises`/`assertRaisesRegex` as context managers, `assertLogs`, `subTest`, `addCleanup`, `skipTest`, `id`, `shortDescription`), the `skip`, `skipIf`, `skipUnless` and `expectedFailure` decorators (also on classes), `SkipTest`, `TestSuite`, `TestLoader`, `defaultTestLoader`, `TestResult`, `TextTestResult`, `TextTestRunner` (`verbosity`, `failfast`, `stream`), `FunctionTestCase` and `main` (with `argv`, `exit`, `verbosity`, `testRunner`), with CPython's report. |
| `uuid` | `UUID` (from a string, `int=` or `hex=`; `hex`, `int`, `bytes`, `version`, `urn`, equality), `uuid3`, `uuid5`, the `NAMESPACE_*` constants and the `RESERVED_*` and `RFC_4122` variants. |
| `warnings` | `warn`, `catch_warnings(record=True)`, `simplefilter`, `formatwarning`, with the warning categories and messages. |
| `weakref` | `ref`, `proxy`, `WeakMethod`, `WeakValueDictionary`, `WeakKeyDictionary`, `WeakSet`, `finalize`, `getweakrefcount`, `getweakrefs`. |
| `zlib` | `compress`, `decompress` (zlib, gzip and raw streams), `compressobj`, `decompressobj`, `crc32`, `adler32`, `error`, and the constants `DEFLATED`, `DEF_BUF_SIZE`, `DEF_MEM_LEVEL`, `MAX_WBITS`, `ZLIB_RUNTIME_VERSION`, `ZLIB_VERSION`, `Z_BEST_COMPRESSION`, `Z_BEST_SPEED`, `Z_BLOCK`, `Z_DEFAULT_COMPRESSION`, `Z_DEFAULT_STRATEGY`, `Z_FILTERED`, `Z_FINISH`, `Z_FIXED`, `Z_FULL_FLUSH`, `Z_HUFFMAN_ONLY`, `Z_NO_COMPRESSION`, `Z_NO_FLUSH`, `Z_PARTIAL_FLUSH`, `Z_RLE`, `Z_SYNC_FLUSH`, `Z_TREES`. |
| `zython.*` | Native application infrastructure: `zython.window` (OS windowing, input, clipboard, GPU surface handles, headless fallback), `zython.gfx2d` (2D paths, transforms, gradients, AA scanline fill/stroke, clipping, Porter-Duff compositing, filters), `zython.font` (TrueType/OpenType parser, AA rasterizer, embedded DejaVuSans, word wrap, ligatures, BiDi), `zython.ui` (retained and ImGui widgets), `zython.textbuf` (piece table, multi-cursor, grouped undo/redo, incremental highlighting), `zython.codecs` (BMP, PNG, GIF, TIFF, WebP lossless, JPEG baseline, WAV, FLAC, OGG), `zython.audio` (ring buffer, polyphonic mixer, ALSA/software stream) and `zython.gameloop` (`FixedLoop`, `FrameArena`). |

Modules that CPython writes in C are provided by Zython's own code where a
module of the table builds on them: `_csv` (for `csv`), `_bz2`, `_contextvars`,
`_struct`, `_weakref`, `_locale` and `_tokenize` (the tokenizer that CPython's
`tokenize` builds on: `TokenizerIter` gives CPython 3.14's tokens and errors,
f-strings and t-strings included).

## Modules taken from CPython

These are CPython 3.14's own modules, shipped unchanged in `stdlib/cpython/`
under the PSF License (see `stdlib/cpython/LICENSE`). They are compiled with
your program like the modules above, and they give CPython's results because
they are CPython's code. Each row lists what a usage program runs with exactly
the output of CPython 3.14.

| Module | What is there |
|---|---|
| `bisect` | `bisect`, `bisect_left`, `bisect_right`, `insort`, `insort_left`, `insort_right`, with `lo`, `hi` and `key`. |
| `bz2` | `compress`, `decompress` (including concatenated streams), `BZ2Compressor`, `BZ2Decompressor` (`needs_input`, `eof`, `unused_data`, `max_length`), and CPython's errors. |
| `calendar` | `monthrange`, `isleap`, `leapdays`, `weekday`, `month_name`, `month_abbr`, `day_name`, `day_abbr`, `monthcalendar`, `Calendar` (`itermonthdays`, `iterweekdays`), `TextCalendar`, `timegm`, `weekheader`, `firstweekday`, `IllegalMonthError`. |
| `colorsys` | `rgb_to_hsv`, `hsv_to_rgb`, `rgb_to_hls`, `hls_to_rgb`, `rgb_to_yiq`, `yiq_to_rgb`. |
| `contextvars` | `ContextVar` (`get`, `set`, `reset`), `Token`, `Context`, `copy_context`, `Context.run`. |
| `enum` | `Enum`, `IntEnum`, `StrEnum`, `Flag`, `IntFlag`, `auto`, `unique`, `FlagBoundary`: members with `name` and `value`, lookup by value (`Color(1)`) and by name (`Color["RED"]`), iteration, `len`, membership, methods on members, flag combinations, and CPython's `ValueError` messages. |
| `fileinput` | `input`, `FileInput` (also as a context manager, and with `inplace=True`), `filename`, `lineno`, `filelineno`, `isfirstline`, `nextfile`, `close`. |
| `fnmatch` | `fnmatch`, `fnmatchcase`, `filter`, `translate`. |
| `functools` | `reduce`, `partial`, `partialmethod`, `wraps`, `cache`, `lru_cache` (with `maxsize` and `typed`; `cache_info()`, `cache_clear()`, `cache_parameters()`, `__wrapped__`), `cached_property`, `total_ordering`, `cmp_to_key`, `singledispatch`. |
| `genericpath` | `commonprefix`, `exists`, `isdir`, `isfile`, `getsize`, `samefile`. |
| `getpass` | `getuser`, `GetPassWarning`. |
| `heapq` | `heappush`, `heappop`, `heapify`, `heapreplace`, `heappushpop`, `nlargest`, `nsmallest` (with `key`), `merge` (with `reverse`). |
| `html`, `html.parser` | `escape`, `unescape`, `html.entities`; `HTMLParser` with every `handle_*` callback, `feed`, `close`, `getpos`, `convert_charrefs`, and CDATA content of `script` and `style`. |
| `keyword` | `iskeyword`, `issoftkeyword`, `kwlist`, `softkwlist`. |
| `mimetypes` | `guess_type`, `guess_extension`, `guess_all_extensions`, `add_type`, `MimeTypes`, `types_map`. |
| `netrc` | `netrc` (`authenticators`, `hosts`, `macros`), `NetrcParseError`. |
| `opcode` | `opmap`, `opname`, `HAVE_ARGUMENT`, `MIN_INSTRUMENTED_OPCODE`, `hasarg`, `hasconst`, `hasname`, `hasjump`, `hasfree`, `hascompare`, `stack_effect`, `cmp_op`. |
| `operator` | The arithmetic, comparison and logical functions (`add`, `mul`, `neg`, `truediv`, `floordiv`, `mod`, `lt`, `lshift`, `inv`, `not_`, `truth`, `is_`, `index`), `contains`, `countOf`, `indexOf`, `concat`, `itemgetter`, `attrgetter` and `methodcaller`. |
| `pickle` | `dumps`, `loads`, `dump`, `load`, `Pickler`, `Unpickler`, `PickleError`, `PicklingError`, `UnpicklingError`, compiled natively from CPython's pure-Python implementation. |
| `pprint` | `pprint`, `pformat` (`width`, `indent`, `depth`, `compact`, `sort_dicts`), `PrettyPrinter` (`underscore_numbers`), `saferepr`, `isreadable`, `isrecursive`, with CPython's layout for lists, dicts, sets, strings, bytes, `OrderedDict`, `Counter`, `deque`, `SimpleNamespace` and recursive objects. |
| `quopri` | `encodestring`, `decodestring`, `encode`, `decode`. |
| `reprlib` | `Repr` with all of its limits (`maxlevel`, `maxlist`, `maxstring`, `maxlong`, ..., `fillvalue`, `indent`), the module's `repr`, and `recursive_repr`. |
| `shlex` | `split`, `quote`, `join`, `shlex` (with `punctuation_chars`). |
| `socket` | `socket` (TCP, UDP and AF_UNIX: `bind`, `listen`, `accept`, `connect`, `connect_ex`, `send`, `sendall`, `sendto`, `recv`, `recv_into`, `recvfrom`, `shutdown`, `setsockopt`, `getsockopt`, `getsockname`, `getpeername`, timeouts, non-blocking mode, `makefile`, `dup`, `with`), `create_connection`, `create_server`, `socketpair`, `getaddrinfo`, `gethostname`, `gethostbyname`, `gethostbyaddr`, `getfqdn`, `getnameinfo`, `getservbyname`, `inet_aton`, `inet_ntoa`, `inet_pton`, `inet_ntop`, `htons`/`htonl`/`ntohs`/`ntohl`, the `AF_*`/`SOCK_*` enumerations and the other constants, `gaierror`, `herror`, `timeout`. Its `_socket` is Zython's, over the system's sockets. |
| `stat` | The `S_IS*` tests, `S_IMODE`, `S_IFMT`, `filemode` and the mode and permission constants. |
| `stringprep` | The `in_table_*` tests and the `map_table_*` mappings. |
| `struct` | `pack`, `unpack`, `calcsize`, `pack_into`, `unpack_from`, `iter_unpack` and `Struct`, with every format character, byte orders and alignment, and CPython's errors. |
| `textwrap` | `wrap`, `fill`, `shorten`, `dedent`, `indent` and `TextWrapper`, with all of its options. |
| `this` | The module's text and its `d` table. |
| `token` | The token constants, `tok_name`, `EXACT_TOKEN_TYPES`, `ISTERMINAL`, `ISNONTERMINAL`, `ISEOF`. |

For the browser: `web`, `webgl`, `webaudio` (see [targets.md](targets.md)). For
desktop interfaces: `lumo` (see [lumo.md](lumo.md)).

## Planned

These modules come in later releases:
`sqlite3`, `urllib.request`, `zipfile`, `lzma`, `tokenize`, `tabnanny`,
`traceback`, `select`, `selectors`, `socketserver`, `mailbox`,
`pickletools`, `smtplib`, `plistlib`, `logging.handlers`, `xml.dom.minidom`,
`xml.sax`, `xml.etree.ElementTree`, `decimal`, `email`, `configparser`,
`copyreg`, `difflib`, `getopt`, `gettext`, `graphlib`, `gzip`, `ipaddress`,
`linecache`, `locale`, `optparse`, `sched`, `timeit`, `tomllib`, `urllib.parse`,
`wave`, `http`, `concurrent.futures`, `annotationlib`.

The modules listed in the tables above will also cover more of their
interface. Planned for them:

- `json`: `object_hook`, `object_pairs_hook`, `parse_int`, `parse_float`,
  `parse_constant`, `default`, `cls`, `skipkeys`, `JSONEncoder`, `JSONDecoder`,
  and `load`/`dump` on a `StringIO`.
- `collections`: `Counter` unary `+` and `-` and the `<=`/`>` comparisons,
  equality of two `OrderedDict`s that takes their order into account,
  `deque.copy`, `+` and `*` returning a `deque`, `namedtuple._make` and
  `_field_defaults`, and the subclass name in the `repr` of a `namedtuple`
  subclass.
- `datetime`: slicing the result of `timetuple()`, and `tm_isdst` in it.
- `itertools`: lazy `groupby` groups, and `product`, `zip_longest`,
  `pairwise`, `batched` and `accumulate(initial=)` called with an empty list
  literal or without arguments.
- `csv`: `QUOTE_NONNUMERIC` conversion to `float`, `Sniffer`, `list_dialects`,
  `register_dialect`, `get_dialect` and `unregister_dialect`.
- `codecs`: `open`, `getreader`, `getwriter`, `iterencode`, `iterdecode`.
- `contextlib`: `ExitStack.enter_context` with a `@contextmanager` object.
- `glob`: `root_dir`, the `**` pattern alone, and patterns that end in a
  separator.
- `fractions`: `divmod`, `Fraction.from_decimal`, `hash` equal to a float's,
  and format specifications.
- `statistics`: `NormalDist`, the last digit of `mean` and `harmonic_mean` on
  floats, `correlation(method="ranked")`, a `LinearRegression` result from
  `linear_regression`, and CPython's text for the `StatisticsError`s of
  `stdev` and `geometric_mean`.
- `shutil`: `ignore_patterns` (and `copytree(ignore=)`), `disk_usage`.
- `tempfile`: `TemporaryFile`.
- `uuid`: `uuid4`.
- `queue`: `Queue.full`.
- `warnings`: `simplefilter("error")` inside a plain `catch_warnings()`.
- `sys`: `getsizeof`.
- `io`: `io.open`.
- `importlib`: `import_module` of dotted and built-in module names.
- `unittest`: the traceback frames in the report of a failed test.
- `typing`: subscripted user generics such as `Box[int]`, and the class form of
  `NamedTuple`.
- `dataclasses`: a subclass dataclass that changes a field in `__post_init__`.

In the meantime there are two ways to use a planned module.

### Use the CPython extension

Several of these are, in CPython, a compiled extension with a thin Python layer
on top. Zython implements the CPython C API, so a matching extension module
placed next to your program loads as it is:

```
myprogram.py
_csv.cpython-314-x86_64-linux-gnu.so     # copied from your CPython installation
```

```python
import _csv
rows = _csv.reader(["a,b", "1,2"])
print(list(rows))
```

Tested against the real modules from CPython 3.14: `_bisect`, `_heapq`,
`_statistics`, `_random`, `binascii`, `_struct`, `_md5`, `_sha2`, `_blake2`,
`zlib`, `_bz2`, `fcntl`, `_csv`, `array` and `unicodedata` (`tests/capi_tests`).
Modules that depend on more of the interpreter's internal state (`_json`,
`_pickle`, `_decimal`, `_sqlite3`, `_asyncio`) and packages that ship a large
Python layer on top of their C code are planned. See [capi.md](capi.md).

### Copy a pure-Python module

A module written in plain Python is compiled like your own code. Put it next to
your program (or in a folder on the import path) and import it.
