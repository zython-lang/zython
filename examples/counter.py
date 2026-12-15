"""A minimal lumo app: real HTML and CSS, with the logic in Python."""

from lumo.app import View, Config, Fonts_, envvar, run
from lumo.text import system_font


class Counter(View):
    def __init__(self):
        self.n = 0

    def html(self):
        return ("<div class='card'>"
                "  <h1>" + str(self.n) + "</h1>"
                "  <div class='row'>"
                "    <button data-action='minus'>-</button>"
                "    <button data-action='plus'>+</button>"
                "  </div>"
                "</div>")

    def css(self):
        return """
body { background:#0c0c10; font-family:sans-serif; padding:40px; }
.card { background:#17171f; border:1px solid #2a2a36; border-radius:16px;
        padding:28px; width:260px; box-shadow: 0 10px 40px rgba(0,0,0,0.5); }
h1 { color:#fff; font-size:56px; margin:0 0 18px 0; text-align:center; }
.row { display:flex; gap:10px; }
button { background:#ff5b28; color:#fff; border:0; border-radius:10px;
         padding:12px 0; font-size:20px; width:115px; text-align:center;
         transition: transform 150ms ease-out; }
button:hover { transform: scale(1.06); }
"""

    def on_click(self, id):
        if id == "plus":
            self.n = self.n + 1
        elif id == "minus":
            self.n = self.n - 1


def main():
    fonts = Fonts_()
    fonts.add("sans-serif", system_font(), system_font(True))
    counter = Counter()
    cfg = Config("lumo - counter", 420, 320)
    # Headless mode, to check the app without a window: LUMO_SHOT=file.bmp
    shot = envvar("LUMO_SHOT")
    if len(shot) > 0:
        cfg.shot_path = shot
        cfg.max_frames = 30
        cfg.fake_mouse_x = 300.0
        cfg.fake_mouse_y = 240.0
        cx = envvar("LUMO_CLICK_X")
        cy = envvar("LUMO_CLICK_Y")
        if len(cx) > 0:
            cfg.fake_click_x = float(int(cx))
            cfg.fake_click_y = float(int(cy))
        cfg.vsync = False
    run(counter, cfg, fonts)


main()
