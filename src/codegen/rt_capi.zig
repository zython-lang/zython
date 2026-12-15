//! The CPython C-API (`import ext` with an `ext*.so` next to the program).
//! Pasted into the generated program only when it imports a C extension.
//! The text lives in `rt_capi/`, in order; the pieces from 06 on are the
//! inside of one struct (`__zy_capi_exports`), so they are text, not
//! standalone Zig files. Read `rt_capi/01_objects_and_boxes.zig` first.

pub const text =
    // Our `PyObject` boxes: the CPython object header, refcounts, immortal
    // statics, the builtin types and conversions to and from Zython values.
    @embedFile("rt_capi/01_objects_and_boxes.zig") ++
    // Slots of our builtin types (`sq_item`, `tp_*`...) that CPython code calls directly.
    @embedFile("rt_capi/02_type_slots.zig") ++
    // Objects and types defined by the extension.
    @embedFile("rt_capi/03_extension_objects.zig") ++
    // Extension objects inside Zython: a `PyObject*` as a dynamic value, and back.
    @embedFile("rt_capi/04_extension_values_in_zython.zig") ++
    // What the program calls: `ext.name(*args, **kwargs)` and module constants.
    @embedFile("rt_capi/05_program_calls.zig") ++
    // Exported API (start of `__zy_capi_exports`): reference counts, ints, floats, str, bytes.
    @embedFile("rt_capi/06_api_refcount_numbers_text.zig") ++
    // Exported API: tuples, lists, dicts, modules.
    @embedFile("rt_capi/07_api_containers_modules.zig") ++
    // Exported API: errors and the generic object protocol.
    @embedFile("rt_capi/08_api_errors_objects.zig") ++
    // Exported API: number and sequence protocols, iterators, memory, the GIL.
    @embedFile("rt_capi/09_api_numbers_sequences_memory_gil.zig") ++
    // Exported API: extension types (`PyType_FromSpec`...).
    @embedFile("rt_capi/10_api_extension_types.zig") ++
    // Exported API: internals used by CPython's own modules (Argument Clinic).
    @embedFile("rt_capi/11_api_argument_clinic.zig") ++
    // Exported API: ints by bytes, time, random, more of modules.
    @embedFile("rt_capi/12_api_ints_time_random_modules.zig") ++
    // Exported API: buffers, the internal bytes writer, packed floats, complex, once-flags.
    @embedFile("rt_capi/13_api_buffers_bytes_writer_floats.zig") ++
    // Exported API: locks, raw memory, descriptors, dicts, optional attributes, text.
    @embedFile("rt_capi/14_api_locks_memory_descriptors_dicts.zig") ++
    // Exported API: slices, capsules, interpreter state.
    @embedFile("rt_capi/15_api_slices_capsules_interpreter.zig") ++
    // Exported API: Unicode with C widths, UTF-16/32, digits.
    @embedFile("rt_capi/16_api_unicode_widths.zig") ++
    // Exported API: variadic functions (`PyArg_ParseTuple`, `Py_BuildValue`...).
    @embedFile("rt_capi/17_api_variadic.zig") ++
    // Exported API: data symbols (types, exceptions, singletons); end of
    // `__zy_capi_exports` and the `@export` of every symbol.
    @embedFile("rt_capi/18_api_data_and_exports.zig");
