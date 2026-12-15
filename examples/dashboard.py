"""
A lumo demo: a system dashboard written in real HTML and CSS, with all the
logic in Python.

What it shows:

  * **Real layout**: flexbox, tables, borders, gradients, pseudo-classes such
    as `:hover`, units, `@media`. litehtml parses it and lays it out.
  * **Effects**: linear and radial gradients with several stops, shadows,
    per-corner radius, `backdrop-filter: blur()`, `transform`, `opacity`.
  * **Animation**: `transition` with easing on hover and `@keyframes` for the
    pulsing indicator and the moving bar.
  * **Python in the role of JavaScript**: the state, the computation (a load
    simulation with deterministic noise and a prime sieve that measures
    performance) and the event handlers are compiled code. There is no
    interpreter in here.

The data is recomputed every frame and injected into the HTML, which is only
parsed again when something has changed.
"""

import math

from lumo.app import View, Config, Fonts_, envvar, run
from lumo.text import system_font


def bar_svgish(pct):
    """A progress bar made of two divs, exactly as on the web."""
    return ("<div class='bar'><div class='bar-fill' style='width:" + str(pct)
            + "%'></div></div>")


def atof(s):
    """The digits of a string, as a number: enough to read an environment
    variable."""
    v = 0.0
    for ch in s:
        if ch >= "0" and ch <= "9":
            v = v * 10.0 + float(ord(ch) - 48)
    return v


