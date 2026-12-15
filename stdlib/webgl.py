"""webgl — WebGL2 from Python (WebAssembly, `zy build --target web`).

The API is WebGL2's with Python names: `gl.clear_color(...)`,
`gl.buffer_data(gl.ARRAY_BUFFER, vertices, gl.STATIC_DRAW)`. GL objects
(shaders, programs, buffers, textures, framebuffers, uniform locations) are
integers; 0 means "none". Data goes straight from the program's lists, with no
intermediate copies in Python:

    list[float]  -> Float32Array   (vertices, uniforms, matrices)
    list[int]    -> Uint32/Uint16/Int32/Uint8Array (indices)
    bytearray    -> bytes tal cual (texturas, datos empaquetados)

There is one current context, the one from the last call to context().
Outside the browser the functions do nothing and return neutral values.
"""

# ── constants (the WebGL2 ones an engine uses) ───────

DEPTH_BUFFER_BIT = 0x00000100
STENCIL_BUFFER_BIT = 0x00000400
COLOR_BUFFER_BIT = 0x00004000

POINTS = 0x0000
LINES = 0x0001
LINE_LOOP = 0x0002
LINE_STRIP = 0x0003
TRIANGLES = 0x0004
TRIANGLE_STRIP = 0x0005
TRIANGLE_FAN = 0x0006

ZERO = 0
ONE = 1
SRC_COLOR = 0x0300
ONE_MINUS_SRC_COLOR = 0x0301
SRC_ALPHA = 0x0302
ONE_MINUS_SRC_ALPHA = 0x0303
DST_ALPHA = 0x0304
ONE_MINUS_DST_ALPHA = 0x0305
DST_COLOR = 0x0306
ONE_MINUS_DST_COLOR = 0x0307
FUNC_ADD = 0x8006
FUNC_SUBTRACT = 0x800A
FUNC_REVERSE_SUBTRACT = 0x800B
MIN = 0x8007
MAX = 0x8008

ARRAY_BUFFER = 0x8892
ELEMENT_ARRAY_BUFFER = 0x8893
UNIFORM_BUFFER = 0x8A11
COPY_READ_BUFFER = 0x8F36
COPY_WRITE_BUFFER = 0x8F37
TRANSFORM_FEEDBACK_BUFFER = 0x8C8E
STREAM_DRAW = 0x88E0
STATIC_DRAW = 0x88E4
DYNAMIC_DRAW = 0x88E8

FRONT = 0x0404
BACK = 0x0405
FRONT_AND_BACK = 0x0408
CW = 0x0900
CCW = 0x0901

CULL_FACE = 0x0B44
BLEND = 0x0BE2
DITHER = 0x0BD0
STENCIL_TEST = 0x0B90
DEPTH_TEST = 0x0B71
SCISSOR_TEST = 0x0C11
POLYGON_OFFSET_FILL = 0x8037
SAMPLE_ALPHA_TO_COVERAGE = 0x809E
SAMPLE_COVERAGE = 0x80A0
RASTERIZER_DISCARD = 0x8C89

NO_ERROR = 0
INVALID_ENUM = 0x0500
INVALID_VALUE = 0x0501
INVALID_OPERATION = 0x0502
OUT_OF_MEMORY = 0x0505

NEVER = 0x0200
LESS = 0x0201
EQUAL = 0x0202
LEQUAL = 0x0203
GREATER = 0x0204
NOTEQUAL = 0x0205
GEQUAL = 0x0206
ALWAYS = 0x0207
KEEP = 0x1E00
REPLACE = 0x1E01
INCR = 0x1E02
DECR = 0x1E03
INVERT = 0x150A

BYTE = 0x1400
UNSIGNED_BYTE = 0x1401
SHORT = 0x1402
UNSIGNED_SHORT = 0x1403
INT = 0x1404
UNSIGNED_INT = 0x1405
FLOAT = 0x1406
HALF_FLOAT = 0x140B
UNSIGNED_INT_24_8 = 0x84FA

