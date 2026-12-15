# lumo: desktop interfaces with HTML and CSS

`lumo` builds native desktop applications whose interface is real HTML and
CSS, while all the logic is your Python code compiled by Zython. There is no
browser and no interpreter inside: the HTML is laid out by litehtml, drawn by
lumo's own rasterizer on SDL3, and text goes through FreeType and HarfBuzz.

## Requirements

lumo uses SDL3 and SDL3_ttf from the system:

| System | Install |
|---|---|
| Debian, Ubuntu | `sudo apt install libsdl3-dev libsdl3-ttf-dev` |
| Fedora | `sudo dnf install SDL3-devel SDL3_ttf-devel` |
| Arch | `sudo pacman -S sdl3 sdl3_ttf` |
| macOS | `brew install sdl3 sdl3_ttf` |
| Windows | the SDL3 and SDL3_ttf development packages from libsdl.org |

The layout engine ships with lumo and is compiled the first time you build a
lumo program (that first build takes a while; later builds reuse it). Your
program does not need a `build.zy`: lumo carries its own link settings.

## A first application

```python
from lumo.app import View, Config, Fonts_, run
from lumo.text import system_font


class Counter(View):
    def __init__(self):
        self.n = 0

    def html(self):
        return ("<h1>" + str(self.n) + "</h1>"
                "<button data-action='plus'>+</button>")

    def css(self):
        return """
body { background: #0c0c10; color: #fff; font-family: sans-serif; padding: 40px; }
button { background: #ff5b28; border-radius: 10px; padding: 12px 24px;
         transition: transform 150ms ease-out; }
button:hover { transform: scale(1.06); }
"""

    def on_click(self, id):
        if id == "plus":
            self.n = self.n + 1


fonts = Fonts_()
fonts.add("sans-serif", system_font(), system_font(True))
run(Counter(), Config("Counter", 420, 320), fonts)
```

`zy run counter.py` opens the window; `zy build counter.py` produces a
standalone executable.

## The `View`

Subclass `View` and override what you need:

| Method | Called |
|---|---|
| `html(self)` | When the document has to be rebuilt (after a click, a key, or when you set `ctx.rebuild = True`). Returns the HTML. |
| `css(self)` | When the document is rebuilt. Returns the style sheet. |
| `on_click(self, id)` | A click on an element with that `id` or `data-action`. |
| `on_key(self, key, text)` | A key press (`key`, an SDL key code) or typed text (`text`). |
| `on_frame(self, ctx, doc)` | Once per frame, with the frame context (below) and the document. |
| `on_paint_bg(self, p, doc, w, h)` | Free drawing behind the document, like a `<canvas>` under the page. |
| `on_paint_fg(self, p, doc, w, h)` | Free drawing on top of the document (overlays, cursors). |

`doc.element_rect(selector)` returns `(found, x, y, width, height)` for any
element, the equivalent of `getBoundingClientRect`, so custom drawing can be
anchored to the layout.

### The frame context `ctx`

| Field | Meaning |
|---|---|
| `dt_ms`, `time_ms` | Time since the previous frame, and since start. |
| `width`, `height` | The viewport. |
| `mouse_x`, `mouse_y`, `pressed`, `buttons`, `mods` | The pointer, the buttons and the modifier keys. |
| `wheel_dx`, `wheel_dy` | Wheel movement this frame. `capture_wheel = True` keeps it for the app instead of scrolling. |
| `scroll` | The document scroll; assigning it scrolls. |
| `clicks`, `keys`, `dropped`, `composing` | This frame's clicks, key events, dropped files or text, and IME composition. |
| `focus` | The id of the focused element (it drives `:focus` in the CSS). |
| `rebuild` | Set to `True` to rebuild the HTML. |
| `jobs_done` | Background jobs that finished (see below). |

`ctx` also opens secondary windows (`open_window`, `set_window_content`,
`move_window`, `close_window`), file dialogs (`open_file`, `save_file`,
`pick_folder`, `chosen_files`) and sets the scroll of any scrollable box
(`scroll_of`, `set_scroll`).

### Background jobs

`ctx.start_job(kind, payload)` runs work on a worker thread and returns a job
id. The result arrives in `ctx.jobs_done` on a later frame, where changing the
application's state is safe; lumo rebuilds the HTML for you.
`JOB_READ_FILE` is built in; any other kind calls the function your program
exports as `lumo_job_run`.

## `Config`

`Config(title, width, height)` with these fields:

| Field | Default | Meaning |
|---|---|---|
| `scale` | `2.0` | Supersampling: 2 is smooth, 1 is fastest. |
| `bg` | dark | The window background colour. |
| `vsync`, `resizable` | `True` | |
| `reduced_motion`, `dark_theme` | `False`, `True` | Seen by the CSS through `@media (prefers-reduced-motion)` and `(prefers-color-scheme)`. |
| `tab_navigation` | `True` | Tab and Shift+Tab move the focus, Enter activates. |
| `subpixel_text` | `False` | ClearType-style text on RGB LCD panels (forces `scale = 1`). |
| `job_workers` | `2` | Worker threads for background jobs. |
| `max_frames`, `shot_path`, `shot_at_ms` | | Headless runs: stop after N frames and save a screenshot. |

## Fonts

`Fonts_().add(family, regular, bold="", italic="", fallback=False)` registers
a font family under the name the CSS uses. `lumo.text.system_font(bold,
mono)` finds a suitable system font. Families added with `fallback=True` are
used for characters the requested font does not have (emoji, CJK).

## What the CSS can do

Layout: block, inline, flexbox, tables, positioning, `overflow` with
scrolling, `@media`, `@font-face`. Visuals: colours, borders with per-corner
radius, linear and radial gradients with several stops, box shadows,
`opacity`, `transform` (translate, scale, rotate), `backdrop-filter: blur()`,
`filter`, images (PNG, JPEG, SVG). Animation: `transition` with timing
functions and `@keyframes` animations. Variables: `var()`, `calc()`,
`clamp()`. Pseudo-classes: `:hover`, `:active`, `:focus`, `:focus-within`,
`:nth-child`, and `::before`/`::after`.

## Forms and text fields

- `lumo.edit.Field` is an editable text field with a cursor, selection,
  clipboard, word movement and undo/redo. Your view renders it with
  `field.html(has_focus)` and feeds it key events.
- `lumo.form.Form` provides checkboxes, radio buttons and drop-down choices:
  `add_check`, `add_radio`, `add_choice`, then `check`, `radio` and `choice`
  render them, `click(action)` and `key(...)` update them, and `checked`,
  `chosen`, `value` read them. `form_css()` is a default style.

See `examples/login.py` for both in a complete application.

## Drawing

`on_paint_bg` and `on_paint_fg` receive the `lumo.paint.Painter` the engine
uses: rectangles, rounded rectangles, lines, polylines, gradients, shadows,
text and clipping. `examples/chart.py` draws a 50,000-candle financial chart
with zoom and pan this way, inside an HTML frame.

## Examples

`examples/counter.py`, `examples/login.py` (sign-in, sign-up and a dashboard
with real form fields), `examples/dashboard.py` (live metrics, glass effects,
animations) and `examples/chart.py` (a large canvas inside an HTML layout).