class Dashboard(View):
    def __init__(self):
        self.tick = 0.0
        self.cpu = 34
        self.mem = 61
        self.net = 12
        self.primes = 0
        self.tab = 0
        self.running = True
        self.last_rebuild = 0.0

    # ── logic: what JavaScript would be doing ──
    def count_primes(self, limit):
        """Sieve of Eratosthenes: the compiled code does the hard work."""
        sieve = []
        for _ in range(limit + 1):
            sieve.append(True)
        n = 0
        i = 2
        while i <= limit:
            if sieve[i]:
                n = n + 1
                j = i * i
                while j <= limit:
                    sieve[j] = False
                    j = j + i
            i = i + 1
        return n

    def on_frame(self, ctx, doc):
        if not self.running:
            return
        self.tick = self.tick + ctx.dt_ms

        # Simulated metrics: deterministic waves of different frequencies.
        t = self.tick / 1000.0
        self.cpu = int(46.0 + 30.0 * math.sin(t * 0.9) + 12.0 * math.sin(t * 2.7))
        self.mem = int(58.0 + 14.0 * math.sin(t * 0.35 + 1.2))
        self.net = int(30.0 + 26.0 * math.sin(t * 1.6 + 0.4)
                       + 8.0 * math.cos(t * 4.1))
        if self.cpu < 2:
            self.cpu = 2
        if self.net < 2:
            self.net = 2

        # The HTML is rebuilt about 20 times a second, not every frame: the
        # animations take another path and need no new layout.
        if self.tick - self.last_rebuild > 50:
            self.last_rebuild = self.tick
            ctx.rebuild = True

    def on_click(self, id):
        if id == "tab-metrics":
            self.tab = 0
        elif id == "tab-system":
            self.tab = 1
        elif id == "pause":
            self.running = not self.running
        elif id == "bench":
            self.primes = self.count_primes(2000000)

    def on_key(self, key, text):
        if key == 32:     # space bar
            self.running = not self.running

    # ── the view ─────────────────────────────────────────
    def css(self):
        return """
* { box-sizing: border-box; }

body {
  background: #08080b;
  color: #e8e8ef;
  font-family: sans-serif;
  margin: 0;
  padding: 0;
}

/* a background with two colour blobs, like any modern landing page */
.aurora {
  height: 260px;
  background: radial-gradient(circle at 20% 10%, #ff5b2833, #08080b 60%);
}

.wrap { padding: 0 28px 32px 28px; margin-top: -210px; }

header { display: flex; align-items: center; gap: 14px; margin-bottom: 22px; }
.logo {
  width: 38px; height: 38px; border-radius: 11px;
  background: linear-gradient(135deg, #ff7a3d, #ff2f6e);
  box-shadow: 0 6px 22px rgba(255,90,40,0.45);
}
h1 { font-size: 22px; margin: 0; font-weight: bold; }
.sub { color: #7b7b8a; font-size: 13px; margin: 2px 0 0 0; }

nav { margin-left: 40px; display: flex; gap: 8px; }
.tab {
  padding: 8px 16px; border-radius: 9px; font-size: 13px;
  color: #9a9aa8; background: #14141b; border: 1px solid #22222e;
  transition: transform 160ms ease-out, background 160ms;
}
.tab:hover { transform: translateY(-2px); background: #1b1b25; }
.tab.on { color: #fff; background: #ff5b28; border-color: #ff5b28; }

/* the cards: frosted glass over the coloured background */
.grid { display: flex; gap: 16px; margin-bottom: 16px; }
.card {
  flex: 1;
  background: rgba(22,22,30,0.72);
  border: 1px solid #26262f;
  border-radius: 16px;
  padding: 20px;
  backdrop-filter: blur(18px);
  box-shadow: 0 10px 34px rgba(0,0,0,0.45);
  transition: transform 220ms ease-out, box-shadow 220ms ease-out;
}
.card:hover {
  transform: translateY(-6px) scale(1.015);
  box-shadow: 0 22px 60px rgba(0,0,0,0.62);
}
.label { color: #7b7b8a; font-size: 12px; margin: 0 0 6px 0; }
.value { font-size: 38px; font-weight: bold; margin: 0; }
.unit { font-size: 15px; color: #7b7b8a; }

.bar { height: 8px; background: #202029; border-radius: 5px; margin-top: 14px; }
.bar-fill {
  height: 8px; border-radius: 5px;
  background: linear-gradient(90deg, #ff5b28, #ffb020);
}
.bar-fill.cool { background: linear-gradient(90deg, #4dd6ff, #7c5cff); }
.bar-fill.warm { background: linear-gradient(90deg, #22c55e, #a3e635); }

/* pulsing indicator: real keyframes */
.dot {
  width: 9px; height: 9px; border-radius: 5px; background: #22c55e;
  animation: latido 1600ms ease-in-out infinite;
}
@keyframes latido {
  0%   { transform: scale(0.85); opacity: 0.55; }
  50%  { transform: scale(1.35); opacity: 1; }
  100% { transform: scale(0.85); opacity: 0.55; }
}

.panel {
  background: rgba(18,18,24,0.8);
  border: 1px solid #24242e;
  border-radius: 16px;
  padding: 22px;
  backdrop-filter: blur(14px);
}
.row { display: flex; gap: 16px; align-items: center; }
.spacer { flex: 1; }

table { width: 100%; }
td { padding: 9px 0; border-bottom: 1px solid #1e1e26; font-size: 13px; }
td.k { color: #7b7b8a; width: 190px; }
td.v { color: #dcdce6; }

.btn {
  padding: 10px 18px; border-radius: 10px; font-size: 13px;
  background: #ff5b28; color: #fff; border: 0;
  transition: transform 140ms ease-out, opacity 140ms;
}
.btn:hover { transform: scale(1.05); }
.btn.ghost { background: #1a1a23; color: #c9c9d6; border: 1px solid #2b2b38; }

.hint { color: #55555f; font-size: 12px; margin-top: 18px; }
code { font-family: monospace; color: #ffb020; }
"""

    def html(self):
        pause_txt = "Pause" if self.running else "Resume"
        tab0 = "tab on" if self.tab == 0 else "tab"
        tab1 = "tab on" if self.tab == 1 else "tab"

        if self.tab == 0:
            body_ = ("<div class='grid'>"
                     "  <div class='card'>"
                     "    <p class='label'>CPU</p>"
                     "    <p class='value'>" + str(self.cpu)
                     + "<span class='unit'>%</span></p>"
                     + bar_svgish(self.cpu)
                     + "  </div>"
                     "  <div class='card'>"
                     "    <p class='label'>Memory</p>"
                     "    <p class='value'>" + str(self.mem)
                     + "<span class='unit'>%</span></p>"
                     "    <div class='bar'><div class='bar-fill cool' style='width:"
                     + str(self.mem) + "%'></div></div>"
                     "  </div>"
                     "  <div class='card'>"
                     "    <p class='label'>Network</p>"
                     "    <p class='value'>" + str(self.net)
                     + "<span class='unit'> MB/s</span></p>"
                     "    <div class='bar'><div class='bar-fill warm' style='width:"
                     + str(self.net) + "%'></div></div>"
                     "  </div>"
                     "</div>")
        else:
            if self.primes == 0:
                primes_txt = "not run yet"
            else:
                primes_txt = str(self.primes) + " primes below 2,000,000"
            body_ = ("<div class='panel'>"
                     "  <table>"
                     "    <tr><td class='k'>Layout engine</td>"
                     "<td class='v'>litehtml, real HTML and CSS</td></tr>"
                     "    <tr><td class='k'>Rasterizer</td>"
                     "<td class='v'>SDL3 plus our own geometry, 2x supersampling</td></tr>"
                     "    <tr><td class='k'>Text</td>"
                     "<td class='v'>FreeType + HarfBuzz via SDL3_ttf</td></tr>"
                     "    <tr><td class='k'>Logic</td>"
                     "<td class='v'>Compiled by Zython, no interpreter</td></tr>"
                     "    <tr><td class='k'>Sieve of Eratosthenes</td><td class='v'>"
                     + primes_txt + "</td></tr>"
                     "  </table>"
                     "  <div class='row' style='margin-top:20px'>"
                     "    <button class='btn' data-action='bench'>Count primes</button>"
                     "    <span class='hint'>The computation runs in this same binary, "
                     "not in a scripting engine.</span>"
                     "  </div>"
                     "</div>")

        return ("<html><body>"
                "<div class='aurora'></div>"
                "<div class='wrap'>"
                "  <header>"
                "    <div class='logo'></div>"
                "    <div>"
                "      <h1>System dashboard</h1>"
                "      <p class='sub'>Real HTML and CSS, painted by Zython</p>"
                "    </div>"
                "    <nav>"
                "      <div class='" + tab0 + "' data-action='tab-metrics'>Metrics</div>"
                "      <div class='" + tab1 + "' data-action='tab-system'>System</div>"
                "    </nav>"
                "    <div class='spacer'></div>"
                "    <div class='row'>"
                "      <div class='dot'></div>"
                "      <button class='btn ghost' data-action='pause'>" + pause_txt
                + "</button>"
                "    </div>"
                "  </header>"
                + body_
                + "  <p class='hint'>Hover over the cards to see the transition. The "
                "green indicator uses <code>@keyframes</code>. The cards use "
                "<code>backdrop-filter: blur()</code> over the coloured "
                "background.</p>"
                "</div>"
                "</body></html>")


