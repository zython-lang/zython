"""Test of the rasterizer without a screen: the geometry it generates.

None of this reaches SDL —the batch is never flushed—, so what is compared are
the vertices and indices each primitive produces.
"""

import lumo.paint as paint
from lumo.style import Color


def dump(p, every=1):
    n = p.nverts()
    print("V", n, "I", len(p.idx))
    i = 0
    while i < n:
        row = []
        k = 0
        while k < 8:
            # `+ 0.0`: drops the sign of a zero (a last-bit detail).
            row.append(round(p.verts[i * 8 + k], 4) + 0.0)
            k = k + 1
        print(row)
        i = i + every
    print("idx", p.idx[:12])


def main():
    p = paint.Painter(0, 2.0)
    p.rect(0.0, 0.0, 10.0, 10.0, Color(255, 0, 0, 255))
    dump(p)

    p = paint.Painter(0, 1.0)
    p.fill_rect4(1.0, 2.0, 30.0, 20.0, 4.0, 0.0, 8.0, 2.0,
                 Color(10, 20, 30, 200), 0.5)
    dump(p, 7)

    p = paint.Painter(0, 1.0)
    p.line(0.0, 0.0, 10.0, 5.0, 3.0, Color(1, 2, 3, 255))
    p.circle(5.0, 5.0, 4.0, Color(9, 8, 7, 128))
    dump(p, 5)

    p = paint.Painter(0, 1.0)
    p.borders(0.0, 0.0, 40.0, 30.0, 5.0, 5.0, 5.0, 5.0, 2.0, 3.0, 2.0, 3.0,
              Color(255, 0, 0, 255), Color(0, 255, 0, 255),
              Color(0, 0, 255, 255), Color(255, 255, 0, 255))
    dump(p, 11)

    p = paint.Painter(0, 1.0)
    stops = [paint.GradStop(0.0, Color(255, 0, 0, 255)),
             paint.GradStop(0.5, Color(0, 255, 0, 255)),
             paint.GradStop(1.0, Color(0, 0, 255, 255))]
    p.fill_linear(0.0, 0.0, 20.0, 20.0, 0.0, 0.0, 0.0, 0.0,
                  0.0, 0.0, 20.0, 0.0, stops)
    print("lin", p.nverts(), len(p.idx))
    for t in [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]:
        c = paint.sample_stops(stops, t)
        print(t, c.r, c.g, c.b, c.a)

    p = paint.Painter(0, 1.0)
    p.fill_radial(0.0, 0.0, 20.0, 20.0, 10.0, 10.0, 10.0, 8.0, stops)
    print("rad", p.nverts(), len(p.idx))
    p = paint.Painter(0, 1.0)
    p.fill_conic(0.0, 0.0, 20.0, 20.0, 10.0, 10.0, 0.0, stops)
    print("con", p.nverts(), len(p.idx))

    p = paint.Painter(0, 1.0)
    p.shadow(0.0, 0.0, 20.0, 10.0, 3.0, 6.0, 1.0, 0.0, 2.0,
             Color(0, 0, 0, 160))
    print("sha", p.nverts(), len(p.idx))

    p = paint.Painter(0, 1.0)
    p.bezier(0.0, 0.0, 5.0, 10.0, 15.0, -10.0, 20.0, 0.0, 2.0,
             Color(7, 7, 7, 255))
    print("bez", p.nverts(), len(p.idx))
    p = paint.Painter(0, 1.0)
    p.dashed_line(0.0, 0.0, 30.0, 0.0, 1.0, Color(1, 1, 1, 255))
    print("dash", p.nverts(), len(p.idx))

    # transform and clipping by shape
    p = paint.Painter(0, 1.0)
    p.set_transform(10.0, 10.0, 2.0, 2.0, 30.0, 5.0, -5.0)
    print(p.t_on, round(p.t_rot, 4),
          [round(v, 4) for v in [p.mat.a, p.mat.b, p.mat.c, p.mat.d,
                                 p.mat.e, p.mat.f]])
    x, y = p.xform(1.0, 1.0)
    print(round(x, 4), round(y, 4), round(p.mat.scale_of(), 4))
    m3 = paint.transform_about(0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 30.0, 20.0,
                               500.0, 40.0)
    # `+ 0.0`: the sign of a zero (-0.0) depends on the last bit of the
    # computation, which can change with a fused multiply-add.
    print([round(v, 6) + 0.0 for v in [m3.a, m3.b, m3.c, m3.d, m3.e, m3.f, m3.g,
                                       m3.h]])
    print([round(v, 6) + 0.0 for v in m3.apply(10.0, 10.0)])

    p = paint.Painter(0, 1.0)
    p.set_clip_poly([(0.0, 0.0), (0.0, 10.0), (10.0, 10.0), (10.0, 0.0)])
    p.rect(-5.0, -5.0, 20.0, 20.0, Color(3, 4, 5, 255))
    dump(p, 2)

    # recorte rectangular
    p = paint.Painter(0, 1.0)
    p.push_clip(0.0, 0.0, 100.0, 100.0)
    p.push_clip(50.0, 50.0, 100.0, 100.0)
    print(p.clip_stack)
    p.pop_clip()
    print(p.clip_stack)
    p.reset_clip()
    print(p.clip_stack, p.draw_calls)

    print(round(paint.identity().scale_of(), 4), paint.identity().is_identity())
    print(p.seg_for(0.0), p.seg_for(10.0), p.seg_for(200.0))


main()
