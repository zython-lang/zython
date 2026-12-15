from lumo.css_fx import FxProps, Trans, Anim, FxRule, KeyFrame, KeyFrames, channel_of
from lumo.style import Color
from lumo.css_text import CH_TRANSFORM, CH_SPACING, LP_GAP, LP_FONT


def main():
    a = FxProps()
    a.opacity = 0.0
    a.has_opacity = True
    b = FxProps()
    b.opacity = 1.0
    b.has_opacity = True
    b.tx = 10.0
    b.has_transform = True

    m = a.merge(b)
    print(m.opacity, m.tx, m.has_transform, m.has_opacity)
    print(a.opacity, a.tx, a.has_transform)

    l = a.lerp(b, 0.5)
    print(l.opacity, l.tx)
    l0 = a.lerp(b, 0.0)
    l1 = a.lerp(b, 1.0)
    print(l0.opacity, l1.opacity)

    print(channel_of("transform"), channel_of("opacity"), channel_of("gap"), channel_of("zzz"))
    print(channel_of("all"), channel_of("box-shadow"), channel_of("background-color"))

    t = Trans()
    print(t.ms, t.ease, t.e4, t.ms_set)
    t2 = t.copy()
    t2.ms = 300.0
    print(t.ms, t2.ms)

    p = FxProps()
    print(len(p.clip_pts), len(p.lay), p.origin_x, p.bright, p.sat)

    # colores interpolados
    c = FxProps()
    c.col_text = Color(0, 0, 0, 255)
    c.has_color = True
    d = FxProps()
    d.col_text = Color(200, 100, 50, 255)
    d.has_color = True
    mid = c.lerp(d, 0.5)
    print(mid.col_text.r, mid.col_text.g, mid.col_text.b, mid.has_color)

    # layout properties as a bit mask
    e = FxProps()
    e.lay[LP_GAP] = 12.0
    e.lay_on = 1 << LP_GAP
    e.has_spacing = True
    f = FxProps()
    f.lay[LP_FONT] = 20.0
    f.lay_on = 1 << LP_FONT
    f.has_spacing = True
    g = e.merge(f)
    print(g.lay[LP_GAP], g.lay[LP_FONT], g.lay_on == ((1 << LP_GAP) | (1 << LP_FONT)))

    an = Anim()
    print(an.name == "", an.steps, an.loop, an.ease)

    r = FxRule("div", 0, -1, FxProps(), [Trans()], Anim())
    print(r.selector, r.state, r.pseudo, len(r.trans), len(r.elements))

    kf = KeyFrames("spin", [KeyFrame(0.0, FxProps()), KeyFrame(1.0, FxProps())])
    print(kf.name, len(kf.frames), kf.frames[1].at)


main()