DEPTH_COMPONENT = 0x1902
ALPHA = 0x1906
RGB = 0x1907
RGBA = 0x1908
LUMINANCE = 0x1909
RED = 0x1903
RG = 0x8227
RED_INTEGER = 0x8D94
RGBA_INTEGER = 0x8D99
R8 = 0x8229
RG8 = 0x822B
RGB8 = 0x8051
RGBA8 = 0x8058
SRGB8_ALPHA8 = 0x8C43
R16F = 0x822D
R32F = 0x822E
RG16F = 0x822F
RG32F = 0x8230
RGBA16F = 0x881A
RGBA32F = 0x8814
R32UI = 0x8236
DEPTH_COMPONENT16 = 0x81A5
DEPTH_COMPONENT24 = 0x81A6
DEPTH_COMPONENT32F = 0x8CAC
DEPTH24_STENCIL8 = 0x88F0
DEPTH_STENCIL = 0x84F9

FRAGMENT_SHADER = 0x8B30
VERTEX_SHADER = 0x8B31

TEXTURE_2D = 0x0DE1
TEXTURE_3D = 0x806F
TEXTURE_2D_ARRAY = 0x8C1A
TEXTURE_CUBE_MAP = 0x8513
TEXTURE_CUBE_MAP_POSITIVE_X = 0x8515
TEXTURE_CUBE_MAP_NEGATIVE_X = 0x8516
TEXTURE_CUBE_MAP_POSITIVE_Y = 0x8517
TEXTURE_CUBE_MAP_NEGATIVE_Y = 0x8518
TEXTURE_CUBE_MAP_POSITIVE_Z = 0x8519
TEXTURE_CUBE_MAP_NEGATIVE_Z = 0x851A
TEXTURE0 = 0x84C0
TEXTURE_MAG_FILTER = 0x2800
TEXTURE_MIN_FILTER = 0x2801
TEXTURE_WRAP_S = 0x2802
TEXTURE_WRAP_T = 0x2803
TEXTURE_WRAP_R = 0x8072
TEXTURE_BASE_LEVEL = 0x813C
TEXTURE_MAX_LEVEL = 0x813D
TEXTURE_COMPARE_MODE = 0x884C
TEXTURE_COMPARE_FUNC = 0x884D
COMPARE_REF_TO_TEXTURE = 0x884E
NEAREST = 0x2600
LINEAR = 0x2601
NEAREST_MIPMAP_NEAREST = 0x2700
LINEAR_MIPMAP_NEAREST = 0x2701
NEAREST_MIPMAP_LINEAR = 0x2702
LINEAR_MIPMAP_LINEAR = 0x2703
REPEAT = 0x2901
CLAMP_TO_EDGE = 0x812F
MIRRORED_REPEAT = 0x8370

UNPACK_ALIGNMENT = 0x0CF5
PACK_ALIGNMENT = 0x0D05
UNPACK_FLIP_Y_WEBGL = 0x9240
UNPACK_PREMULTIPLY_ALPHA_WEBGL = 0x9241

FRAMEBUFFER = 0x8D40
READ_FRAMEBUFFER = 0x8CA8
DRAW_FRAMEBUFFER = 0x8CA9
RENDERBUFFER = 0x8D41
COLOR_ATTACHMENT0 = 0x8CE0
DEPTH_ATTACHMENT = 0x8D00
STENCIL_ATTACHMENT = 0x8D20
DEPTH_STENCIL_ATTACHMENT = 0x821A
FRAMEBUFFER_COMPLETE = 0x8CD5
NONE = 0

MAX_TEXTURE_SIZE = 0x0D33
MAX_VERTEX_ATTRIBS = 0x8869
MAX_TEXTURE_IMAGE_UNITS = 0x8872
MAX_DRAW_BUFFERS = 0x8824
MAX_SAMPLES = 0x8D57
VENDOR = 0x1F00
RENDERER = 0x1F01
VERSION = 0x1F02
SHADING_LANGUAGE_VERSION = 0x8B8C