def main():
    fonts = Fonts_()
    fonts.add("sans-serif", system_font(), system_font(True))
    fonts.add("monospace", system_font(False, True), system_font(False, True))

    dash = Dashboard()
    if len(envvar("LUMO_TAB")) > 0:
        dash.tab = 1
    cfg = Config("lumo - system dashboard", 1060, 640)

    frames = envvar("LUMO_FRAMES")
    if len(frames) > 0:
        cfg.max_frames = int(atof(frames))
        cfg.vsync = False
    shot = envvar("LUMO_SHOT")
    if len(shot) > 0:
        cfg.shot_path = shot
        cfg.max_frames = 90
        at = envvar("LUMO_AT")
        if len(at) > 0:
            cfg.shot_at_ms = atof(at)
        cfg.vsync = False
        mx = envvar("LUMO_MOUSE_X")
        my = envvar("LUMO_MOUSE_Y")
        if len(mx) > 0:
            cfg.fake_mouse_x = atof(mx)
            cfg.fake_mouse_y = atof(my)
        cx = envvar("LUMO_CLICK_X")
        cy = envvar("LUMO_CLICK_Y")
        if len(cx) > 0:
            cfg.fake_click_x = atof(cx)
            cfg.fake_click_y = atof(cy)

    run(dash, cfg, fonts)


main()
