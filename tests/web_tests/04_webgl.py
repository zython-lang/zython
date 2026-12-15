import webgl as gl


def test_done() -> None:
    "js: test_done"
    return None


VS = """#version 300 es
in vec2 pos;
in vec2 uv;
out vec2 v_uv;
uniform vec2 offset;
void main() { v_uv = uv; gl_Position = vec4(pos + offset, 0.0, 1.0); }
"""

FS = """#version 300 es
precision mediump float;
in vec2 v_uv;
uniform sampler2D tex;
uniform vec4 tint;
out vec4 color;
void main() { color = texture(tex, v_uv) * tint; }
"""


def pixel(x, y):
    p = gl.read_pixels(x, y, 1, 1)
    return (p[0], p[1], p[2], p[3])


def main():
    if not gl.context("g"):
        print("sin webgl2")
        test_done()
        return
    print("contexto", gl.drawing_width(), gl.drawing_height())
    prog = gl.compile_program(VS, FS)
    gl.use_program(prog)
    vao = gl.create_vertex_array()
    gl.bind_vertex_array(vao)
    verts = [-1.0, -1.0, 0.0, 0.0,
             1.0, -1.0, 1.0, 0.0,
             1.0, 1.0, 1.0, 1.0,
             -1.0, 1.0, 0.0, 1.0]
    vb = gl.create_buffer()
    gl.bind_buffer(gl.ARRAY_BUFFER, vb)
    gl.buffer_data(gl.ARRAY_BUFFER, verts, gl.STATIC_DRAW)
    pos = gl.get_attrib_location(prog, "pos")
    uv = gl.get_attrib_location(prog, "uv")
    gl.enable_vertex_attrib_array(pos)
    gl.vertex_attrib_pointer(pos, 2, gl.FLOAT, False, 16, 0)
    gl.enable_vertex_attrib_array(uv)
    gl.vertex_attrib_pointer(uv, 2, gl.FLOAT, False, 16, 8)
    ib = gl.create_buffer()
    gl.bind_buffer(gl.ELEMENT_ARRAY_BUFFER, ib)
    gl.buffer_data_int(gl.ELEMENT_ARRAY_BUFFER, [0, 1, 2, 0, 2, 3], gl.STATIC_DRAW)
    # Textura 2x1: izquierda roja, derecha verde.
    tex = gl.create_texture()
    gl.bind_texture(gl.TEXTURE_2D, tex)
    px = bytearray([255, 0, 0, 255, 0, 255, 0, 255])
    gl.tex_image_2d(gl.TEXTURE_2D, 0, gl.RGBA, 2, 1, gl.RGBA, gl.UNSIGNED_BYTE, px)
    gl.tex_parameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
    gl.tex_parameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
    gl.tex_parameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.uniform1i(gl.get_uniform_location(prog, "tex"), 0)
    gl.uniform4f(gl.get_uniform_location(prog, "tint"), 1.0, 1.0, 1.0, 1.0)
    gl.uniform_fv(gl.get_uniform_location(prog, "offset"), 2, [0.0, 0.0])
    gl.viewport(0, 0, 32, 32)
    gl.clear_color(0.0, 0.0, 1.0, 1.0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    gl.draw_elements(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 0)
    print("izquierda", pixel(4, 16))
    print("derecha", pixel(28, 16))
    # Desplazado: la mitad izquierda queda con el color de fondo.
    gl.uniform2f(gl.get_uniform_location(prog, "offset"), 1.0, 0.0)
    gl.uniform4f(gl.get_uniform_location(prog, "tint"), 0.5, 1.0, 1.0, 1.0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    gl.draw_elements(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 0)
    print("fondo", pixel(4, 16))
    print("tinte", pixel(20, 16))
    # Framebuffer con textura.
    fbt = gl.create_texture()
    gl.bind_texture(gl.TEXTURE_2D, fbt)
    gl.tex_storage_2d(gl.TEXTURE_2D, 1, gl.RGBA8, 8, 8)
    fb = gl.create_framebuffer()
    gl.bind_framebuffer(gl.FRAMEBUFFER, fb)
    gl.framebuffer_texture_2d(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, fbt, 0)
    print("fb completo", gl.check_framebuffer_status(gl.FRAMEBUFFER) == gl.FRAMEBUFFER_COMPLETE)
    gl.viewport(0, 0, 8, 8)
    gl.clear_color(1.0, 1.0, 0.0, 1.0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    print("fb pixel", pixel(3, 3))
    gl.bind_framebuffer(gl.FRAMEBUFFER, 0)
    bad = gl.create_shader(gl.VERTEX_SHADER)
    gl.shader_source(bad, "esto no es glsl")
    gl.compile_shader(bad)
    print("shader malo", gl.shader_ok(bad), len(gl.shader_log(bad)) > 0)
    try:
        gl.compile_program(VS, "tampoco")
    except RuntimeError as e:
        print("excepcion", str(e).startswith("fragment shader"))
    print("error gl", gl.get_error())
    test_done()


main()