ANY_SAMPLES_PASSED = 0x8C2F
TIME_ELAPSED_EXT = 0x88BF
TRANSFORM_FEEDBACK = 0x8E22
INTERLEAVED_ATTRIBS = 0x8C8C
SEPARATE_ATTRIBS = 0x8C8D

# Index types for buffer_data_int.
U32 = 0
U16 = 1
I32 = 2
U8 = 3


# ── contexto y estado ───────────────────────────────────

def _context(canvas_id: str, alpha: bool, depth: bool, stencil: bool, antialias: bool) -> bool:
    "js: gl_context"
    return False


def context(canvas_id, alpha=True, depth=True, stencil=False, antialias=True):
    """Create the WebGL2 context of the <canvas id=...> and make it current."""
    return _context(canvas_id, alpha, depth, stencil, antialias)


def _drawing_size(which: int) -> int:
    "js: gl_drawing_size"
    return 0


def drawing_width():
    return _drawing_size(0)


def drawing_height():
    return _drawing_size(1)


def get_error() -> int:
    "js: gl_get_error"
    return 0


def get_parameter(pname: int) -> int:
    "js: gl_get_parameter_i"
    return 0


def get_string(pname: int) -> str:
    "js: gl_get_string"
    return ""


def get_extension(name: str) -> bool:
    "js: gl_get_extension"
    return False


def viewport(x: int, y: int, w: int, h: int) -> None:
    "js: gl_viewport"
    return None


def scissor(x: int, y: int, w: int, h: int) -> None:
    "js: gl_scissor"
    return None


def clear_color(r: float, g: float, b: float, a: float) -> None:
    "js: gl_clear_color"
    return None


def clear_depth(d: float) -> None:
    "js: gl_clear_depth"
    return None


def clear_stencil(s: int) -> None:
    "js: gl_clear_stencil"
    return None


def clear(mask: int) -> None:
    "js: gl_clear"
    return None


def enable(cap: int) -> None:
    "js: gl_enable"
    return None


def disable(cap: int) -> None:
    "js: gl_disable"
    return None


def blend_func(src: int, dst: int) -> None:
    "js: gl_blend_func"
    return None


def blend_func_separate(src_rgb: int, dst_rgb: int, src_a: int, dst_a: int) -> None:
    "js: gl_blend_func_separate"
    return None


def blend_equation(mode: int) -> None:
    "js: gl_blend_equation"
    return None


def blend_color(r: float, g: float, b: float, a: float) -> None:
    "js: gl_blend_color"
    return None


def depth_func(f: int) -> None:
    "js: gl_depth_func"
    return None


def depth_mask(on: bool) -> None:
    "js: gl_depth_mask"
    return None


def depth_range(near: float, far: float) -> None:
    "js: gl_depth_range"
    return None


def color_mask(r: bool, g: bool, b: bool, a: bool) -> None:
    "js: gl_color_mask"
    return None


def stencil_func(f: int, ref: int, mask: int) -> None:
    "js: gl_stencil_func"
    return None


def stencil_op(fail: int, zfail: int, zpass: int) -> None:
    "js: gl_stencil_op"
    return None


def stencil_mask(mask: int) -> None:
    "js: gl_stencil_mask"
    return None


def cull_face(mode: int) -> None:
    "js: gl_cull_face"
    return None


def front_face(mode: int) -> None:
    "js: gl_front_face"
    return None


def line_width(w: float) -> None:
    "js: gl_line_width"
    return None


def polygon_offset(factor: float, units: float) -> None:
    "js: gl_polygon_offset"
    return None


def pixel_storei(pname: int, value: int) -> None:
    "js: gl_pixel_storei"
    return None


def hint(target: int, mode: int) -> None:
    "js: gl_hint"
    return None


def flush() -> None:
    "js: gl_flush"
    return None


def finish() -> None:
    "js: gl_finish"
    return None


# ── shaders y programas ─────────────────────────────────

def create_shader(kind: int) -> int:
    "js: gl_create_shader"
    return 0


def shader_source(shader: int, source: str) -> None:
    "js: gl_shader_source"
    return None


def compile_shader(shader: int) -> None:
    "js: gl_compile_shader"
    return None


