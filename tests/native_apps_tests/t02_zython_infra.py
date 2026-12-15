import math
import queue
import threading

import zython.window as zwin
import zython.gfx2d as gfx
import zython.font as zfont
import zython.ui as zui
import zython.textbuf as ztb
import zython.audio as zaud
import zython.codecs as zcod
import zython.gameloop as zgl

# 1. zython.window (headless lifecycle, clipboard, framebuffer, synthetic events, GPU surface)
zwin.set_clipboard("hello-zython")
clip_ok = (zwin.get_clipboard() == "hello-zython")
with zwin.Window(32, 24, title="Smoke", headless=True) as w:
    w.set_title("Smoke2")
    surf = gfx.Surface(32, 24)
    surf.clear(gfx.Color(10, 20, 30, 255))
    grad = gfx.LinearGradient(0, 0, 32, 0, [(0.0, gfx.Color(255, 0, 0)), (1.0, gfx.Color(0, 0, 255))])
    p = gfx.Path()
    p.rounded_rect(4, 4, 24, 16, 4)
    surf.fill_path(p, grad)
    surf.draw_circle(16, 12, 5, gfx.Color(255, 255, 255, 180))
    w.present(surf)
    fb = w.read_rgba()
    w.push_event("mouse_down", 10, 12, "")
    w.push_event("text", 0, 0, "A")
    w.push_event("close", 0, 0, "")
    evs = w.poll_events()
    ginfo = w.gpu_surface()
    win_ok = (clip_ok and len(fb) == 32 * 24 * 4 and fb[0] == 10 and
              len(evs) == 3 and evs[0].kind == "mouse_down" and evs[0].x == 10 and
              evs[1].text == "A" and not w.open and ginfo.api_hint() == "software")
print("window+gfx2d:", win_ok)

# 2. zython.gfx2d transforms & filters
m = gfx.Matrix2D.translate(10, 20).multiply(gfx.Matrix2D.scale(2, 3))
tx, ty = m.transform_point(3, 4)
ix, iy = m.invert().transform_point(tx, ty)
surf2 = gfx.Surface(16, 16)
surf2.clear(gfx.Color(100, 150, 200, 255))
surf2.invert()
c_inv = surf2.get_pixel(5, 5)
surf2.box_blur(1)
surf3 = surf2.resize_bilinear(8, 8)
print("gfx_xform_filter:", abs(tx - 16.0) < 1e-6 and abs(ty - 32.0) < 1e-6 and
      abs(ix - 3.0) < 1e-6 and abs(iy - 4.0) < 1e-6 and
      c_inv.r == 155 and c_inv.g == 105 and c_inv.b == 55 and surf3.width == 8)

# 3. zython.font (pure-Zython TrueType parser + glyph rasterizer + ligatures + BiDi + wrap)
fnt = zfont.Font.default()
mw, mh = fnt.measure("Hello office", 18.0)
bm = fnt.rasterize_glyph(ord("A"), 24.0)
cov_sum = sum(bm.alpha)
wrapped = fnt.wrap_text("alpha beta gamma delta epsilon", 16.0, 90.0)
bidi_out = zfont.reorder_bidi("ab \u05d0\u05d1 cd")
fsurf = gfx.Surface(120, 40)
fsurf.clear(gfx.Color(0, 0, 0, 255))
fnt.draw_text(fsurf, "Hi!", 4.0, 28.0, 20.0, gfx.Color(255, 255, 255, 255))
lit_px = 0
for i in range(0, len(fsurf.pixels), 4):
    if fsurf.pixels[i] > 0:
        lit_px += 1
print("font:", mw > 20.0 and mh > 10.0 and bm.width > 5 and cov_sum > 2000 and
      len(wrapped) >= 2 and "\u05d1\u05d0" in bidi_out and lit_px > 20)

# 4. zython.ui (retained layout/events + immediate mode)
clicked = [0]
btn = zui.Button("Run", on_click=lambda: clicked.__setitem__(0, clicked[0] + 1), width=80, height=28)
chk = zui.Checkbox("Opt", checked=False)
sld = zui.Slider(0.0, 100.0, 25.0, width=100, height=20)
inp = zui.TextInput("", width=120, height=24)
tree = zui.TreeView([zui.TreeNode("root", [zui.TreeNode("leaf")])], width=120, height=60)
col = zui.Column([btn, chk, sld, inp, tree], spacing=4, padding=4)
col.layout(zui.Rect(0, 0, 200, 220))
col.handle_event(zui.UIEvent("mouse_down", btn.rect.x + 5, btn.rect.y + 5))
col.handle_event(zui.UIEvent("mouse_up", btn.rect.x + 5, btn.rect.y + 5))
col.handle_event(zui.UIEvent("mouse_down", chk.rect.x + 5, chk.rect.y + 5))
col.handle_event(zui.UIEvent("mouse_down", sld.rect.x + sld.rect.w * 0.75, sld.rect.y + 10))
col.handle_event(zui.UIEvent("mouse_down", inp.rect.x + 5, inp.rect.y + 5))
col.handle_event(zui.UIEvent("text", text="zy"))
usurf = gfx.Surface(200, 220)
usurf.clear(zui.Theme.dark().bg)
col.render(usurf, zui.Theme.dark(), fnt)
im = zui.ImGui(zui.Theme.light(), fnt)
im.begin_frame(usurf, [zui.UIEvent("mouse_down", 20, 20), zui.UIEvent("mouse_up", 20, 20)])
im_clicked = im.button("OK", 80, 26)
im.end_frame()
print("ui:", clicked[0] == 1 and chk.checked and abs(sld.value - 75.0) < 1.0 and
      inp.text == "zy" and im_clicked)

