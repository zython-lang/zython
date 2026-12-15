# Un fotograma de los cubos (examples/web/cubes): perspective, look_at y
# mat_mul crean listas temporales cada vez, y el texto con `f"{x:.3f}"` otra
# cadena. Nada de eso puede dejar memoria detrás: con 20 000 fotogramas la
# memoria del módulo no crece. Comprueba la liberación de los temporales
# (`mat_mul(perspective(...), look_at(...))`, `[0.0] * 16`, el formato de
# floats) y no solo que el recolector acabe pasando.
import math
import web

SIDE = 40
N = SIDE * SIDE
TICK = 1


def test_done() -> None:
    "js: test_done"
    return None


def test_mem_kb() -> float:
    "js: test_mem_kb"
    return 0.0


def perspective(fovy, aspect, near, far):
    f = 1.0 / math.tan(fovy / 2.0)
    nf = 1.0 / (near - far)
    return [f / aspect, 0.0, 0.0, 0.0,
            0.0, f, 0.0, 0.0,
            0.0, 0.0, (far + near) * nf, -1.0,
            0.0, 0.0, 2.0 * far * near * nf, 0.0]


def look_at(ex, ey, ez):
    """Cámara en (ex, ey, ez) mirando al origen, con Y hacia arriba."""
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
    """La ola: la altura y el giro de cada cubo, en Python."""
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




class Run:
    def __init__(self):
        self.n = 0
        self.mem0 = 0.0
        self.sum = 0.0
        self.upd = 0.0
        self.ups = 0


run = Run()


def frame(ms: float) -> None:
    t = ms / 1000.0
    t0 = web.now()
    update(t)
    run.upd += web.now() - t0
    run.ups += 1
    cp = math.cos(scene.pitch)
    eye_x = math.sin(scene.yaw) * cp * scene.dist
    eye_y = math.sin(scene.pitch) * scene.dist
    eye_z = math.cos(scene.yaw) * cp * scene.dist
    vp = mat_mul(perspective(0.8, 1.5, 0.5, 200.0), look_at(eye_x, eye_y, eye_z))
    run.sum += vp[0]
    scene.frames += 1
    if scene.frames % 30 == 0:
        web.set_text("d", f"{N} cubos {scene.sim_ms:.3f}")


def web_event(code: int) -> None:
    "export: web_event"
    for k in range(20):
        frame(run.n * 16.0)
        run.n += 1
    if run.n == 400:
        run.mem0 = test_mem_kb()
    if run.n >= 20000:
        grow = test_mem_kb() - run.mem0
        print("frames", run.n)
        print("estable", grow < 256.0)
        test_done()
    else:
        web.set_timeout(0.0, TICK)


def main():
    web.set_timeout(0.0, TICK)


main()