def shader_ok(shader: int) -> bool:
    "js: gl_shader_ok"
    return True


def shader_log(shader: int) -> str:
    "js: gl_shader_log"
    return ""


def delete_shader(shader: int) -> None:
    "js: gl_delete_shader"
    return None


def create_program() -> int:
    "js: gl_create_program"
    return 0


def attach_shader(program: int, shader: int) -> None:
    "js: gl_attach_shader"
    return None


def detach_shader(program: int, shader: int) -> None:
    "js: gl_detach_shader"
    return None


def link_program(program: int) -> None:
    "js: gl_link_program"
    return None


def program_ok(program: int) -> bool:
    "js: gl_program_ok"
    return True


def program_log(program: int) -> str:
    "js: gl_program_log"
    return ""


def use_program(program: int) -> None:
    "js: gl_use_program"
    return None


def delete_program(program: int) -> None:
    "js: gl_delete_program"
    return None


def bind_attrib_location(program: int, index: int, name: str) -> None:
    "js: gl_bind_attrib_location"
    return None


def get_attrib_location(program: int, name: str) -> int:
    "js: gl_get_attrib_location"
    return -1


def get_uniform_location(program: int, name: str) -> int:
    "js: gl_get_uniform_location"
    return 0


def get_uniform_block_index(program: int, name: str) -> int:
    "js: gl_get_uniform_block_index"
    return 0


def uniform_block_binding(program: int, index: int, binding: int) -> None:
    "js: gl_uniform_block_binding"
    return None


def transform_feedback_varyings(program: int, names: str, mode: int) -> None:
    """`names` separated by commas."""
    "js: gl_transform_feedback_varyings"
    return None


def compile_program(vertex_src, fragment_src):
    """Compile and link a program; raises RuntimeError with GL's log if
    something fails."""
    vs = create_shader(VERTEX_SHADER)
    shader_source(vs, vertex_src)
    compile_shader(vs)
    if not shader_ok(vs):
        raise RuntimeError("vertex shader: " + shader_log(vs))
    fs = create_shader(FRAGMENT_SHADER)
    shader_source(fs, fragment_src)
    compile_shader(fs)
    if not shader_ok(fs):
        raise RuntimeError("fragment shader: " + shader_log(fs))
    p = create_program()
    attach_shader(p, vs)
    attach_shader(p, fs)
    link_program(p)
    if not program_ok(p):
        raise RuntimeError("program: " + program_log(p))
    delete_shader(vs)
    delete_shader(fs)
    return p


# ── uniforms ────────────────────────────────────────────

def uniform1f(loc: int, x: float) -> None:
    "js: gl_uniform1f"
    return None


def uniform2f(loc: int, x: float, y: float) -> None:
    "js: gl_uniform2f"
    return None


def uniform3f(loc: int, x: float, y: float, z: float) -> None:
    "js: gl_uniform3f"
    return None


def uniform4f(loc: int, x: float, y: float, z: float, w: float) -> None:
    "js: gl_uniform4f"
    return None


def uniform1i(loc: int, x: int) -> None:
    "js: gl_uniform1i"
    return None


def uniform2i(loc: int, x: int, y: int) -> None:
    "js: gl_uniform2i"
    return None


def uniform3i(loc: int, x: int, y: int, z: int) -> None:
    "js: gl_uniform3i"
    return None


def uniform4i(loc: int, x: int, y: int, z: int, w: int) -> None:
    "js: gl_uniform4i"
    return None


def uniform1ui(loc: int, x: int) -> None:
    "js: gl_uniform1ui"
    return None


def _uniform_fv(loc: int, size: int, data: list[float], n: int) -> None:
    "js: gl_uniform_fv"
    return None


def uniform_fv(loc, size, data):
    """uniform{size}fv: `data` is a list[float] with one or more vectors."""
    _uniform_fv(loc, size, data, len(data))


def _uniform_iv(loc: int, size: int, data: list[int], n: int) -> None:
    "js: gl_uniform_iv"
    return None


def uniform_iv(loc, size, data):
    _uniform_iv(loc, size, data, len(data))