# 5. zython.textbuf (piece table + multi-cursor + grouped undo/redo + incremental highlighter)
ed = ztb.MultiCursorEditor("foo\nbar\nbaz")
ed.set_cursor(0)
ed.add_cursor(4)
ed.add_cursor(8)
ed.insert_all("x_")
t1 = ed.text()
ed.undo()
t2 = ed.text()
ed.redo()
t3 = ed.text()
hl = ztb.Highlighter()
toks = hl.highlight_lines(["def f(x): # ok", "    return x + 1"])
print("textbuf:", t1 == "x_foo\nx_bar\nx_baz" and t2 == "foo\nbar\nbaz" and t3 == t1 and
      toks[0][0].kind == "keyword" and toks[0][len(toks[0]) - 1].kind == "comment")

# 6. zython.codecs (BMP, PNG, GIF, TIFF, WebP, JPEG + WAV, FLAC, OGG round-trips)
im_px = bytearray(16 * 16 * 4)
for y in range(16):
    for x in range(16):
        o = (y * 16 + x) * 4
        im_px[o] = 200 if x < 8 else 40
        im_px[o + 1] = 180 if y < 8 else 60
        im_px[o + 2] = 120
        im_px[o + 3] = 255
img = zcod.Image(16, 16, im_px)
img_bmp = zcod.decode_bmp(zcod.encode_bmp(img))
img_png = zcod.decode_png(zcod.encode_png(img))
img_gif = zcod.decode_gif(zcod.encode_gif(img))
img_tif = zcod.decode_tiff(zcod.encode_tiff(img))
img_wbp = zcod.decode_webp(zcod.encode_webp(img))
img_jpg = zcod.decode_jpeg(zcod.encode_jpeg(img, quality=92))
jpg_diff = abs(img_jpg.rgba[0] - img.rgba[0]) + abs(img_jpg.rgba[1] - img.rgba[1])
print("img_codecs:", img_bmp.rgba == img.rgba and img_png.rgba == img.rgba and
      img_gif.rgba == img.rgba and img_tif.rgba == img.rgba and
      img_wbp.rgba == img.rgba and jpg_diff < 25)

clip = zcod.AudioClip([math.sin(i * 0.2) * 0.5 for i in range(64)], 16000, 1, 2)
wav_c = zcod.decode_wav(zcod.encode_wav(clip))
flc_c = zcod.decode_flac(zcod.encode_flac(clip))
ogg_c = zcod.decode_ogg(zcod.encode_ogg(clip))
aud_err = max(abs(wav_c.samples[i] - clip.samples[i]) for i in range(64))
flc_err = max(abs(flc_c.samples[i] - clip.samples[i]) for i in range(64))
ogg_err = max(abs(ogg_c.samples[i] - clip.samples[i]) for i in range(64))
print("audio_codecs:", len(wav_c.samples) == 64 and len(flc_c.samples) == 64 and len(ogg_c.samples) == 64 and
      aud_err < 1e-3 and flc_err < 1e-3 and ogg_err < 1e-3)

# 7. zython.audio (RingBuffer + polyphonic Mixer + headless AudioStream)
mix = zaud.Mixer(sample_rate=48000, channels=2)
snd = zaud.Sound.sine(440.0, 0.05, sample_rate=48000, amplitude=0.4)
mix.play(snd, gain=0.8, pan=-0.5)
mix.play(snd, gain=0.6, pan=0.5, pitch=1.5)
frames = mix.mix(128)
astream = zaud.AudioStream(backend="headless")
astream.start()
n_wr = astream.write(frames)
rd = astream.read(128)
astream.close()
print("audio_mixer:", len(frames) == 256 and n_wr == 256 and len(rd) == 256 and max(abs(x) for x in rd) > 0.1)

# 8. zython.gameloop (FixedLoop + FrameArena O(1) reset)
arena = zgl.FrameArena(4096, 128, 128)
loop = zgl.FixedLoop(fixed_dt=0.02, max_frame_dt=0.1, arena=arena)
ticks = [0]
alphas = []
def _upd(dt):
    ticks[0] += 1
    _ = arena.alloc_bytes(64)
def _rnd(a):
    alphas.append(a)
loop.step(0.0, _upd, _rnd)
loop.step(0.05, _upd, _rnd)
loop.step(0.07, _upd, _rnd)
print("gameloop:", ticks[0] == 4 and len(alphas) == 3 and arena.bytes_used() == 64)

# 9. Lock-free SPSC queue.Queue(maxsize) concurrency test
q = queue.Queue(maxsize=64)
tot = [0]
def _prod():
    for i in range(1, 2001):
        q.put(i)
    q.put(0)
def _cons():
    s = 0
    while True:
        v = q.get()
        q.task_done()
        if v == 0:
            break
        s += v
    tot[0] = s
tp = threading.Thread(target=_prod)
tc = threading.Thread(target=_cons)
tp.start()
tc.start()
tp.join()
tc.join()
q.join()
print("spsc_queue:", tot[0] == 2001000)
