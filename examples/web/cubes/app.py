"""Thousands of cubes with WebGL2: the animation is computed in Python every frame.

    zy build app.py --target web
    python3 -m http.server -d zy-out/web 8000

Each cube is an instance: Python writes its position and rotation into a
list[float] and uploads it to the GPU in a single call; the shader does the
rest. Dragging with the mouse turns the camera; the wheel zooms in and out.
"""
import math
import web
import webgl as gl

SIDE = 40                 # SIDE x SIDE cubes
N = SIDE * SIDE
DRAG = 1
MOVE = 2
UP = 3
WHEEL = 4

VS = """#version 300 es
layout(location = 0) in vec3 pos;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec4 inst;      // x, y, z, giro
uniform mat4 view_proj;
out vec3 v_normal;
out float v_h;
void main() {
    float c = cos(inst.w), s = sin(inst.w);
    vec3 p = vec3(c * pos.x + s * pos.z, pos.y, -s * pos.x + c * pos.z);
    v_normal = vec3(c * normal.x + s * normal.z, normal.y, -s * normal.x + c * normal.z);
    v_h = inst.y;
    gl_Position = view_proj * vec4(p * 0.4 + inst.xyz, 1.0);
}
"""

FS = """#version 300 es
precision mediump float;
in vec3 v_normal;
in float v_h;
out vec4 color;
void main() {
    float l = 0.35 + 0.65 * max(dot(normalize(v_normal), normalize(vec3(0.4, 0.9, 0.3))), 0.0);
    vec3 base = mix(vec3(0.20, 0.45, 0.95), vec3(1.0, 0.55, 0.25), clamp(v_h * 0.5 + 0.5, 0.0, 1.0));
    color = vec4(base * l, 1.0);
}
"""


def cube_mesh():
    """36 vertices (position + normal) of a cube of side 2."""
    faces = [
        (0.0, 0.0, 1.0), (0.0, 0.0, -1.0), (1.0, 0.0, 0.0),
        (-1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, -1.0, 0.0),
    ]
    out: list[float] = []
    for nx, ny, nz in faces:
        # Two axes perpendicular to the normal.
        if nx != 0.0:
            ux, uy, uz = 0.0, 1.0, 0.0
            vx, vy, vz = 0.0, 0.0, 1.0
        elif ny != 0.0:
            ux, uy, uz = 1.0, 0.0, 0.0
            vx, vy, vz = 0.0, 0.0, 1.0
        else:
            ux, uy, uz = 1.0, 0.0, 0.0
            vx, vy, vz = 0.0, 1.0, 0.0
        # Counter-clockwise seen from outside: u x v must be the normal.
        cx = uy * vz - uz * vy
        cy = uz * vx - ux * vz
        cz = ux * vy - uy * vx
        if cx * nx + cy * ny + cz * nz < 0.0:
            vx, vy, vz = -vx, -vy, -vz
        corners = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)]
        for a, b in corners:
            out.append(nx + a * ux + b * vx)
            out.append(ny + a * uy + b * vy)
            out.append(nz + a * uz + b * vz)
            out.append(nx)
            out.append(ny)
            out.append(nz)
    return out


def perspective(fovy, aspect, near, far):
    f = 1.0 / math.tan(fovy / 2.0)
    nf = 1.0 / (near - far)
    return [f / aspect, 0.0, 0.0, 0.0,
            0.0, f, 0.0, 0.0,
            0.0, 0.0, (far + near) * nf, -1.0,
            0.0, 0.0, 2.0 * far * near * nf, 0.0]


def look_at(ex, ey, ez):
    """Camera at (ex, ey, ez) looking at the origin, with Y up."""
    fx, fy, fz = -ex, -ey, -ez
    fl = math.sqrt(fx * fx + fy * fy + fz * fz)
    fx, fy, fz = fx / fl, fy / fl, fz / fl
    sx, sy, sz = fy * 0.0 - fz * 1.0, fz * 0.0 - fx * 0.0, fx * 1.0 - fy * 0.0
    sl = math.sqrt(sx * sx + sy * sy + sz * sz)
    sx, sy, sz = sx / sl, sy / sl, sz / sl
    ux, uy, uz = sy * fz - sz * fy, sz * fx - sx * fz, sx * fy - sy * fx
    return [sx, ux, -fx, 0.0,
            sy, uy, -fy, 0.0,
            sz, uz, -fz, 0.0,
            -(sx * ex + sy * ey + sz * ez), -(ux * ex + uy * ey + uz * ez), fx * ex + fy * ey + fz * ez, 1.0]