def _uniform_matrix_fv(loc: int, size: int, transpose: bool, data: list[float], n: int) -> None:
    "js: gl_uniform_matrix_fv"
    return None


def uniform_matrix4fv(loc, data, transpose=False):
    _uniform_matrix_fv(loc, 4, transpose, data, len(data))


def uniform_matrix3fv(loc, data, transpose=False):
    _uniform_matrix_fv(loc, 3, transpose, data, len(data))


def uniform_matrix2fv(loc, data, transpose=False):
    _uniform_matrix_fv(loc, 2, transpose, data, len(data))


# ── buffers y atributos ─────────────────────────────────

def create_buffer() -> int:
    "js: gl_create_buffer"
    return 0


def bind_buffer(target: int, buf: int) -> None:
    "js: gl_bind_buffer"
    return None


def bind_buffer_base(target: int, index: int, buf: int) -> None:
    "js: gl_bind_buffer_base"
    return None


def delete_buffer(buf: int) -> None:
    "js: gl_delete_buffer"
    return None


def buffer_size(target: int, size: int, usage: int) -> None:
    """Reserve `size` bytes, with no data."""
    "js: gl_buffer_size"
    return None


def _buffer_floats(target: int, data: list[float], n: int, usage: int) -> None:
    "js: gl_buffer_floats"
    return None


def buffer_data(target, data, usage):
    """Upload a list[float] as float32."""
    _buffer_floats(target, data, len(data), usage)


def _buffer_ints(target: int, data: list[int], n: int, kind: int, usage: int) -> None:
    "js: gl_buffer_ints"
    return None


def buffer_data_int(target, data, usage, kind=U16):
    """Upload a list[int] as U32, U16 (the default, for indices), I32 or U8."""
    _buffer_ints(target, data, len(data), kind, usage)


def _buffer_bytes(target: int, data: bytearray, n: int, usage: int) -> None:
    "js: gl_buffer_bytes"
    return None


def buffer_data_bytes(target, data, usage):
    _buffer_bytes(target, data, len(data), usage)


def _buffer_sub_floats(target: int, offset: int, data: list[float], n: int) -> None:
    "js: gl_buffer_sub_floats"
    return None


def buffer_sub_data(target, offset, data):
    """Replace from byte `offset` with a list[float] (float32)."""
    _buffer_sub_floats(target, offset, data, len(data))


def _buffer_sub_ints(target: int, offset: int, data: list[int], n: int, kind: int) -> None:
    "js: gl_buffer_sub_ints"
    return None


def buffer_sub_data_int(target, offset, data, kind=U16):
    _buffer_sub_ints(target, offset, data, len(data), kind)


def _buffer_sub_bytes(target: int, offset: int, data: bytearray, n: int) -> None:
    "js: gl_buffer_sub_bytes"
    return None


def buffer_sub_data_bytes(target, offset, data):
    _buffer_sub_bytes(target, offset, data, len(data))


def create_vertex_array() -> int:
    "js: gl_create_vertex_array"
    return 0


def bind_vertex_array(vao: int) -> None:
    "js: gl_bind_vertex_array"
    return None


def delete_vertex_array(vao: int) -> None:
    "js: gl_delete_vertex_array"
    return None


def enable_vertex_attrib_array(index: int) -> None:
    "js: gl_enable_vertex_attrib_array"
    return None


def disable_vertex_attrib_array(index: int) -> None:
    "js: gl_disable_vertex_attrib_array"
    return None


def vertex_attrib_pointer(index: int, size: int, kind: int, normalized: bool, stride: int, offset: int) -> None:
    "js: gl_vertex_attrib_pointer"
    return None


def vertex_attrib_ipointer(index: int, size: int, kind: int, stride: int, offset: int) -> None:
    "js: gl_vertex_attrib_ipointer"
    return None


def vertex_attrib_divisor(index: int, divisor: int) -> None:
    "js: gl_vertex_attrib_divisor"
    return None


def vertex_attrib4f(index: int, x: float, y: float, z: float, w: float) -> None:
    "js: gl_vertex_attrib4f"
    return None


