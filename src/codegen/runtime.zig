// Runtime support emitted at the top of every generated Zython program.
// Extracted from codegen/mod.zig. These helpers give Python-like semantics
// for operators and builtins on top of Zig's static types.

/// Runtime support emitted at the top of every generated program. These helpers
/// give Python-like semantics for operators and builtins on top of Zig's static
/// types, using comptime generics so they work for any numeric/string type.
pub const runtime_prelude =
    // Allocator base and `ZyInt`, Python's arbitrary-precision int with a small-int fast path.
    @embedFile("runtime/01_prelude_bigint.zig") ++
    // `ZyAny`, the dynamic value (Python's `Any`): tags, operators, conversions.
    @embedFile("runtime/02_dynamic_value.zig") ++
    // Numeric helpers: native-int clones (`__zf_*`), `int()`/`float()` parsing, `pow`, `round`, `divmod`, `abs`, `bin`/`hex`/`oct`, min/max of mixed numbers.
    @embedFile("runtime/03_numbers_and_conversions.zig") ++
    // Deep equality, identity, object vtables, `int`/`float` methods, iteration (`iter`, `next`, `enumerate`, `zip`, `map`, `filter`, `any`, `all`, `sum`, `min`/`max`/`sorted` with `key=`), generators as lists.
    @embedFile("runtime/04_iterables_and_functional.zig") ++
    // `ZY_MEMSTATS`: the allocation counters and their report.
    @embedFile("runtime/05_memory_stats.zig") ++
    // `str`: allocation, length (UTF-8), indexing, slicing, case mapping, `is*`, strip, find/count, partition, join, justify.
    @embedFile("runtime/06_strings_basic.zig") ++
    // `str`: split/rsplit/splitlines, prefixes and suffixes, digits, printable.
    @embedFile("runtime/07_strings_split_lines.zig") ++
    // `bytes`/`bytearray` methods (`__zy_b_*`): search, split, join, map, decode.
    @embedFile("runtime/08_bytes_methods.zig") ++
    // `str.format`, the `in` operator on any container, writing to file descriptors.
    @embedFile("runtime/09_str_format_and_in.zig") ++
    // Collection allocator, key hashing and equality, the object pool, C pointers and strings, cells for captured variables, `__zy_zero_of`.
    @embedFile("runtime/10_hashing_pools_cells.zig") ++
    // `ZyDict`: Python's dict (insertion order, hash index).
    @embedFile("runtime/11_dict.zig") ++
    // `ZySet` and `ZyList`, and the list builder.
    @embedFile("runtime/12_set_and_list.zig") ++
    // List slicing, slice assignment and deletion, concatenation and repetition.
    @embedFile("runtime/13_list_slices.zig") ++
    // `bytes`, `bytearray`, `range`, `slice`, tuples, `object()`, and `print`/repr of every value.
    @embedFile("runtime/14_bytes_range_print.zig") ++
    // The format mini-language (`format()`, f-strings): ints, floats, strings; `str()`, `repr()`, `ascii()`, `hash()`.
    @embedFile("runtime/15_format_spec.zig") ++
    // Exceptions: ids and hierarchy, raising, `isinstance` on exceptions, exception values.
    @embedFile("runtime/16_exceptions.zig") ++
    // Dataclass compare, type names, extra attributes (`__ZyXattr`), `getattr`/`setattr`, stderr, tracebacks and `panic`, C callback returns, freeing owned strings.
    @embedFile("runtime/17_attributes_errors_panic.zig") ++
    // `math`: libm access, every function with Python's errors, fast sin/cos, `comb`, `lgamma`, `dist`...
    @embedFile("runtime/18_math.zig") ++
    // `time.sleep` and friends, and `random`.
    @embedFile("runtime/19_time_and_random.zig") ++
    // `os`, `os.path` and `sys`: processes, environment, files and directories, paths.
    @embedFile("runtime/20_os_sys.zig") ++
    // `copy`, `secrets` (CSPRNG), `logging`, `hashlib`.
    @embedFile("runtime/21_copy_secrets_logging_hashlib.zig") ++
    // Dates and times: `datetime`, `struct_time`, `strftime`/`strptime`.
    @embedFile("runtime/22_datetime_time.zig") ++
    // `socket`: TCP sockets.
    @embedFile("runtime/23_sockets.zig") ++
    // `%` formatting (`"%s" % x`) and file objects (`open`).
    @embedFile("runtime/24_percent_format_files.zig") ++
    // `_zyimage`: PNG/SVG output used by `math.plot`.
    @embedFile("runtime/25_image.zig") ++
    // `threading` and `queue`: threads, locks, events, barriers, the GIL.
    @embedFile("runtime/26_threading.zig") ++
    // `json`: `loads`/`dumps`.
    @embedFile("runtime/27_json.zig") ++
    // `requests` on `std.http.Client`.
    @embedFile("runtime/28_requests_http.zig") ++
    // `multiprocessing`: fork, shared memory channels, `Pool`.
    @embedFile("runtime/29_multiprocessing.zig") ++
    // `_zyzlib`: deflate (zlib, gzip).
    @embedFile("runtime/30_zlib.zig") ++
    // `_zybz2`: the bzip2 format.
    @embedFile("runtime/31_bz2.zig") ++
    // `zython.lowlevel`: typed pointers.
    @embedFile("runtime/32_lowlevel.zig") ++
    // Native calls bound by CPython's rule: `**kw` arguments and the TypeError of a call that does not fit.
    @embedFile("runtime/33_native_args.zig") ++
    // Text codecs: `bytes.decode`, `str.encode`, text files.
    @embedFile("runtime/34_codecs.zig");