def mat_mul(a, b):
    out = [0.0] * 16
    for c in range(4):
        for r in range(4):
            s = 0.0
            for k in range(4):
                s += a[k * 4 + r] * b[c * 4 + k]
            out[c * 4 + r] = s
    return out


class Scene:
    def __init__(self):
        self.inst: list[float] = [0.0] * (N * 4)
        self.inst_buf = 0
        self.view_proj = 0
        self.yaw = 0.6
        self.pitch = 0.5
        self.dist = 38.0
        self.dragging = False
        self.frames = 0
        self.sim_ms = 0.0


scene = Scene()


def update(t):
    """The wave: the height and rotation of each cube, in Python."""
    inst = scene.inst
    half = SIDE / 2.0
    for i in range(SIDE):
        for j in range(SIDE):
            x = (i - half) * 1.0
            z = (j - half) * 1.0
            d = math.sqrt(x * x + z * z)
            k = (i * SIDE + j) * 4
            inst[k] = x
            inst[k + 1] = math.sin(d * 0.45 - t * 2.5) * 1.6
            inst[k + 2] = z
            inst[k + 3] = t + d * 0.1


def web_frame(ms: float) -> None:
    "export: web_frame"
    t = ms / 1000.0
    t0 = web.now()
    update(t)
    scene.sim_ms = scene.sim_ms * 0.95 + (web.now() - t0) * 0.05
    gl.bind_buffer(gl.ARRAY_BUFFER, scene.inst_buf)
    gl.buffer_sub_data(gl.ARRAY_BUFFER, 0, scene.inst)

    w = gl.drawing_width()
    h = gl.drawing_height()
    gl.viewport(0, 0, w, h)
    cp = math.cos(scene.pitch)
    eye_x = math.sin(scene.yaw) * cp * scene.dist
    eye_y = math.sin(scene.pitch) * scene.dist
    eye_z = math.cos(scene.yaw) * cp * scene.dist
    vp = mat_mul(perspective(0.8, w / h, 0.5, 200.0), look_at(eye_x, eye_y, eye_z))
    gl.uniform_matrix4fv(scene.view_proj, vp)
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
    gl.draw_arrays_instanced(gl.TRIANGLES, 0, 36, N)

    scene.frames += 1
    if scene.frames % 30 == 0:
        web.set_text("stats", f"{N} cubes · animation in Python: {scene.sim_ms:.3f} ms per frame")


def web_event(code: int) -> None:
    "export: web_event"
    if code == DRAG:
        scene.dragging = True
    elif code == UP:
        scene.dragging = False
    elif code == MOVE:
        if scene.dragging:
            scene.yaw -= web.movement_x() * 0.005
            scene.pitch = min(1.4, max(0.05, scene.pitch + web.movement_y() * 0.005))
    elif code == WHEEL:
        scene.dist = min(120.0, max(8.0, scene.dist + web.wheel_y() * 0.03))
        web.prevent_default()


def main():
    if not gl.context("c"):
        web.set_text("stats", "Este navegador no tiene WebGL2.")
        return
    prog = gl.compile_program(VS, FS)
    gl.use_program(prog)
    scene.view_proj = gl.get_uniform_location(prog, "view_proj")

    vao = gl.create_vertex_array()
    gl.bind_vertex_array(vao)
    mesh = gl.create_buffer()
    gl.bind_buffer(gl.ARRAY_BUFFER, mesh)
    gl.buffer_data(gl.ARRAY_BUFFER, cube_mesh(), gl.STATIC_DRAW)
    gl.enable_vertex_attrib_array(0)
    gl.vertex_attrib_pointer(0, 3, gl.FLOAT, False, 24, 0)
    gl.enable_vertex_attrib_array(1)
    gl.vertex_attrib_pointer(1, 3, gl.FLOAT, False, 24, 12)

    scene.inst_buf = gl.create_buffer()
    gl.bind_buffer(gl.ARRAY_BUFFER, scene.inst_buf)
    gl.buffer_data(gl.ARRAY_BUFFER, scene.inst, gl.DYNAMIC_DRAW)
    gl.enable_vertex_attrib_array(2)
    gl.vertex_attrib_pointer(2, 4, gl.FLOAT, False, 16, 0)
    gl.vertex_attrib_divisor(2, 1)

    gl.enable(gl.DEPTH_TEST)
    gl.enable(gl.CULL_FACE)
    gl.clear_color(0.04, 0.05, 0.07, 1.0)

    web.listen("c", "mousedown", DRAG)
    web.listen("window", "mouseup", UP)
    web.listen("window", "mousemove", MOVE)
    web.listen("c", "wheel", WHEEL)
    web.request_frames()
    web.log("cubes: " + str(N))


main()