# ── dibujo ──────────────────────────────────────────────

def draw_arrays(mode: int, first: int, count: int) -> None:
    "js: gl_draw_arrays"
    return None


def draw_elements(mode: int, count: int, kind: int, offset: int) -> None:
    "js: gl_draw_elements"
    return None


def draw_arrays_instanced(mode: int, first: int, count: int, instances: int) -> None:
    "js: gl_draw_arrays_instanced"
    return None


def draw_elements_instanced(mode: int, count: int, kind: int, offset: int, instances: int) -> None:
    "js: gl_draw_elements_instanced"
    return None


def _draw_buffers(bufs: list[int], n: int) -> None:
    "js: gl_draw_buffers"
    return None


def draw_buffers(bufs):
    _draw_buffers(bufs, len(bufs))


def read_buffer(src: int) -> None:
    "js: gl_read_buffer"
    return None


# ── texturas ────────────────────────────────────────────

def create_texture() -> int:
    "js: gl_create_texture"
    return 0


def bind_texture(target: int, tex: int) -> None:
    "js: gl_bind_texture"
    return None


def active_texture(unit: int) -> None:
    "js: gl_active_texture"
    return None


def delete_texture(tex: int) -> None:
    "js: gl_delete_texture"
    return None


def tex_parameteri(target: int, pname: int, value: int) -> None:
    "js: gl_tex_parameteri"
    return None


def tex_parameterf(target: int, pname: int, value: float) -> None:
    "js: gl_tex_parameterf"
    return None


def generate_mipmap(target: int) -> None:
    "js: gl_generate_mipmap"
    return None


def tex_storage_2d(target: int, levels: int, fmt: int, w: int, h: int) -> None:
    "js: gl_tex_storage_2d"
    return None


def tex_storage_3d(target: int, levels: int, fmt: int, w: int, h: int, d: int) -> None:
    "js: gl_tex_storage_3d"
    return None


def _tex_image_2d(target: int, level: int, ifmt: int, w: int, h: int, fmt: int, kind: int,
                  data: bytearray, n: int) -> None:
    "js: gl_tex_image_2d"
    return None


def tex_image_2d(target, level, internal_format, w, h, fmt, kind, data):
    """Upload a texture from a bytearray (empty: reserve with no data)."""
    _tex_image_2d(target, level, internal_format, w, h, fmt, kind, data, len(data))


def _tex_image_2d_floats(target: int, level: int, ifmt: int, w: int, h: int, fmt: int,
                         data: list[float], n: int) -> None:
    "js: gl_tex_image_2d_floats"
    return None


def tex_image_2d_floats(target, level, internal_format, w, h, fmt, data):
    _tex_image_2d_floats(target, level, internal_format, w, h, fmt, data, len(data))


def _tex_sub_image_2d(target: int, level: int, x: int, y: int, w: int, h: int, fmt: int, kind: int,
                      data: bytearray, n: int) -> None:
    "js: gl_tex_sub_image_2d"
    return None


def tex_sub_image_2d(target, level, x, y, w, h, fmt, kind, data):
    _tex_sub_image_2d(target, level, x, y, w, h, fmt, kind, data, len(data))


def _tex_image_3d(target: int, level: int, ifmt: int, w: int, h: int, d: int, fmt: int, kind: int,
                  data: bytearray, n: int) -> None:
    "js: gl_tex_image_3d"
    return None


def tex_image_3d(target, level, internal_format, w, h, d, fmt, kind, data):
    _tex_image_3d(target, level, internal_format, w, h, d, fmt, kind, data, len(data))


def _tex_sub_image_3d(target: int, level: int, x: int, y: int, z: int, w: int, h: int, d: int,
                      fmt: int, kind: int, data: bytearray, n: int) -> None:
    "js: gl_tex_sub_image_3d"
    return None


def tex_sub_image_3d(target, level, x, y, z, w, h, d, fmt, kind, data):
    _tex_sub_image_3d(target, level, x, y, z, w, h, d, fmt, kind, data, len(data))


