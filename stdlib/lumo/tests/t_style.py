from lumo.style import S, rgb, rgba, Color, Size, px, pct, fill, auto, clampf
from lumo.style import SIZE_PX, SIZE_PCT, ROW, COL, CENTER, EASE_SPRING, ANIM_FADE_IN


def main():
    s = S().bg(rgb(0x1A1A1F)).pad(24).gap(12).radius(10).grow(1)
    print(s.bg_color.r, s.bg_color.g, s.bg_color.b, s.bg_color.a)
    print(s.pad_t, s.gap_v, s.radius_v, s.grow_v)

    base = S()
    d = base.bg(rgb(0xFF0000))
    print(base.bg_color.is_clear(), d.bg_color.r, d.bg_color.a)

    c = rgb(0xFF5B28)
    print(c.r, c.g, c.b)
    h = rgba(0xFF5B28, 0.5)
    print(h.a)

    m = Color(10, 20, 30, 255).mix(Color(210, 220, 230, 255), 0.5)
    print(m.r, m.g, m.b)
    print(Color(100, 100, 100, 255).lighten(0.5).r)
    print(Color(100, 100, 100, 255).darken(0.5).r)

    w = px(120)
    print(w.kind == SIZE_PX, w.value)
    print(pct(50).kind == SIZE_PCT, fill().kind, auto().kind)

    print(clampf(5.0, 0.0, 1.0), clampf(-1.0, 0.0, 1.0), clampf(0.5, 0.0, 1.0))

    chain = (S().row().items(CENTER).font(18).bold().wrap()
             .transition(200, EASE_SPRING).anim(ANIM_FADE_IN, 400, 50)
             .hover(rgb(0x222222)).hover_zoom(1.05).clickable())
    print(chain.dir == ROW, chain.align == CENTER, chain.font_size, chain.font_bold)
    print(chain.transition_ms, chain.ease_kind, chain.anim_kind, chain.anim_ms, chain.anim_delay)
    print(chain.hover_scale, chain.cursor_pointer, chain.wrap_text)

    g = S().gradient(rgb(0x000000), rgb(0xFFFFFF), 90)
    print(g.has_grad, g.grad_angle, g.grad_to.r)

    t = S().translate(5, 6).scale(2).rotate(45).blur(3).overflow_hidden()
    print(t.tx, t.ty, t.sx, t.sy, t.rot, t.blur_px, t.clip_children)

    print(S().opacity(2.0).opacity_v, S().opacity(-1.0).opacity_v)


main()
