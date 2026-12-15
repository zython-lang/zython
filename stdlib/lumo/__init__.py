"""
lumo — real HTML and CSS interfaces inside a compiled binary.

The layout engine is litehtml (the same one a lightweight browser uses),
rasterization is SDL3 with lumo's own geometry, and text goes through FreeType
and HarfBuzz via SDL3_ttf. What JavaScript would do in a web application
—the state, the computation, the event handlers— is done here by compiled
Zython: there is no interpreter inside.

To write an application, subclass `View`:

    from lumo.app import View, Config, Fonts_, run
    from lumo.text import system_font

    class MyApp(View):
        def __init__(self):
            self.n = 0

        def html(self):
            return "<h1>" + str(self.n) + "</h1>"

        def css(self):
            return "h1 { color: #ff5b28; }"

        def on_click(self, id):
            self.n = self.n + 1

    fonts = Fonts_()
    fonts.add("sans-serif", system_font(), system_font(True))
    run(MyApp(), Config("my app", 800, 600), fonts)

The modules, from the bottom up:

    sdl        the bindings to SDL3 and SDL3_ttf
    html       the bridge to litehtml: document, draw commands, DOM
    style      colours, sizes and the chainable style
    css_text   CSS lexing: trimming, colours, functions
    css_fx     an element's animatable values
    css_decl   from a CSS declaration to those values
    css_sheet  rules, @keyframes, var(), calc(), clamp()
    text       fonts, metrics and the text texture cache
    paint      the rasterizer: geometry, gradients, shadows, clipping
    view       paints litehtml's draw commands with per-element effects
    anim       transitions and animations with CSS semantics
    select     text selection by dragging
    edit       editable text fields with undo
    form       checkboxes, radio buttons and drop-downs
    app        the window, the frame loop and the bridge to your code

This package carries everything it needs to work: the C++ shim over litehtml
in `shim/`, the engine and its HTML parser in `vendor/`, and the link flags in
its own `build.zy`, so a program that uses lumo does not have to declare any.
"""
