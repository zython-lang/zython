"""Particles on a canvas: physics in Python, at 60 frames per second.

    zy build app.py --target web
    python3 -m http.server -d zy-out/web 8000

The browser calls web_frame(t) every frame; the simulation advances in
(compiled) Python and draws with the 2D canvas. Moving the mouse pushes the
particles.
"""
import math
import random
import web

N = 4000
MOUSE = 1


class World:
    def __init__(self, w, h):
        self.w = w
        self.h = h
        self.x: list[float] = []
        self.y: list[float] = []
        self.vx: list[float] = []
        self.vy: list[float] = []
        self.hue: list[int] = []
        self.mx = -1000.0
        self.my = -1000.0
        self.last_t = 0.0
        self.sim_ms = 0.0
        self.frames = 0
        self.cv = 0
        self.rects: list[float] = []
        for i in range(N):
            self.x.append(random.random() * w)
            self.y.append(random.random() * h * 0.5)
            self.vx.append((random.random() - 0.5) * 4.0)
            self.vy.append((random.random() - 0.5) * 4.0)
            self.hue.append(i % 3)

    def step(self, dt):
        g = 0.25 * dt
        w = self.w
        h = self.h
        mx = self.mx
        my = self.my
        for i in range(N):
            vx = self.vx[i]
            vy = self.vy[i] + g
            dx = self.x[i] - mx
            dy = self.y[i] - my
            d2 = dx * dx + dy * dy
            if d2 < 6400.0 and d2 > 1.0:
                f = 40.0 / d2
                vx += dx * f
                vy += dy * f
            x = self.x[i] + vx * dt
            y = self.y[i] + vy * dt
            if x < 0.0:
                x = 0.0
                vx = -vx * 0.8
            elif x > w:
                x = w
                vx = -vx * 0.8
            if y > h:
                y = h
                vy = -vy * 0.75
            elif y < 0.0:
                y = 0.0
                vy = -vy
            self.x[i] = x
            self.y[i] = y
            self.vx[i] = vx * 0.999
            self.vy[i] = vy * 0.999


world = World(800.0, 500.0)


def draw():
    web.fill_style(world.cv, 12, 14, 20, 255)
    web.fill_rect(world.cv, 0.0, 0.0, world.w, world.h)
    colors = [(84, 160, 255), (255, 120, 90), (120, 230, 150)]
    for k in range(3):
        r, g, b = colors[k]
        web.fill_style(world.cv, r, g, b, 220)
        # All squares of one colour in a single call to the browser.
        rects = world.rects
        rects.clear()
        for i in range(N):
            if world.hue[i] == k:
                rects.append(world.x[i] - 1.5)
                rects.append(world.y[i] - 1.5)
                rects.append(3.0)
                rects.append(3.0)
        web.fill_rects(world.cv, rects)


def web_frame(t: float) -> None:
    "export: web_frame"
    dt = 1.0
    if world.last_t > 0.0:
        dt = min((t - world.last_t) / 16.6667, 3.0)
    world.last_t = t
    t0 = web.now()
    world.step(dt)
    world.sim_ms = world.sim_ms * 0.95 + (web.now() - t0) * 0.05
    draw()
    world.frames += 1
    if world.frames % 20 == 0:
        web.set_text("stats", str(N) + " particles · simulation " + f"{world.sim_ms:.3f}" + " ms per frame")


def web_event(code: int) -> None:
    "export: web_event"
    if code == MOUSE:
        world.mx = web.event_x()
        world.my = web.event_y()


def main():
    world.cv = web.canvas("c")
    world.w = web.canvas_width(world.cv)
    world.h = web.canvas_height(world.cv)
    web.listen("c", "mousemove", MOUSE)
    web.request_frames()
    web.log("particles: " + str(N))


main()
