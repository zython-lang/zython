"""
Sign-in, sign-up and a dashboard: real forms, with no validation at all.

This is the acid test for the dull but most used part of any interface: text
fields with focus, a blinking cursor, tabbing between fields, showing and
hiding the password, switching screens, and a dashboard with cards, a table
and bars.

The fields are not `<input>` elements: they are styled elements whose content
the application keeps. In a compiled library that is the natural way to do it
(the state lives in the program, not in the DOM), and it lets the cursor be an
`::after` with `@keyframes`, the focus be a class, and everything be animated
from the CSS.

Whatever you type is accepted: nothing is checked, on purpose.
"""

from lumo import sdl
from lumo.app import View, Config, Fonts_, envvar, run
from lumo.edit import Field, K_TAB, K_ENTER
from lumo.form import Form, form_css
from lumo.text import system_font


class Access(View):
    def __init__(self):
        self.screen = 0      # 0 sign-in · 1 sign-up · 2 dashboard
        # Real fields: cursor, selection, Home/End, Ctrl+A/C/V/X. The logic is
        # in `lumo.edit`; here we only decide which one has the focus.
        self.fields: list[Field] = []
        self.fields.append(Field())               # email
        self.fields.append(Field(True))           # password
        self.fields.append(Field())               # name
        self.fields.append(Field(True))           # repeat
        self.labels: list[str] = ["Email", "Password", "Name",
                                  "Repeat the password"]
        self.focus = 0
        self.show_pass = False
        self.form = Form()
        self.form.add_check("remember", True)
        self.form.add_choice("plan", ["Free", "Pro", "Team"], 0)
        self.t = 0.0
        self.entry = 0.0     # progress of the dashboard's entrance
        self.script_step = -1   # headless test: which step comes next
        self.buf = bytearray()

    # ═════════════════════════════════════════════════════
    #  Events
    # ═════════════════════════════════════════════════════
    def on_click(self, id):
        # Controls keep their own clicks; the rest belong to the app.
        if self.form.click(id):
            return
        if id == "field-0":
            self.focus = 0
        elif id == "field-1":
            self.focus = 1
        elif id == "field-2":
            self.focus = 2
        elif id == "field-3":
            self.focus = 3
        elif id == "submit":
            self.screen = 2
            self.entry = 0.0
        elif id == "go-register":
            self.screen = 1
            self.focus = 2
        elif id == "go-login":
            self.screen = 0
            self.focus = 0
        elif id == "toggle-pass":
            self.show_pass = not self.show_pass
        elif id == "logout":
            self.screen = 0
            self.focus = 0

    def n_campos(self):
        return 4 if self.screen == 1 else 2

    def on_frame(self, ctx, doc):
        self.t = self.t + ctx.dt_ms
        if self.script_step >= 0:
            self.run_script(ctx)
        # Secret fields show dots unless asked to show the text.
        self.fields[1].secret = not self.show_pass
        self.fields[3].secret = not self.show_pass
        # This is what drives the `:focus` of the CSS.
        ctx.focus = ("field-" + str(self.focus)) if self.screen != 2 else ""
        # The app handles Tab, not the runtime: here the focus is not an
        # element of the document but which of the four fields is active, and
        # only the app knows that. Otherwise the runtime would take Tab to move
        # between focusable elements and the `K_TAB` branch below would never
        # run.
        ctx.capture_tab = self.screen != 2

        # The full events are used instead of `on_key`: the modifiers are
        # needed for Shift+arrow and Ctrl+C, and so is knowing whether the key
        # was released or is repeating.
        if self.screen != 2:
            for k in ctx.keys:
                if not k.down:
                    continue
                if k.key == K_ENTER:
                    self.screen = 2
                    self.entry = 0.0
                    ctx.rebuild = True
                    break
                if k.key == K_TAB:
                    step_ = -1 if k.shift() else 1
                    self.focus = ((self.focus + step_ + self.n_campos())
                                  % self.n_campos())
                    ctx.rebuild = True
                    continue
                if self.fields[self.focus].key_event(k.key, k.text, k.down,
                                                     k.mods):
                    ctx.rebuild = True

            # A click on a field: besides giving it the focus, it puts the
            # cursor where the pointer landed, as in any text field.
            for c in ctx.clicks:
                if c.id.find("field-") != 0:
                    continue
                idx = ord(c.id[6]) - 48
                if idx < 0 or idx >= len(self.fields):
                    continue
                ok, bx, by, bw, bh = doc.element_rect("#" + c.id + " .box")
                if ok and bw > 1:
                    frac = (c.x - bx - 13.0) / (bw - 26.0)
                    self.fields[idx].caret_at(frac)
                    ctx.rebuild = True
        if self.screen == 2 and self.entry < 1:
            self.entry = self.entry + ctx.dt_ms / 500.0
            if self.entry > 1:
                self.entry = 1.0
            ctx.rebuild = True

    def run_script(self, ctx):
        """Script for the headless run: types, corrects and navigates.

        It queues real SDL events, the only way to check that what is typed
        reaches the field along the whole path.
        """
        self.script_step = self.script_step + 1
        if self.script_step == 2:
            self.buf = sdl.cstr("hello@lumo.dev")
            sdl.push_text_event(sdl.addr_of(self.buf))
        elif self.script_step == 5:
            sdl.push_key_event(8)     # backspace
        elif self.script_step == 8:
            sdl.push_key_event(9)     # tab: to the next field
        elif self.script_step == 11:
            self.buf = sdl.cstr("secret1")
            sdl.push_text_event(sdl.addr_of(self.buf))
        elif self.script_step == 14:
            print("  email    :", self.fields[0].text())
            print("  password :", self.fields[1].text())
            print("  focused  :", self.focus)

    # ═════════════════════════════════════════════════════
    #  Styles
    # ═════════════════════════════════════════════════════
    def css(self):
        # The module's styles first, so the rules below can override them.
        return form_css() + """
:root { --ease: cubic-bezier(.22,.61,.36,1);
        --ease-out: cubic-bezier(.16,1,.3,1);
        --bg:#0a0b12; --panel:#12141d; --line:#242838; --fg:#e9ebf4;
        --dim:#8b90a6; --acc:#5b8cff; --ok:#26c882; }
* { box-sizing:border-box; }
body { margin:0; min-height:100vh; background:var(--bg); color:var(--fg);
       font-family:sans-serif; font-size:14px; }

/* ── sign-in ────────────────────────────────────── */
.screen { height:100vh; display:flex; align-items:center;
            justify-content:center; padding:40px 20px; }
.card { width:400px; background:var(--panel); border:1px solid var(--line);
           padding:34px 32px 28px; position:relative; overflow:hidden; }
/* the light that sweeps the top edge of the card */
.card::before { content:''; position:absolute; top:0; left:0; height:2px;
           width:100%;
           background:linear-gradient(90deg,transparent,var(--acc),transparent);
           transform: translateX(-100%);
           animation: sweep 2.6s var(--ease-out) infinite; }
@keyframes sweep { 0% { transform: translateX(-100%); }
                    100% { transform: translateX(100%); } }

.stamp { display:flex; align-items:center; gap:10px; margin-bottom:24px; }
.stamp .dot { width:11px; height:11px; background:var(--acc); }
.stamp span { font-size:16px; font-weight:600; letter-spacing:.01em; }
h1 { font-size:26px; margin:0 0 6px; letter-spacing:-.02em; }
.sub { color:var(--dim); font-size:13.5px; margin:0 0 26px; }

.field { display:block; margin-bottom:16px; }
.field .et { display:block; font-family:mono; font-size:11.5px;
             letter-spacing:.12em; color:var(--dim); margin-bottom:7px;
             transition: color .3s var(--ease); }
.field .box { display:flex; align-items:center; height:44px; padding:0 13px;
       background:#0d0f18; border:1px solid var(--line);
       font-family:mono; font-size:14px; position:relative; overflow:hidden;
       transition: border-color .3s var(--ease), background .3s var(--ease); }
/* the underline that grows from the left when the field takes the focus */
.field .box::after { content:''; position:absolute; left:0; bottom:0;
       width:100%; height:2px; background:var(--acc);
       transform: scaleX(0); transform-origin:left;
       transition: transform .45s var(--ease-out); }
.field.focus .box { border-color:#39405c; background:#101322; }
.field.focus .box::after { transform: scaleX(1); }
.field.focus .et { color:var(--acc); }
.field .box:hover { border-color:#39405c; }
.val { color:var(--fg); }
.ph { color:#4a4f66; }
/* `lumo.edit` emits the cursor and the selection as `<span>`s; how they look
   and blink is decided here, exactly as on the web. */
.caret { display:inline-block; width:1px; height:1em; background:var(--acc);
         vertical-align:text-bottom; animation: blink 1.05s steps(1) infinite; }
@keyframes blink { 0% { opacity:1; } 50% { opacity:0; } 100% { opacity:1; } }
.sel { background:#2a3a6b; color:#fff; }
.field:focus-within .box { border-color:#39405c; }
.eye_btn { margin-left:auto; color:var(--dim); font-family:mono; font-size:11px;
       padding-left:10px; transition: color .25s var(--ease); }
.eye_btn:hover { color:var(--fg); }

.row_ { display:flex; align-items:center; gap:9px; margin:4px 0 18px; }
.row_ .lm-label { color:var(--dim); font-size:13px; }
.lm-choice { width:100%; }

.btn { display:flex; align-items:center; justify-content:center; height:46px;
       background:var(--acc); color:#04081a; font-weight:600; font-size:14.5px;
       position:relative; overflow:hidden;
       transition: color .35s var(--ease); }
.btn::after { content:''; position:absolute; inset:0; background:var(--fg);
       z-index:-1; transform: translateY(101%);
       transition: transform .45s var(--ease-out); }
.btn:hover::after { transform: translateY(0); }
.alt { text-align:center; color:var(--dim); font-size:13px; margin-top:18px; }
.alt a { color:var(--acc); position:relative; }
.alt a::after { content:''; position:absolute; left:0; bottom:-3px;
       width:100%; height:1px; background:var(--acc);
       transform: scaleX(0); transform-origin:right;
       transition: transform .35s var(--ease-out); }
.alt a:hover::after { transform: scaleX(1); transform-origin:left; }

/* ── dashboard ──────────────────────────────────────── */
.app { display:flex; min-height:100vh; }
.side { width:210px; background:var(--panel); border-right:1px solid var(--line);
           padding:22px 0; }
.side .stamp { padding:0 22px; }
.nav a { display:block; padding:10px 22px; color:var(--dim); font-size:13.5px;
         border-left:2px solid transparent;
         transition: color .3s var(--ease), border-color .3s var(--ease),
                     background .3s var(--ease), padding-left .3s var(--ease); }
.nav a:hover { color:var(--fg); background:#161925; padding-left:26px; }
.nav a.on { color:var(--fg); border-left-color:var(--acc); background:#161925; }

.main { flex:1; padding:26px 30px; }
.head { display:flex; align-items:center; margin-bottom:24px; }
.head h2 { margin:0; font-size:22px; }
.grow { flex:1; }
.user { display:flex; align-items:center; gap:10px; color:var(--dim);
           font-size:13px; }
.avatar { width:30px; height:30px; background:var(--acc); color:#04081a;
          display:flex; align-items:center; justify-content:center;
          font-weight:600; font-size:13px; }

.kpis { display:grid; grid-template-columns:repeat(4,1fr); gap:14px;
        margin-bottom:22px; }
.kpi { background:var(--panel); border:1px solid var(--line); padding:16px 18px;
       opacity:0; transform: translateY(14px);
       transition: opacity .6s var(--ease-out), transform .6s var(--ease-out),
                   border-color .3s var(--ease); }
.kpi.is-in { opacity:1; transform: translateY(0); }
.kpi:hover { border-color:#39405c; }
.kpi .k { font-family:mono; font-size:11px; letter-spacing:.12em;
          color:var(--dim); }
.kpi .v { font-size:27px; margin-top:9px; letter-spacing:-.02em; }
.kpi .d { font-size:12px; margin-top:4px; color:var(--ok); }
.kpi:nth-child(2) { transition-delay:.06s; }
.kpi:nth-child(3) { transition-delay:.12s; }
.kpi:nth-child(4) { transition-delay:.18s; }

.two { display:grid; grid-template-columns:1.6fr 1fr; gap:14px; }
.panel { background:var(--panel); border:1px solid var(--line); padding:18px; }
.panel h3 { margin:0 0 16px; font-size:15px; font-weight:600; }
.bars { display:flex; align-items:flex-end; gap:10px; height:170px; }
.bar { flex:1; background:linear-gradient(180deg,var(--acc),#2b3f7d);
         transition: transform .4s var(--ease-out), background .3s var(--ease); }
.bar:hover { background:linear-gradient(180deg,#8fb0ff,#3d55a6); }
.table div { display:flex; padding:9px 0; border-bottom:1px solid #1b1e2b;
             font-size:13px; color:var(--dim);
             transition: padding-left .3s var(--ease), color .3s var(--ease); }
.table div:hover { padding-left:8px; color:var(--fg); }
.table b { font-weight:400; color:var(--fg); }
.st { margin-left:auto; color:var(--ok); font-family:mono; font-size:12px; }
"""

    # ═════════════════════════════════════════════════════
    #  Views
    # ═════════════════════════════════════════════════════
    def html(self):
        if self.screen == 2:
            return self.dashboard()
        reg = self.screen == 1
        title = "Create account" if reg else "Sign in"
        if reg:
            subtitle = "Three fields and you are done. None of it is checked."
        else:
            subtitle = "Type anything you like: everything is accepted, on purpose."
        out = ("<div class='screen'><div class='card'>"
               "<div class='stamp'><span class='dot'></span>"
               "<span>Lumo ID</span></div>"
               "<h1>" + title + "</h1>"
               "<p class='sub'>" + subtitle + "</p>")
        if reg:
            out = out + self.field(2, False)
        out = out + self.field(0, False) + self.field(1, True)
        if reg:
            out = out + self.field(3, True)

        out = (out
               + "<div class='row_'>" + self.form.choice("plan") + "</div>"
               + "<div class='row_'>"
               + self.form.check("remember", "Keep me signed in") + "</div>"
               + "<div class='btn' data-action='submit'>"
               + ("Create account" if reg else "Sign in") + "</div>")
        if reg:
            out = out + ("<p class='alt'>Already have an account? "
                         "<a data-action='go-login'>Sign in</a></p>")
        else:
            out = out + ("<p class='alt'>No account yet? "
                         "<a data-action='go-register'>Create one</a></p>")
        return out + "</div></div>"

    def field(self, i, secret):
        focused = self.focus == i
        cls = " focus" if focused else ""
        text = "<span class='val'>" + self.fields[i].html(focused) + "</span>"
        if self.fields[i].is_empty() and not focused:
            text = "<span class='ph'>" + self.labels[i] + "</span>"
        eye_btn = ""
        if secret:
            eye_btn = ("<span class='eye_btn' data-action='toggle-pass'>"
                       + ("hide" if self.show_pass else "show") + "</span>")
        return ("<label id='field-" + str(i) + "' class='field" + cls
                + "' data-action='field-" + str(i) + "'>"
                "<span class='et'>" + self.labels[i].upper() + "</span>"
                "<span class='box'>" + text + eye_btn + "</span></label>")

    def dashboard(self):
        inn = " is-in" if self.entry > 0 else ""
        name_ = self.fields[2].text()
        if len(name_) == 0:
            name_ = self.fields[0].text()
        if len(name_) == 0:
            name_ = "guest"
        initial = name_[0].upper() if len(name_) > 0 else "?"

        bars = ""
        heights = [38, 64, 52, 88, 71, 100, 83, 59, 76, 94, 67, 81]
        for i in range(len(heights)):
            bars = bars + ("<span class='bar' style='height:"
                           + str(heights[i]) + "%'></span>")

        rows = ""
        names = ["Data migration", "Search index", "Nightly build",
                 "Backup", "Cache cleanup"]
        for i in range(len(names)):
            rows = rows + ("<div><b>" + names[i] + "</b>"
                           "<span class='st'>ok</span></div>")

        return ("<div class='app'>"
                "<div class='side'>"
                "<div class='stamp'><span class='dot'></span>"
                "<span>Lumo ID</span></div>"
                "<div class='nav' style='margin-top:20px'>"
                "<a class='on'>Overview</a><a>Projects</a><a>Activity</a>"
                "<a>Team</a><a>Settings</a>"
                "<a data-action='logout'>Sign out</a>"
                "</div></div>"
                "<div class='main'>"
                "<div class='head'><h2>Overview</h2><span class='grow'></span>"
                "<span class='user'><span class='avatar'>" + initial + "</span>"
                + name_ + "</span></div>"
                "<div class='kpis'>"
                + self.kpi(inn, "USERS", "18,402", "+12.4% monthly")
                + self.kpi(inn, "SESSIONS", "94,771", "+3.1% weekly")
                + self.kpi(inn, "REVENUE", "$62,310", "+8.7% monthly")
                + self.kpi(inn, "ERRORS", "0.04%", "-0.02 pp")
                + "</div>"
                "<div class='two'>"
                "<div class='panel'><h3>Sessions per month</h3>"
                "<div class='bars'>" + bars + "</div></div>"
                "<div class='panel'><h3>Recent tasks</h3>"
                "<div class='table'>" + rows + "</div></div>"
                "</div></div></div>")

    def kpi(self, inn, k, v, d):
        return ("<div class='kpi" + inn + "'><div class='k'>" + k + "</div>"
                "<div class='v'>" + v + "</div><div class='d'>" + d
                + "</div></div>")


def main():
    fonts = Fonts_()
    fonts.add("sans-serif", system_font(), system_font(True))
    fonts.add("mono", system_font(False, True), system_font(False, True))
    acc = Access()
    cfg = Config("lumo - sign in", 1180, 760)
    cfg.resizable = True

    shot = envvar("LUMO_SHOT")
    if len(shot) > 0:
        cfg.shot_path = shot
        cfg.max_frames = 40
        cfg.vsync = False
        cfg.force_size = True
        if len(envvar("LUMO_SCRIPT")) > 0:
            acc.script_step = 0
            cfg.max_frames = 18
        p = envvar("LUMO_SCREEN")
        if len(p) > 0:
            acc.screen = int(p)
            acc.fields[0].set_text("hello@lumo.dev")
            acc.fields[1].set_text("forgotit")
            acc.fields[2].set_text("Octavio")
        mx = envvar("LUMO_MOUSE_X")
        my = envvar("LUMO_MOUSE_Y")
        if len(mx) > 0:
            cfg.fake_mouse_x = float(int(mx))
            cfg.fake_mouse_y = float(int(my))
    run(acc, cfg, fonts)


main()
