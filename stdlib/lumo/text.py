"""
lumo.text — fonts, metrics and a cache of rasterized text textures.

SDL3_ttf does the hard work: FreeType rasterizes and HarfBuzz shapes, the same
engines a browser uses. This module only keeps the books:

  * a family registry, so that `font-family: Inter, sans-serif` in the CSS
    ends up opening the right file;
  * a font cache by (file, size), because opening a TTF is expensive;
  * a texture cache by (text, font, colour), because rasterizing the same
    string every frame would sink the frame rate.

The font size that reaches this module already includes the supersampling
factor: text is rasterized large and drawn small, which keeps it sharp.
"""

import lumo.sdl as sdl
from lumo.style import Color


def c_access(path: str, mode: i32) -> i32:
    "extern: access"
    return 0


def exists(path):
    """Is there a file there? (`access(F_OK)`, available on all three systems)."""
    return c_access(path, 0) == 0


def system_font(bold=False, mono=False):
    """A font that exists on this machine, without assuming which system it is.

    Examples and small applications would rather not bundle fonts, but each
    system keeps them somewhere else. The usual Linux, macOS and Windows paths
    are tried in order, and the first one that exists wins.
    """
    paths = []
    if mono:
        # Linux
        paths.append("/usr/share/fonts/gsfonts/NimbusMonoPS-Regular.otf")
        paths.append("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf")
        paths.append("/usr/share/fonts/TTF/DejaVuSansMono.ttf")
        paths.append("/usr/share/fonts/liberation/LiberationMono-Regular.ttf")
        # macOS
        paths.append("/System/Library/Fonts/Menlo.ttc")
        paths.append("/System/Library/Fonts/SFNSMono.ttf")
        paths.append("/Library/Fonts/Courier New.ttf")
        # Windows
        paths.append("C:/Windows/Fonts/consola.ttf")
        paths.append("C:/Windows/Fonts/cour.ttf")
    elif bold:
        paths.append("/usr/share/fonts/gsfonts/NimbusSans-Bold.otf")
        paths.append("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf")
        paths.append("/usr/share/fonts/TTF/DejaVuSans-Bold.ttf")
        paths.append("/usr/share/fonts/liberation/LiberationSans-Bold.ttf")
        paths.append("/System/Library/Fonts/Helvetica.ttc")
        paths.append("/Library/Fonts/Arial Bold.ttf")
        paths.append("C:/Windows/Fonts/segoeuib.ttf")
        paths.append("C:/Windows/Fonts/arialbd.ttf")
    else:
        paths.append("/usr/share/fonts/gsfonts/NimbusSans-Regular.otf")
        paths.append("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
        paths.append("/usr/share/fonts/TTF/DejaVuSans.ttf")
        paths.append("/usr/share/fonts/liberation/LiberationSans-Regular.ttf")
        paths.append("/System/Library/Fonts/Helvetica.ttc")
        paths.append("/Library/Fonts/Arial.ttf")
        paths.append("C:/Windows/Fonts/segoeui.ttf")
        paths.append("C:/Windows/Fonts/arial.ttf")
    for r in paths:
        if exists(r):
            return r
    return ""


def _own(s):
    """A private copy of `s`, to store as a key.

    The cache keeps its keys until it is flushed. If it stored the very string
    it is given, that string could no longer be freed by whoever made it —the
    painter, which decodes each command's text every frame—, and the compiler
    would have to treat it as retained always, hit or miss. With a copy, the
    drawn text dies when drawing ends, and the copy is only paid on a miss.
    """
    return s + ""


# Limit of the text texture cache. A text that changes every frame (a counter,
# a percentage) leaves one texture per value; past the limit the cache is
# emptied at the end of the frame and whatever is still requested is rebuilt.
TEX_CAP = 512


class TextTex:
    """A texture of rasterized text, with its size."""

    def __init__(self, tex, w, h):
        self.tex = tex
        self.w = w
        self.h = h


class FontRegistry:
    """The registered CSS families and the file of each variant."""

    def __init__(self):
        self.families: list[str] = []
        self.regular: list[str] = []
        self.bold: list[str] = []
        self.italic: list[str] = []
        self.bold_italic: list[str] = []

    def add(self, family, regular, bold="", italic="", bold_italic=""):
        self.families.append(family)
        self.regular.append(regular)
        self.bold.append(bold)
        self.italic.append(italic)
        self.bold_italic.append(bold_italic)
        return len(self.families) - 1

    def face_for(self, family):
        """The index of a registered family, or -1."""
        for i in range(len(self.families)):
            if self.families[i] == family:
                return i
        return -1

    def path_for(self, face, bold, italic):
        if face < 0 or face >= len(self.families):
            if len(self.regular) > 0:
                return self.regular[0]
            return ""
        if bold and italic and len(self.bold_italic[face]) > 0:
            return self.bold_italic[face]
        if bold and len(self.bold[face]) > 0:
            return self.bold[face]
        if italic and len(self.italic[face]) > 0:
            return self.italic[face]
        return self.regular[face]


def lh_text_lcd(font: i64, text: str, n: i32, r: i32, g: i32, b: i32,
                pw: ptr, ph: ptr) -> i64:
    "extern: lh_text_lcd"
    return 0


def c_free(p: i64) -> None:
    "extern: free"
    return None


class Fonts:
    """Cache of open fonts and of rasterized text."""

    def __init__(self, ren):
        self.ren = ren
        self.font_paths: list[str] = []
        self.font_sizes: list[int] = []
        self.font_handles: list[int] = []
        self.tex_vals: list[TextTex] = []
        # The text texture cache, indexed by the text's **hash**: `tex_head[h]`
        # is the first entry with that hash and `tex_next[i]` the next one
        # (-1 at the end). That way the dictionary holds only integers, no list
        # or string per entry, and emptying it leaves nothing behind. Each
        # entry's text lives in `tex_text`, a list that owns its strings:
        # Zython frees them when it is cleared.
        self.tex_head: dict[int, int] = {}
        self.tex_next: list[int] = []
        self.tex_text: list[str] = []
        self.tex_path: list[str] = []
        self.tex_size: list[int] = []
        self.tex_col: list[int] = []     # r<<24 | g<<16 | b<<8 | a
        self.tex_lcd: list[bool] = []
        self.hits = 0
        self.misses = 0
        self.lcd_mode = 0     # blend mode for subpixel text
        # Past the limit, the cache is emptied at the end of the frame (not in
        # the middle: someone may be holding a texture not yet painted).
        self.flush_pending = False

    def close(self):
        """Frees textures and fonts.

        Explicit rather than in a destructor: the object lives as long as the
        window, and the order in which SDL resources are released matters.
        """
        for i in range(len(self.tex_vals)):
            if self.tex_vals[i].tex != 0:
                sdl.destroy_texture(self.tex_vals[i].tex)
        for i in range(len(self.font_handles)):
            if self.font_handles[i] != 0:
                sdl.close_font(self.font_handles[i])

    def font(self, path, size_px):
        for i in range(len(self.font_paths)):
            if self.font_sizes[i] == size_px and self.font_paths[i] == path:
                return self.font_handles[i]
        f = sdl.open_font(path, float(size_px))
        self.font_paths.append(path)
        self.font_sizes.append(size_px)
        self.font_handles.append(f)
        return f

    def measure(self, path, size_px, s):
        f = self.font(path, size_px)
        if f == 0 or len(s) == 0:
            return 0.0, float(size_px)
        w, h = sdl.string_size(f, s)
        return float(w), float(h)

    def _packed(self, col):
        return (col.r << 24) | (col.g << 16) | (col.b << 8) | col.a

    def _cached(self, lcd, path, size_px, s, col):
        """The index of the existing texture for this data, or -1."""
        packed = self._packed(col)
        i = self.tex_head.get(hash(s), -1)
        while i >= 0:
            if (self.tex_lcd[i] == lcd and self.tex_size[i] == size_px
                    and self.tex_col[i] == packed and self.tex_path[i] == path
                    and self.tex_text[i] == s):
                self.hits = self.hits + 1
                return i
            i = self.tex_next[i]
        return -1

    def _remember(self, lcd, path, size_px, s, col, entry):
        h = hash(s)
        i = len(self.tex_vals)
        self.tex_vals.append(entry)
        self.tex_path.append(path)
        self.tex_size.append(size_px)
        self.tex_col.append(self._packed(col))
        self.tex_lcd.append(lcd)
        self.tex_text.append(_own(s))
        self.tex_next.append(self.tex_head.get(h, -1))
        self.tex_head[h] = i
        if len(self.tex_vals) > TEX_CAP:
            self.flush_pending = True
        return entry

    def end_frame(self):
        """End of frame: if the cache went past its limit, empty it now."""
        if self.flush_pending:
            self.flush()

    def flush(self):
        """Drops every text texture; they are rebuilt as they are requested."""
        for i in range(len(self.tex_vals)):
            if self.tex_vals[i].tex != 0:
                sdl.destroy_texture(self.tex_vals[i].tex)
        self.tex_vals.clear()
        self.tex_path.clear()
        self.tex_size.clear()
        self.tex_col.clear()
        self.tex_lcd.clear()
        self.tex_text.clear()
        self.tex_next.clear()
        self.tex_head.clear()
        self.flush_pending = False

    def texture_lcd(self, path, size_px, s, col):
        """Like `texture`, but with subpixel antialiasing.

        Glyphs are rasterized at three times the size and the shim measures
        the coverage of each panel subpixel separately. The result triples the
        apparent horizontal resolution of the text.
        """
        if len(s) == 0:
            return TextTex(0, 0.0, 0.0)

        hit = self._cached(True, path, size_px, s, col)
        if hit >= 0:
            return self.tex_vals[hit]

        self.misses = self.misses + 1
        f3 = self.font(path, size_px * 3)
        if f3 == 0:
            return TextTex(0, 0.0, 0.0)

        # The channels travel as integers: three consecutive `u8` would
        # misalign the output pointers in the C ABI.
        pw = sdl.CBox32()
        ph = sdl.CBox32()
        px = int(lh_text_lcd(f3, s, sdl.byte_len(s), col.r, col.g, col.b, pw, ph))
        if px == 0:
            return TextTex(0, 0.0, 0.0)

        tex = sdl.create_texture_rgba(self.ren, int(pw.v), int(ph.v), px)
        c_free(px)
        if tex == 0:
            return TextTex(0, 0.0, 0.0)

        if self.lcd_mode == 0:
            self.lcd_mode = sdl.compose_blend_lcd()
        sdl.set_texture_blend_mode(tex, self.lcd_mode)

        entry = TextTex(tex, float(pw.v), float(ph.v))
        return self._remember(True, path, size_px, s, col, entry)

    def texture(self, path, size_px, s, col):
        if len(s) == 0:
            return TextTex(0, 0.0, 0.0)

        hit = self._cached(False, path, size_px, s, col)
        if hit >= 0:
            return self.tex_vals[hit]

        self.misses = self.misses + 1
        f = self.font(path, size_px)
        if f == 0:
            return TextTex(0, 0.0, 0.0)

        surf = sdl.render_text_surface(
            f, s, sdl.pack_color(col.r, col.g, col.b, col.a))
        if surf == 0:
            return TextTex(0, 0.0, 0.0)
        tex = sdl.texture_from_surface(self.ren, surf)
        sdl.destroy_surface(surf)
        if tex == 0:
            return TextTex(0, 0.0, 0.0)
        sdl.set_texture_blend(tex)
        sdl.set_texture_scale_linear(tex)

        w, h = sdl.texture_size(tex)
        entry = TextTex(tex, w, h)
        return self._remember(False, path, size_px, s, col, entry)