def tex_image_source(target: int, level: int, internal_format: int, fmt: int, kind: int, image: int) -> None:
    """Upload an image from web.load_image() or a canvas from web.offscreen()."""
    "js: gl_tex_image_source"
    return None


def copy_tex_sub_image_2d(target: int, level: int, xoff: int, yoff: int, x: int, y: int, w: int, h: int) -> None:
    "js: gl_copy_tex_sub_image_2d"
    return None


def create_sampler() -> int:
    "js: gl_create_sampler"
    return 0


def bind_sampler(unit: int, sampler: int) -> None:
    "js: gl_bind_sampler"
    return None


def sampler_parameteri(sampler: int, pname: int, value: int) -> None:
    "js: gl_sampler_parameteri"
    return None


# ── framebuffers ────────────────────────────────────────

def create_framebuffer() -> int:
    "js: gl_create_framebuffer"
    return 0


def bind_framebuffer(target: int, fb: int) -> None:
    "js: gl_bind_framebuffer"
    return None


def delete_framebuffer(fb: int) -> None:
    "js: gl_delete_framebuffer"
    return None


def framebuffer_texture_2d(target: int, attachment: int, textarget: int, tex: int, level: int) -> None:
    "js: gl_framebuffer_texture_2d"
    return None


def framebuffer_texture_layer(target: int, attachment: int, tex: int, level: int, layer: int) -> None:
    "js: gl_framebuffer_texture_layer"
    return None


def check_framebuffer_status(target: int) -> int:
    "js: gl_check_framebuffer_status"
    return FRAMEBUFFER_COMPLETE


def create_renderbuffer() -> int:
    "js: gl_create_renderbuffer"
    return 0


def bind_renderbuffer(target: int, rb: int) -> None:
    "js: gl_bind_renderbuffer"
    return None


def delete_renderbuffer(rb: int) -> None:
    "js: gl_delete_renderbuffer"
    return None


def renderbuffer_storage(target: int, fmt: int, w: int, h: int) -> None:
    "js: gl_renderbuffer_storage"
    return None


def renderbuffer_storage_multisample(target: int, samples: int, fmt: int, w: int, h: int) -> None:
    "js: gl_renderbuffer_storage_multisample"
    return None


def framebuffer_renderbuffer(target: int, attachment: int, rbtarget: int, rb: int) -> None:
    "js: gl_framebuffer_renderbuffer"
    return None


def blit_framebuffer(sx0: int, sy0: int, sx1: int, sy1: int, dx0: int, dy0: int, dx1: int, dy1: int,
                     mask: int, filter: int) -> None:
    "js: gl_blit_framebuffer"
    return None


def _read_pixels(x: int, y: int, w: int, h: int, fmt: int, kind: int, data: bytearray, n: int) -> None:
    "js: gl_read_pixels"
    return None


def read_pixels(x, y, w, h, fmt=RGBA, kind=UNSIGNED_BYTE):
    """Read w*h RGBA (u8) pixels of the current framebuffer into a bytearray."""
    buf = bytearray(w * h * 4)
    _read_pixels(x, y, w, h, fmt, kind, buf, len(buf))
    return buf


# ── consultas y transform feedback ──────────────────────

def create_query() -> int:
    "js: gl_create_query"
    return 0


def begin_query(target: int, q: int) -> None:
    "js: gl_begin_query"
    return None


def end_query(target: int) -> None:
    "js: gl_end_query"
    return None


def query_ready(q: int) -> bool:
    "js: gl_query_ready"
    return False


def query_result(q: int) -> int:
    "js: gl_query_result"
    return 0


def delete_query(q: int) -> None:
    "js: gl_delete_query"
    return None


def create_transform_feedback() -> int:
    "js: gl_create_transform_feedback"
    return 0


def bind_transform_feedback(target: int, tf: int) -> None:
    "js: gl_bind_transform_feedback"
    return None


def begin_transform_feedback(mode: int) -> None:
    "js: gl_begin_transform_feedback"
    return None


def end_transform_feedback() -> None:
    "js: gl_end_transform_feedback"
    return None
