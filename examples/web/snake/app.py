"""Snake in the browser: keyboard or touch, sound, and a saved high score.

    zy build app.py --target web
    python3 -m http.server -d zy-out/web 8000

The whole game is in Python: the state, the rules, the drawing (2D canvas)
and the sound (WebAudio). The high score is kept in localStorage between
visits.
"""
import random
import web
import webaudio

CELL = 24
COLS = 24
ROWS = 18
KEY = 1
TICK = 2
TOUCH_START = 3
TOUCH_END = 4


class Game:
    def __init__(self):
        self.cv = 0
        self.body: list[int] = []      # cells as y * COLS + x, the head last
        self.dx = 1
        self.dy = 0
        self.next_dx = 1
        self.next_dy = 0
        self.food = 0
        self.score = 0
        self.best = 0
        self.alive = False
        self.timer = 0
        self.tx = 0.0
        self.ty = 0.0

    def reset(self):
        self.body = [ROWS // 2 * COLS + 3, ROWS // 2 * COLS + 4, ROWS // 2 * COLS + 5]
        self.dx, self.dy = 1, 0
        self.next_dx, self.next_dy = 1, 0
        self.score = 0
        self.alive = True
        self.place_food()

    def place_food(self):
        while True:
            c = random.randrange(COLS * ROWS)
            if c not in self.body:
                self.food = c
                return

    def turn(self, dx, dy):
        # The snake cannot turn back on itself.
        if dx == -self.dx and dy == -self.dy:
            return
        self.next_dx, self.next_dy = dx, dy

    def step(self):
        if not self.alive:
            return
        self.dx, self.dy = self.next_dx, self.next_dy
        head = self.body[-1]
        x = head % COLS + self.dx
        y = head // COLS + self.dy
        if x < 0 or x >= COLS or y < 0 or y >= ROWS:
            self.die()
            return
        cell = y * COLS + x
        if cell in self.body[1:]:
            self.die()
            return
        self.body.append(cell)
        if cell == self.food:
            self.score += 1
            webaudio.tone(660.0 + self.score * 20.0, 0.08, 0.2, "square")
            self.place_food()
        else:
            self.body.pop(0)

    def die(self):
        self.alive = False
        webaudio.tone(140.0, 0.4, 0.3, "sawtooth")
        if self.score > self.best:
            self.best = self.score
            web.storage_set("snake.best", str(self.best))


game = Game()


def draw():
    c = game.cv
    web.fill_css(c, "#11141b")
    web.fill_rect(c, 0, 0, COLS * CELL, ROWS * CELL)
    web.fill_css(c, "#1a1f2a")
    for y in range(ROWS):
        for x in range(COLS):
            if (x + y) % 2 == 0:
                web.fill_rect(c, x * CELL, y * CELL, CELL, CELL)
    fx = game.food % COLS
    fy = game.food // COLS
    web.fill_css(c, "#ff5a5f")
    web.fill_circle(c, fx * CELL + CELL / 2, fy * CELL + CELL / 2, CELL * 0.35)
    n = len(game.body)
    for i in range(n):
        cell = game.body[i]
        shade = 120 + 135 * (i + 1) // n
        web.fill_style(c, 60, shade, 110)
        web.round_rect(c, cell % COLS * CELL + 2, cell // COLS * CELL + 2, CELL - 4, CELL - 4, 6)
        web.fill(c)
    web.set_text("score", f"Score: {game.score}   Best: {game.best}")
    if not game.alive:
        web.fill_style(c, 0, 0, 0, 150)
        web.fill_rect(c, 0, 0, COLS * CELL, ROWS * CELL)
        web.fill_css(c, "#ffffff")
        web.font(c, "bold 28px system-ui")
        web.text_align(c, "center")
        web.fill_text(c, "Press space or tap to play", COLS * CELL / 2, ROWS * CELL / 2)


def web_event(code: int) -> None:
    "export: web_event"
    if code == TICK:
        game.step()
        draw()
    elif code == KEY:
        k = web.event_key()
        if k == "ArrowUp" or k == "w":
            game.turn(0, -1)
        elif k == "ArrowDown" or k == "s":
            game.turn(0, 1)
        elif k == "ArrowLeft" or k == "a":
            game.turn(-1, 0)
        elif k == "ArrowRight" or k == "d":
            game.turn(1, 0)
        elif k == " " and not game.alive:
            webaudio.resume()
            game.reset()
        else:
            return
        web.prevent_default()
    elif code == TOUCH_START:
        game.tx = web.touch_x(0)
        game.ty = web.touch_y(0)
        web.prevent_default()
        if not game.alive:
            webaudio.resume()
            game.reset()
    elif code == TOUCH_END:
        dx = web.event_client_x() - game.tx
        dy = web.event_client_y() - game.ty
        if abs(dx) > abs(dy):
            game.turn(1 if dx > 0 else -1, 0)
        else:
            game.turn(0, 1 if dy > 0 else -1)


def main():
    game.cv = web.canvas("c")
    game.best = int(web.storage_get("snake.best", "0"))
    web.listen("window", "keydown", KEY)
    web.listen("c", "touchstart", TOUCH_START)
    web.listen("c", "touchend", TOUCH_END)
    game.timer = web.set_interval(110.0, TICK)
    draw()


main()
