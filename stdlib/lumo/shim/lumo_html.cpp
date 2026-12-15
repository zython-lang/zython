/*
 * lumo_html — the litehtml document_container implementation.
 *
 * The design points that matter:
 *
 *  * **It draws nothing**: every draw callback appends a command to a flat
 *    vector. Mojo walks that vector and rasterizes. Visual quality is therefore
 *    decided by lumo's painter and we are not tied to what litehtml happens to
 *    be able to do.
 *
 *  * **Font metrics come from SDL_ttf**, the same engine Mojo later uses to
 *    rasterize. Measuring with one font and drawing with another would leave
 *    layout off by a few pixels on every line.
 *
 *  * **Every command carries the element that produced it** (`el_id`). That is
 *    what lets an element be animated (moved, scaled, faded) by touching only
 *    the painting, with no relayout. Same idea as a browser's "compositor
 *    animations".
 */

#include "lumo_html.h"
#include "el_before_after.h"

#define NANOSVG_IMPLEMENTATION
#define NANOSVG_ALL_COLOR_KEYWORDS
#include "../vendor/nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "../vendor/nanosvgrast.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO_WARNING
#include "../vendor/stb_image.h"

#include <litehtml.h>
#include <litehtml/html_tag.h>
#include <litehtml/render_item.h>

#include <SDL3/SDL.h>
#include <SDL3_ttf/SDL_ttf.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace {

struct FontFace {
    std::string family;
    std::string regular, bold, italic, bold_italic;
};

struct OpenFont {
    TTF_Font *font = nullptr;
    lh_font_info info{};
};

class LumoContainer;

struct ElBox {
    float x = 0, y = 0, w = 0, h = 0;
    int parent = -1;
    int seq = -1;   /* order it started drawing in this frame */
    bool known = false;
};

class LumoContainer : public litehtml::document_container {
  public:
    /* ── output ───────────────────────────────────────── */
    std::vector<lh_cmd> cmds;
    std::vector<lh_stop> stops;
    std::vector<char> text_buf;
    std::vector<OpenFont> fonts;

    /* ── input ────────────────────────────────────────── */
    std::vector<FontFace> faces;
    /* Faces to try, in order, when the primary one has no glyph. */
    std::vector<int> fallback_faces;
    std::string default_family = "sans-serif";
    float default_size = 16.f;
    float scale = 1.f; /* rasterizer supersampling */
    float viewport_w = 800.f, viewport_h = 600.f;
    /* The scroll offset the last draw used.
     *
     * CONVENTION: everything crossing the public API is in **viewport**
     * coordinates (what is on screen), exactly like `getBoundingClientRect` on
     * the web. The document is drawn offset by -scroll, so the boxes that get
     * recorded are already in that space; to talk to litehtml, which thinks in
     * document coordinates, the scroll is added back in here rather than in
     * every caller. */
    float scroll_y = 0.f;
    /* user preferences, for the media queries */
    int reduced_motion = 0;
    int dark_scheme = 1;

    /* ── state ────────────────────────────────────────── */
    litehtml::document::ptr doc;
    std::vector<ElBox> el_boxes;         /* box of each tagged element */
    int current_owner = -1;              /* last element that started drawing */
    int draw_seq = 0;                    /* draw order counter */
    std::map<std::string, int> el_ids;   /* HTML id -> index */
    std::vector<std::string> el_names;   /* index -> HTML id */
    std::vector<std::string> el_actions; /* index -> data-action or id */
    std::vector<std::string> el_styles;  /* index -> raw style attribute */
    /* Element pointer -> index. Filled by walking the finished tree, so all of
     * them are in: the ones the parser creates and the `::before` / `::after`
     * the cascade creates, which never pass through `create_element`. */
    std::map<const litehtml::element *, int> el_index;
    std::vector<int> el_before_of;  /* index -> its ::before, or -1 */
    std::vector<int> el_after_of;   /* index -> its ::after, or -1 */
    std::vector<int> el_parent_of;  /* index -> index of the DOM parent */
    /* index -> structural path ("2/1/0"), the identity of an element that
     * carries no `id`. An index alone is not an identity: inserting a node
     * anywhere earlier in the document shifts every index after it, and
     * whatever is keyed by index (a transition's previous value, above all)
     * then belongs to another element. Opening a dropdown was enough to make
     * every element after it animate from a state that was never its own. The
     * path only changes when this element's own position among its siblings
     * changes, which is what identity means here. */
    std::vector<std::string> el_paths;
    /* Elements that can take keyboard focus, in document order. The rule is the
     * web one: an explicit `tabindex` of zero or more, otherwise a natively
     * focusable tag, otherwise anything carrying a `data-action`, which is how
     * an interactive element is written in lumo. `tabindex="-1"` opts out. Only
     * elements with an `id` are listed, because focus is addressed by id. */
    std::vector<int> el_focusable;
    /* Declarations the animation sets that **change layout**
     * (`letter-spacing`, `padding`, `width`, ...). They cannot be resolved at
     * paint time: they have to go back to litehtml before measuring, exactly as
     * a browser does, redoing layout on every frame of the animation. */
    std::map<int, std::string> layout_styles;
    std::map<int, std::string> layout_applied;
    std::string last_click, last_href, cursor_name = "default", hover_id;
    std::map<std::string, litehtml::size> image_sizes;
    std::map<std::string, int> image_ids;
    std::vector<std::string> pending_images;

    ~LumoContainer() override {
        for (auto &f : fonts)
            if (f.font)
                TTF_CloseFont(f.font);
    }

    /* does the point fall inside the box of element e?
     *
     * Half-open intervals [x, x+w) and [y, y+h), with no tolerance: a point
     * exactly on the boundary between two boxes belongs to the lower/right one,
     * which is what a browser does. With tolerance, clicks on the edge of an
     * element landed on its neighbour. */
    bool box_hit(int e, float x, float y) const {
        if (e < 0 || e >= (int)el_boxes.size() || !el_boxes[e].known)
            return false;
        const ElBox &b = el_boxes[e];
        return x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h;
    }

    /* is rect r inside the box of element e?
     *
     * Here there is tolerance, because this decides which element each draw
     * command belongs to and the rectangles arrive rounded. */
    bool box_contains(int e, float x, float y, float w, float h) const {
        if (e < 0 || e >= (int)el_boxes.size() || !el_boxes[e].known)
            return false;
        const ElBox &b = el_boxes[e];
        const float t = 1.0f; /* tolerance: edges get rounded */
        return x >= b.x - t && y >= b.y - t && x + w <= b.x + b.w + t &&
               y + h <= b.y + b.h + t;
    }

    /* Which element a draw command belongs to.
     *
     * The DOM tree wins over geometry: first the element being drawn, then its
     * ancestors. Always picking "the smallest box containing it" breaks as soon
     * as elements overlap (a carousel, a modal, tabs) because several identical
     * boxes compete and the text of one ends up assigned to another, inheriting
     * its opacity and its transform. The search by area is a last resort only,
     * for elements with no tag of their own (img, li, a, ...). */
    int owner_for(float x, float y, float w, float h) const {
        /* The owner of a command is the element that was drawing it. Same rule
         * a browser uses: what the render tree paints belongs to the node that
         * painted it, not to whatever geometrically surrounds it.
         *
         * litehtml does not draw children inside the parent's `draw()`: it walks
         * the render tree and calls each `draw()` separately, and text is drawn
         * by an `el_text` that is not a tagged element. So remembering the last
         * element that started drawing is enough: when the text arrives, that is
         * its element.
         *
         * The geometric search is held in reserve for commands that come from no
         * tagged element's drawing. It can never be the main rule: a line of
         * text overshoots the height of its box through the ascenders and
         * descenders of the font, and then the "smallest box containing it" is
         * no longer its own but its parent's, which is exactly what kept an
         * animated `color` on a heading from ever reaching the text. */
        if (current_owner >= 0)
            return current_owner;

        int best = -1;
        int best_seq = -1;
        float best_area = 0;
        for (size_t i = 0; i < el_boxes.size(); i++) {
            if (!el_boxes[i].known)
                continue;
            if (!box_contains((int)i, x, y, w, h))
                continue;
            float area = el_boxes[i].w * el_boxes[i].h;
            int seq = el_boxes[i].seq;
            if (best < 0 || seq > best_seq || (seq == best_seq && area < best_area)) {
                best = (int)i;
                best_seq = seq;
                best_area = area;
            }
        }
        return best;
    }

    /* litehtml telling us: what follows is painted by this element. That is
     * what makes text belong to its own element and not to the one around it:
     * since litehtml paints every background first and every line of text
     * afterwards, by the time text arrives the "last drawn element" is another
     * one. */
    void set_paint_element(const litehtml::element *el) override {
        current_owner = owner_chain(el);
    }

    /* litehtml telling us it is starting to paint an element, with its border
     * box. The box is recorded here (the same one `getBoundingClientRect`
     * returns) and the owner of the strokes to come is pinned down. */
    void begin_paint_box(const litehtml::element *el, float x, float y, float w,
                         float h) override {
        int idx = index_of(el);
        if (idx < 0)
            return;
        int padre = el->parent() ? owner_chain(el->parent().get()) : -1;
        begin_element(idx, x, y, w, h, padre);
    }

    void begin_element(int idx, float x, float y, float w, float h, int dom_parent) {
        if (idx >= (int)el_boxes.size())
            el_boxes.resize(idx + 1);
        /* The parent stored is the **DOM** one, not whoever contains the box: a
         * `transform` is inherited through the element tree, not through
         * geometry. If a child escapes its parent's box (perfectly legal in
         * CSS), it still has to move with it. */
        int p = dom_parent;
        ElBox &b = el_boxes[idx];
        b.x = x; b.y = y; b.w = w; b.h = h;
        b.parent = p;
        b.seq = ++draw_seq;
        b.known = true;
        current_owner = idx;
    }

    /* ── element identity ─────────────────────────────── */
    /*
     * Every element in the document carries an index, and that index is its
     * identity for everything else: animations, clicks, boxes, effects.
     *
     * It is assigned by walking the finished tree in document order, and not in
     * `create_element`. The difference matters: only the tags the author writes
     * pass through `create_element`, so the elements litehtml creates on its own
     * were left out (`<p>`, `<a>`, `<img>`, and above all the `::before` and
     * `::after` born from the cascade). With no index of their own they can
     * neither be animated nor own a stroke.
     */
    void index_tree() {
        el_ids.clear();
        el_names.clear();
        el_actions.clear();
        el_styles.clear();
        el_index.clear();
        el_before_of.clear();
        el_after_of.clear();
        el_parent_of.clear();
        el_paths.clear();
        el_focusable.clear();
        if (doc && doc->root())
            index_element(doc->root(), -1, 0);
    }

    void index_element(const litehtml::element::ptr &el, int parent_idx,
                       int sibling_ordinal) {
        /* text nodes and whitespace are not elements: they have no box of their
         * own and cannot carry style */
        if (!el || !dynamic_cast<const litehtml::html_tag *>(el.get()))
            return;

        int idx = (int)el_names.size();
        el_index[el.get()] = idx;

        litehtml::string_id t = el->tag();
        bool is_before = (t == litehtml::__tag_before_);
        bool is_after = (t == litehtml::__tag_after_);

        std::string id;
        if (is_before || is_after) {
            /* A pseudo-element cannot carry an `id` in the HTML, but it does
             * have a stable identity: its parent's plus the suffix. That is what
             * lets animations survive a document rebuild. */
            if (parent_idx >= 0 && !el_names[parent_idx].empty())
                id = el_names[parent_idx] + (is_before ? "::before" : "::after");
        } else {
            const char *a = el->get_attr("id");
            if (a)
                id = a;
        }

        const char *action = el->get_attr("data-action");
        const char *style = el->get_attr("style");

        el_names.push_back(id);
        el_styles.push_back(style ? std::string(style) : std::string());
        el_actions.push_back(action && *action ? std::string(action) : id);
        el_before_of.push_back(-1);
        el_after_of.push_back(-1);
        el_parent_of.push_back(parent_idx);
        {
            std::string path;
            if (parent_idx >= 0)
                path = el_paths[(size_t)parent_idx];
            path += "/";
            path += std::to_string(sibling_ordinal);
            el_paths.push_back(path);
        }
        if (!id.empty() && !el_ids.count(id))
            el_ids[id] = idx;

        if (!id.empty() && !is_before && !is_after) {
            bool focusable = false;
            const char *ti = el->get_attr("tabindex");
            if (ti && *ti) {
                focusable = std::atoi(ti) >= 0;
            } else if (t == litehtml::_button_ || t == litehtml::_input_ ||
                       t == litehtml::_textarea_ || t == litehtml::_select_) {
                focusable = true;
            } else if (t == litehtml::_a_ && el->get_attr("href")) {
                focusable = true;
            } else if (action && *action) {
                focusable = true;
            }
            if (focusable)
                el_focusable.push_back(idx);
        }

        if (parent_idx >= 0) {
            if (is_before)
                el_before_of[parent_idx] = idx;
            else if (is_after)
                el_after_of[parent_idx] = idx;
        }

        int ordinal = 0;
        for (const auto &hijo : el->children())
            index_element(hijo, idx, ordinal++);
    }

    int index_of(const litehtml::element *el) const {
        auto it = el_index.find(el);
        return it == el_index.end() ? -1 : it->second;
    }

    /* The index of the drawing element, or that of the closest ancestor that
     * has one. */
    int owner_chain(const litehtml::element *el) const {
        for (const litehtml::element *p = el; p; p = p->parent().get()) {
            int i = index_of(p);
            if (i >= 0)
                return i;
        }
        return -1;
    }

    /* ── command helpers ──────────────────────────────── */
    lh_cmd &new_cmd(int kind) {
        cmds.emplace_back();
        lh_cmd &c = cmds.back();
        memset(&c, 0, sizeof(c));
        c.kind = kind;
        c.el_id = -1; /* assign_owner() sets it once the rect is known */
        c.font_id = -1;
        c.image_id = -1;
        c.stop_first = -1;
        return c;
    }

    void set_rect(lh_cmd &c, const litehtml::position &p) {
        c.x = (float)p.x;
        c.y = (float)p.y;
        c.w = (float)p.width;
        c.h = (float)p.height;
        c.el_id = owner_for(c.x, c.y, c.w, c.h);
    }

    static void set_radius(lh_cmd &c, const litehtml::border_radiuses &r) {
        c.rtl_x = (float)r.top_left_x;     c.rtl_y = (float)r.top_left_y;
        c.rtr_x = (float)r.top_right_x;    c.rtr_y = (float)r.top_right_y;
        c.rbr_x = (float)r.bottom_right_x; c.rbr_y = (float)r.bottom_right_y;
        c.rbl_x = (float)r.bottom_left_x;  c.rbl_y = (float)r.bottom_left_y;
    }

    static void set_color(lh_cmd &c, const litehtml::web_color &col) {
        c.r = col.red; c.g = col.green; c.b = col.blue; c.a = col.alpha;
    }

    void push_stops(lh_cmd &c, const std::vector<litehtml::background_layer::color_point> &pts) {
        c.stop_first = (int)stops.size();
        c.stop_count = (int)pts.size();
        for (auto &p : pts) {
            lh_stop s;
            s.offset = p.offset;
            s.r = p.color.red; s.g = p.color.green;
            s.b = p.color.blue; s.a = p.color.alpha;
            stops.push_back(s);
        }
    }

    /* ── fonts ────────────────────────────────────────── */
    int face_for(const std::string &family) {
        /* font-family can carry a list: "Inter, Helvetica, sans-serif" */
        std::string list = family;
        size_t pos = 0;
        while (pos <= list.size()) {
            size_t comma = list.find(',', pos);
            std::string one = list.substr(pos, comma == std::string::npos
                                                   ? std::string::npos
                                                   : comma - pos);
            /* strip spaces and quotes */
            while (!one.empty() && (one.front() == ' ' || one.front() == '"' ||
                                    one.front() == '\''))
                one.erase(one.begin());
            while (!one.empty() && (one.back() == ' ' || one.back() == '"' ||
                                    one.back() == '\''))
                one.pop_back();
            for (size_t i = 0; i < faces.size(); i++) {
                if (SDL_strcasecmp(faces[i].family.c_str(), one.c_str()) == 0)
                    return (int)i;
            }
            if (comma == std::string::npos)
                break;
            pos = comma + 1;
        }
        return faces.empty() ? -1 : 0;
    }

    /* ── glyph fallback ───────────────────────────────
     *
     * A family covers the alphabet it was drawn for and nothing else. The
     * moment an emoji, a CJK character or an arrow shows up, the primary face
     * has no glyph for it and the text comes out with empty boxes. What a
     * browser does is fall back per character, and so does this: the run is cut
     * into segments and each one is drawn with the first registered fallback
     * that does have the glyph.
     *
     * Splitting happens both when measuring and when drawing, from the same
     * function, so layout and painting cannot disagree. */

    /* One codepoint from a UTF-8 stream, and how many bytes it took. */
    static unsigned decode_utf8(const char *s, int len, int *used) {
        unsigned char c = (unsigned char)s[0];
        int n = 1;
        unsigned cp = c;
        if ((c & 0x80) == 0) {
            cp = c;
        } else if ((c & 0xE0) == 0xC0) {
            n = 2; cp = c & 0x1F;
        } else if ((c & 0xF0) == 0xE0) {
            n = 3; cp = c & 0x0F;
        } else if ((c & 0xF8) == 0xF0) {
            n = 4; cp = c & 0x07;
        }
        if (n > len)
            n = 1;
        for (int i = 1; i < n; i++)
            cp = (cp << 6) | ((unsigned char)s[i] & 0x3F);
        *used = n;
        return cp;
    }

    /* Whitespace and control characters never justify a fallback: every font
     * "has" them and switching on a space would split runs for nothing. */
    static bool neutral_cp(unsigned cp) { return cp <= 0x20 || cp == 0xA0; }

    /* The font that should draw this codepoint: the primary one when it has the
     * glyph, otherwise the first fallback that does. Returns the handle (1
     * based, as litehtml uses) or 0 when nobody has it. */
    litehtml::uint_ptr font_for_cp(litehtml::uint_ptr primary, unsigned cp) {
        OpenFont *of = font_of(primary);
        if (!of || !of->font)
            return primary;
        if (neutral_cp(cp) || TTF_FontHasGlyph(of->font, cp))
            return primary;
        for (int face : fallback_faces) {
            if (face == of->info.face)
                continue;
            litehtml::uint_ptr h = font_variant(primary, face);
            OpenFont *fb = font_of(h);
            if (fb && fb->font && TTF_FontHasGlyph(fb->font, cp))
                return h;
        }
        return primary;
    }

    /* The same font as `primary` but on another face: same size, weight, slant
     * and letter-spacing, so the fallback keeps the shape of the text around it.
     */
    litehtml::uint_ptr font_variant(litehtml::uint_ptr primary, int face) {
        OpenFont *of = font_of(primary);
        if (!of)
            return primary;
        for (size_t i = 0; i < fonts.size(); i++) {
            const lh_font_info &fi = fonts[i].info;
            if (fi.face == face && fi.size == of->info.size &&
                fi.bold == of->info.bold && fi.italic == of->info.italic &&
                fi.spacing == of->info.spacing)
                return (litehtml::uint_ptr)(i + 1);
        }
        if (face < 0 || face >= (int)faces.size())
            return primary;
        const FontFace &f = faces[(size_t)face];
        std::string path = f.regular;
        if (of->info.bold && of->info.italic && !f.bold_italic.empty()) path = f.bold_italic;
        else if (of->info.bold && !f.bold.empty())                      path = f.bold;
        else if (of->info.italic && !f.italic.empty())                  path = f.italic;

        OpenFont nf;
        nf.info = of->info;
        nf.info.face = face;
        if (!path.empty())
            nf.font = TTF_OpenFont(path.c_str(), nf.info.size * scale);
        if (!nf.font)
            return primary;
        fonts.push_back(nf);
        return (litehtml::uint_ptr)fonts.size();
    }

    struct TextSeg {
        int offset;
        int len;
        litehtml::uint_ptr font;
    };

    /* Cuts a run into the longest possible segments that share one font. */
    std::vector<TextSeg> split_runs(const char *text, int len, litehtml::uint_ptr primary) {
        std::vector<TextSeg> segs;
        if (len <= 0)
            return segs;
        if (fallback_faces.empty()) {
            segs.push_back({0, len, primary});
            return segs;
        }
        int i = 0;
        while (i < len) {
            int used = 1;
            unsigned cp = decode_utf8(text + i, len - i, &used);
            litehtml::uint_ptr f = font_for_cp(primary, cp);
            if (!segs.empty() && segs.back().font == f) {
                segs.back().len += used;
            } else {
                segs.push_back({i, used, f});
            }
            i += used;
        }
        return segs;
    }

    /* Width of one segment, with the same rules as `text_width`. */
    float seg_width(const char *text, int len, litehtml::uint_ptr h) {
        OpenFont *of = font_of(h);
        if (!of || !of->font)
            return (float)(len * 8);
        int w = 0, hh = 0;
        TTF_GetStringSize(of->font, text, (size_t)len, &w, &hh);
        float out = (float)w / scale;
        if (of->info.spacing != 0.f)
            out += of->info.spacing * (float)utf8_len_n(text, len);
        return out;
    }

    litehtml::uint_ptr create_font(const litehtml::font_description &d,
                                   const litehtml::document *,
                                   litehtml::font_metrics *fm) override {
        int face = face_for(d.family);
        bool bold = d.weight >= 600;
        bool italic = d.style == litehtml::font_style_italic;
        float size = (float)d.size;

        /* reuse it if it is already open */
        float spacing = (float)d.letter_spacing;
        for (size_t i = 0; i < fonts.size(); i++) {
            const lh_font_info &fi = fonts[i].info;
            if (fi.face == face && fi.size == size && fi.bold == (int)bold &&
                fi.italic == (int)italic && fi.spacing == spacing) {
                fill_metrics(fonts[i], fm);
                return (litehtml::uint_ptr)(i + 1);
            }
        }

        std::string path;
        if (face >= 0) {
            const FontFace &f = faces[face];
            if (bold && italic && !f.bold_italic.empty()) path = f.bold_italic;
            else if (bold && !f.bold.empty())             path = f.bold;
            else if (italic && !f.italic.empty())         path = f.italic;
            else                                          path = f.regular;
        }

        OpenFont of;
        of.info.face = face;
        of.info.size = size;
        of.info.bold = bold;
        of.info.italic = italic;
        of.info.underline =
            (d.decoration_line & litehtml::text_decoration_line_underline) ? 1 : 0;
        of.info.strikethrough =
            (d.decoration_line & litehtml::text_decoration_line_line_through) ? 1 : 0;
        of.info.spacing = spacing;
        if (!path.empty())
            of.font = TTF_OpenFont(path.c_str(), size * scale);

        fonts.push_back(of);
        fill_metrics(fonts.back(), fm);
        return (litehtml::uint_ptr)fonts.size();
    }

    void fill_metrics(const OpenFont &of, litehtml::font_metrics *fm) {
        if (!fm)
            return;
        float size = of.info.size;
        if (!of.font) {
            fm->font_size = size;
            fm->height = size * 1.2f;
            fm->ascent = size * 0.95f;
            fm->descent = size * 0.25f;
            fm->x_height = size * 0.5f;
            fm->ch_width = size * 0.5f;
            fm->draw_spaces = false;
            fm->sub_shift = size / 5.f;
            fm->super_shift = size / 3.f;
            return;
        }
        int asc = TTF_GetFontAscent(of.font);
        int desc = TTF_GetFontDescent(of.font);
        int h = TTF_GetFontHeight(of.font);
        int w0 = 0, h0 = 0;
        TTF_GetStringSize(of.font, "0", 1, &w0, &h0);
        int wx = 0, hx = 0;
        TTF_GetStringSize(of.font, "x", 1, &wx, &hx);

        /* metrics go back to CSS pixels: measuring used the physical size */
        fm->font_size = size;
        fm->height = (float)h / scale;
        fm->ascent = (float)asc / scale;
        fm->descent = (float)(-desc) / scale; /* SDL_ttf reports it negative */
        fm->x_height = hx > 0 ? (float)hx * 0.52f / scale : size * 0.5f;
        fm->ch_width = (float)w0 / scale;
        fm->draw_spaces = of.info.underline || of.info.strikethrough;
        fm->sub_shift = size / 5.f;
        fm->super_shift = size / 3.f;
    }

    void delete_font(litehtml::uint_ptr) override { /* freed when the container is destroyed */ }

    /* `letter-spacing` adds its space after **each** character, the last one
     * included, which is what the specification says and what browsers do.
     * Characters are counted, not bytes: in UTF-8 continuation bytes are not
     * letters. That happens inside `seg_width`, once per segment. */
    litehtml::pixel_t text_width(const char *text, litehtml::uint_ptr hFont) override {
        OpenFont *of = font_of(hFont);
        if (!of || !of->font)
            return (litehtml::pixel_t)((float)(strlen(text) * 8));
        int len = (int)strlen(text);
        float total = 0.f;
        for (const TextSeg &sg : split_runs(text, len, hFont))
            total += seg_width(text + sg.offset, sg.len, sg.font);
        return (litehtml::pixel_t)total;
    }

    static int utf8_len(const char *s) {
        int n = 0;
        for (; *s; s++)
            if ((*s & 0xC0) != 0x80)
                n++;
        return n;
    }

    static int utf8_len_n(const char *s, int len) {
        int n = 0;
        for (int i = 0; i < len; i++)
            if ((s[i] & 0xC0) != 0x80)
                n++;
        return n;
    }

    OpenFont *font_of(litehtml::uint_ptr h) {
        size_t i = (size_t)h;
        if (i == 0 || i > fonts.size())
            return nullptr;
        return &fonts[i - 1];
    }

    void draw_text(litehtml::uint_ptr, const char *text, litehtml::uint_ptr hFont,
                   litehtml::web_color color, const litehtml::position &pos) override {
        if (!text || !*text)
            return;
        int len = (int)strlen(text);
        auto segs = split_runs(text, len, hFont);

        /* The common case is a single segment: one command, as before. When a
         * fallback kicks in, each segment becomes its own command, shifted by
         * the width of the ones before it, so the line reads continuous. */
        float x = (float)pos.x;
        for (const TextSeg &sg : segs) {
            float w = seg_width(text + sg.offset, sg.len, sg.font);
            lh_cmd &c = new_cmd(LH_CMD_TEXT);
            set_rect(c, pos);
            /* each segment carries its own box: the selection and the hit
             * testing measure with these numbers */
            c.x = x;
            if (segs.size() > 1)
                c.w = w;
            set_color(c, color);
            c.font_id = (int)sg.font - 1;
            c.text_off = (int)text_buf.size();
            c.text_len = sg.len;
            text_buf.insert(text_buf.end(), text + sg.offset,
                            text + sg.offset + sg.len);
            text_buf.push_back('\0');
            x += w;
        }
    }

    litehtml::pixel_t pt_to_px(float pt) const override {
        return (litehtml::pixel_t)(pt * 96.f / 72.f);
    }
    litehtml::pixel_t get_default_font_size() const override {
        return (litehtml::pixel_t)default_size;
    }
    const char *get_default_font_name() const override {
        return default_family.c_str();
    }

    void draw_list_marker(litehtml::uint_ptr, const litehtml::list_marker &m) override {
        lh_cmd &c = new_cmd(LH_CMD_MARKER);
        set_rect(c, m.pos);
        set_color(c, m.color);
        c.stop_count = (int)m.marker_type;
    }

    /* ── images ───────────────────────────────────────── */
    void load_image(const char *src, const char *, bool) override {
        std::string url = src ? src : "";
        if (url.empty() || image_ids.count(url))
            return;
        if (std::find(pending_images.begin(), pending_images.end(), url) ==
            pending_images.end())
            pending_images.push_back(url);
    }

    void get_image_size(const char *src, const char *, litehtml::size &sz) override {
        auto it = image_sizes.find(src ? src : "");
        if (it != image_sizes.end())
            sz = it->second;
        else {
            sz.width = 0;
            sz.height = 0;
        }
    }

    void draw_image(litehtml::uint_ptr, const litehtml::background_layer &layer,
                    const std::string &url, const std::string &) override {
        lh_cmd &c = new_cmd(LH_CMD_IMAGE);
        set_rect(c, layer.origin_box);
        set_radius(c, layer.border_radius);
        auto it = image_ids.find(url);
        c.image_id = it == image_ids.end() ? -1 : it->second;
        c.gx1 = (float)layer.clip_box.x;
        c.gy1 = (float)layer.clip_box.y;
        c.gx2 = (float)layer.clip_box.width;
        c.gy2 = (float)layer.clip_box.height;
    }

    /* ── backgrounds ──────────────────────────────────── */
    void draw_solid_fill(litehtml::uint_ptr, const litehtml::background_layer &layer,
                         const litehtml::web_color &color) override {
        if (color.alpha == 0)
            return;
        lh_cmd &c = new_cmd(LH_CMD_RECT);
        set_rect(c, layer.border_box);
        set_radius(c, layer.border_radius);
        set_color(c, color);
    }

    void draw_linear_gradient(
        litehtml::uint_ptr, const litehtml::background_layer &layer,
        const litehtml::background_layer::linear_gradient &g) override {
        lh_cmd &c = new_cmd(LH_CMD_LINEAR);
        set_rect(c, layer.border_box);
        set_radius(c, layer.border_radius);
        c.gx1 = g.start.x; c.gy1 = g.start.y;
        c.gx2 = g.end.x;   c.gy2 = g.end.y;
        push_stops(c, g.color_points);
    }

    void draw_radial_gradient(
        litehtml::uint_ptr, const litehtml::background_layer &layer,
        const litehtml::background_layer::radial_gradient &g) override {
        lh_cmd &c = new_cmd(LH_CMD_RADIAL);
        set_rect(c, layer.border_box);
        set_radius(c, layer.border_radius);
        c.gx1 = g.position.x;
        c.gy1 = g.position.y;
        c.grad_r1 = g.radius.x;
        c.grad_r2 = g.radius.y;
        push_stops(c, g.color_points);
    }

    void draw_conic_gradient(
        litehtml::uint_ptr, const litehtml::background_layer &layer,
        const litehtml::background_layer::conic_gradient &g) override {
        lh_cmd &c = new_cmd(LH_CMD_CONIC);
        set_rect(c, layer.border_box);
        set_radius(c, layer.border_radius);
        c.gx1 = g.position.x;
        c.gy1 = g.position.y;
        c.grad_angle = g.angle;
        push_stops(c, g.color_points);
    }

    void draw_borders(litehtml::uint_ptr, const litehtml::borders &b,
                      const litehtml::position &pos, bool) override {
        if (!b.is_visible())
            return;
        lh_cmd &c = new_cmd(LH_CMD_BORDERS);
        set_rect(c, pos);
        set_radius(c, b.radius);
        c.bw_t = (float)b.top.width;    c.bw_r = (float)b.right.width;
        c.bw_b = (float)b.bottom.width; c.bw_l = (float)b.left.width;
        const litehtml::web_color cols[4] = {b.top.color, b.right.color,
                                             b.bottom.color, b.left.color};
        for (int i = 0; i < 4; i++) {
            c.bc[i * 4 + 0] = cols[i].red;
            c.bc[i * 4 + 1] = cols[i].green;
            c.bc[i * 4 + 2] = cols[i].blue;
            c.bc[i * 4 + 3] = cols[i].alpha;
        }
        c.bstyle[0] = b.top.style;    c.bstyle[1] = b.right.style;
        c.bstyle[2] = b.bottom.style; c.bstyle[3] = b.left.style;
    }

    /* ── clipping ─────────────────────────────────────── */
    void set_clip(const litehtml::position &pos,
                  const litehtml::border_radiuses &r) override {
        lh_cmd &c = new_cmd(LH_CMD_CLIP_PUSH);
        set_rect(c, pos);
        set_radius(c, r);
    }
    void del_clip() override { new_cmd(LH_CMD_CLIP_POP); }

    /* ── miscellaneous ────────────────────────────────── */
    void set_caption(const char *) override {}
    void set_base_url(const char *) override {}
    void link(const std::shared_ptr<litehtml::document> &,
              const litehtml::element::ptr &) override {}

    void on_anchor_click(const char *url, const litehtml::element::ptr &el) override {
        last_href = url ? url : "";
        const char *id = el ? el->get_attr("id") : nullptr;
        if (id)
            last_click = id;
    }

    bool on_element_click(const litehtml::element::ptr &el) override {
        if (!el)
            return false;
        const char *act = el->get_attr("data-action");
        const char *id = el->get_attr("id");
        if (act)      last_click = act;
        else if (id)  last_click = id;
        else          return false;
        return true;
    }

    void on_mouse_event(const litehtml::element::ptr &el,
                        litehtml::mouse_event ev) override {
        if (ev == litehtml::mouse_event_enter && el) {
            const char *id = el->get_attr("id");
            hover_id = id ? id : "";
        } else if (ev == litehtml::mouse_event_leave) {
            hover_id.clear();
        }
    }

    void set_cursor(const char *c) override { cursor_name = c ? c : "default"; }

    void transform_text(std::string &text, litehtml::text_transform tt) override {
        if (tt == litehtml::text_transform_uppercase) {
            for (auto &ch : text)
                ch = (char)SDL_toupper((unsigned char)ch);
        } else if (tt == litehtml::text_transform_lowercase) {
            for (auto &ch : text)
                ch = (char)SDL_tolower((unsigned char)ch);
        } else if (tt == litehtml::text_transform_capitalize) {
            bool start = true;
            for (auto &ch : text) {
                if (start && isalpha((unsigned char)ch)) {
                    ch = (char)SDL_toupper((unsigned char)ch);
                    start = false;
                } else if (ch == ' ') {
                    start = true;
                }
            }
        }
    }

    void import_css(std::string &, const std::string &, std::string &) override {}

    void get_viewport(litehtml::position &v) const override {
        v.x = 0;
        v.y = 0;
        v.width = viewport_w;
        v.height = viewport_h;
    }

    /* Let litehtml create whichever class matches each tag: indices are no
     * longer handed out here but by walking the finished tree. */
    litehtml::element::ptr create_element(
        const char *, const litehtml::string_map &,
        const std::shared_ptr<litehtml::document> &) override {
        return nullptr;
    }

    void get_media_features(litehtml::media_features &m) const override {
        m.type = litehtml::media_type_screen;
        m.width = viewport_w;
        m.height = viewport_h;
        m.device_width = viewport_w;
        m.device_height = viewport_h;
        m.color = 8;
        m.monochrome = 0;
        m.color_index = 256;
        m.resolution = 96;
        m.reduced_motion = reduced_motion;
        m.dark_scheme = dark_scheme;
    }

    void get_language(std::string &lang, std::string &culture) const override {
        lang = "en";
        culture = "";
    }
};

} // namespace

/* ═══════════════════════════════════════════════════════
 * C API
 * ═══════════════════════════════════════════════════════ */
struct lh_ctx {
    LumoContainer c;
};

extern "C" {

lh_ctx *lh_create(void) {
    if (!TTF_WasInit())
        TTF_Init();
    return new lh_ctx();
}

void lh_destroy(lh_ctx *ctx) { delete ctx; }

int lh_add_font(lh_ctx *ctx, const char *family, const char *reg,
                const char *bold, const char *italic, const char *bold_italic) {
    FontFace f;
    f.family = family ? family : "";
    f.regular = reg ? reg : "";
    f.bold = bold ? bold : "";
    f.italic = italic ? italic : "";
    f.bold_italic = bold_italic ? bold_italic : "";
    ctx->c.faces.push_back(f);
    return (int)ctx->c.faces.size() - 1;
}

void lh_add_fallback_font(lh_ctx *ctx, int face) {
    if (!ctx || face < 0 || face >= (int)ctx->c.faces.size())
        return;
    for (int f : ctx->c.fallback_faces)
        if (f == face)
            return;
    ctx->c.fallback_faces.push_back(face);
}

void lh_set_prefs(lh_ctx *ctx, int reduced_motion, int dark_scheme) {
    ctx->c.reduced_motion = reduced_motion;
    ctx->c.dark_scheme = dark_scheme;
    if (ctx->c.doc)
        ctx->c.doc->media_changed();
}

void lh_set_scale(lh_ctx *ctx, float scale) {
    ctx->c.scale = scale > 0 ? scale : 1.f;
}

void lh_set_default_font(lh_ctx *ctx, const char *family, float size_px) {
    ctx->c.default_family = family ? family : "sans-serif";
    ctx->c.default_size = size_px;
}

void lh_load(lh_ctx *ctx, const char *html, const char *user_css) {
    ctx->c.doc = litehtml::document::createFromString(
        litehtml::estring(html ? html : ""), &ctx->c, litehtml::master_css,
        user_css ? user_css : "");
    /* `::before` and `::after` are born when the cascade is applied, that is
     * after the tree is built, so only here is it complete. */
    ctx->c.layout_styles.clear();
    ctx->c.layout_applied.clear();
    ctx->c.index_tree();
}

float lh_render(lh_ctx *ctx, float width, float viewport_h) {
    if (!ctx->c.doc)
        return 0;
    bool cambio = ctx->c.viewport_w != width || ctx->c.viewport_h != viewport_h;
    ctx->c.viewport_w = width;
    ctx->c.viewport_h = viewport_h;
    /* Media queries are evaluated against the viewport the container reports,
     * and that value only becomes current here. Without telling the document, an
     * `@media (max-width: ...)` rule stayed resolved against the previous size
     * and the page did not respond to the window being resized. */
    if (cambio && ctx->c.doc->media_changed())
        ctx->c.doc->render(width);
    return (float)ctx->c.doc->render(width);
}

float lh_content_height(lh_ctx *ctx) {
    return ctx->c.doc ? (float)ctx->c.doc->height() : 0.f;
}

void lh_draw(lh_ctx *ctx, float scroll_y) {
    ctx->c.cmds.clear();
    ctx->c.stops.clear();
    ctx->c.text_buf.clear();
    ctx->c.el_boxes.clear();
    ctx->c.el_boxes.resize(ctx->c.el_names.size());
    ctx->c.current_owner = -1;
    ctx->c.draw_seq = 0;
    if (!ctx->c.doc)
        return;
    ctx->c.scroll_y = scroll_y;
    /* The clip has to live in the same space as the drawn geometry. Since the
     * document is drawn offset by -scroll_y, that space is the viewport one and
     * the clip starts at 0, not at scroll_y. Putting it in document coordinates
     * made litehtml discard all the content as soon as the page scrolled. */
    litehtml::position clip(0, 0, ctx->c.viewport_w, ctx->c.viewport_h);
    ctx->c.doc->draw((litehtml::uint_ptr)0, 0, -scroll_y, &clip);
}

int lh_cmd_count(const lh_ctx *ctx) { return (int)ctx->c.cmds.size(); }
const lh_cmd *lh_cmds(const lh_ctx *ctx) { return ctx->c.cmds.data(); }
const lh_stop *lh_stops(const lh_ctx *ctx) { return ctx->c.stops.data(); }
const char *lh_text_buf(const lh_ctx *ctx) { return ctx->c.text_buf.data(); }

int lh_font_count(const lh_ctx *ctx) { return (int)ctx->c.fonts.size(); }
lh_font_info lh_font_at(const lh_ctx *ctx, int id) {
    if (id < 0 || id >= (int)ctx->c.fonts.size()) {
        lh_font_info z{};
        z.face = -1;
        return z;
    }
    return ctx->c.fonts[id].info;
}

void lh_font_at_into(const lh_ctx *ctx, int id, lh_font_info *out) {
    if (!out)
        return;
    *out = lh_font_at(ctx, id);
}

int lh_mouse_move(lh_ctx *ctx, float x, float y) {
    if (!ctx->c.doc)
        return 0;
    litehtml::position::vector redraw;
    /* (x, y) are document coordinates; (client_x, client_y) viewport ones.
     * litehtml uses the latter for `position: fixed` elements, which do not
     * scroll. */
    bool r = ctx->c.doc->on_mouse_over(
        x, y + ctx->c.scroll_y, x, y,
        [&](const litehtml::position &p) { redraw.push_back(p); });
    return r ? 1 : 0;
}

int lh_mouse_down(lh_ctx *ctx, float x, float y) {
    if (!ctx->c.doc)
        return 0;
    bool r = ctx->c.doc->on_lbutton_down(
        x, y + ctx->c.scroll_y, x, y, [](const litehtml::position &) {});
    return r ? 1 : 0;
}

int lh_mouse_up(lh_ctx *ctx, float x, float y) {
    if (!ctx->c.doc)
        return 0;
    ctx->c.last_click.clear();
    ctx->c.last_href.clear();
    bool r = ctx->c.doc->on_lbutton_up(
        x, y + ctx->c.scroll_y, x, y, [](const litehtml::position &) {});
    return r ? 1 : 0;
}

int lh_mouse_leave(lh_ctx *ctx) {
    if (!ctx->c.doc)
        return 0;
    return ctx->c.doc->on_mouse_leave([](const litehtml::position &) {}) ? 1 : 0;
}

const char *lh_last_click(const lh_ctx *ctx) { return ctx->c.last_click.c_str(); }
const char *lh_last_href(const lh_ctx *ctx) { return ctx->c.last_href.c_str(); }
const char *lh_cursor(const lh_ctx *ctx) { return ctx->c.cursor_name.c_str(); }
const char *lh_hover_id(const lh_ctx *ctx) { return ctx->c.hover_id.c_str(); }

int lh_element_box(lh_ctx *ctx, int idx, float *x, float *y, float *w, float *h) {
    if (idx < 0 || idx >= (int)ctx->c.el_boxes.size() || !ctx->c.el_boxes[idx].known)
        return 0;
    const ElBox &b = ctx->c.el_boxes[idx];
    if (x) *x = b.x;
    if (y) *y = b.y;
    if (w) *w = b.w;
    if (h) *h = b.h;
    return 1;
}

int lh_select(lh_ctx *ctx, const char *selector, int *out, int max) {
    if (!ctx->c.doc || !ctx->c.doc->root() || !out || max <= 0)
        return 0;
    litehtml::elements_list els;
    try {
        els = ctx->c.doc->root()->select_all(selector ? selector : "");
    } catch (...) {
        return 0;
    }
    int n = 0;
    for (auto &e : els) {
        int idx = ctx->c.index_of(e.get());
        if (idx < 0)
            continue;
        if (n >= max)
            break;
        out[n++] = idx;
    }
    return n;
}

int lh_element_count(const lh_ctx *ctx) { return (int)ctx->c.el_names.size(); }

/* Elements that can take keyboard focus, in document order. This is what a Tab
 * traversal walks. */
int lh_focusables(const lh_ctx *ctx, int *out, int max) {
    if (!ctx || !out || max <= 0)
        return 0;
    int n = 0;
    for (int idx : ctx->c.el_focusable) {
        if (n >= max)
            break;
        out[n++] = idx;
    }
    return n;
}

/* `data-action` of an element by index, or its `id` when it carries none. It is
 * what an Enter on the focused element has to dispatch. */
const char *lh_element_action(const lh_ctx *ctx, int idx) {
    if (!ctx || idx < 0 || idx >= (int)ctx->c.el_actions.size())
        return "";
    return ctx->c.el_actions[(size_t)idx].c_str();
}

static int lh_depth_of(const lh_ctx *ctx, int idx) {
    int d = 0;
    int p = idx;
    while (p >= 0 && p < (int)ctx->c.el_parent_of.size() && d < 512) {
        p = ctx->c.el_parent_of[(size_t)p];
        if (p < 0)
            break;
        d++;
    }
    return d;
}

/* The chain of elements under a point, innermost first.
 * CSS `:hover` applies to the ancestors too, so the whole chain is needed and
 * not only the topmost element. */
int lh_elements_at(const lh_ctx *ctx, float x, float y, int *out, int max) {
    if (!out || max <= 0)
        return 0;
    struct Hit { int idx; float area; int depth; int seq; };
    std::vector<Hit> hits;
    for (size_t i = 0; i < ctx->c.el_boxes.size(); i++) {
        const ElBox &b = ctx->c.el_boxes[i];
        if (!b.known)
            continue;
        if (ctx->c.box_hit((int)i, x, y))
            hits.push_back({(int)i, b.w * b.h, 0, 0});
    }
    /* Topmost first, which is paint order and not size: what was painted last
     * is in front. Within the same paint order the smaller box is the one in
     * front, and within the same box the deeper element is. */
    for (auto &h : hits) {
        h.depth = lh_depth_of(ctx, h.idx);
        h.seq = ctx->c.el_boxes[(size_t)h.idx].seq;
    }
    std::sort(hits.begin(), hits.end(), [](const Hit &a, const Hit &b) {
        if (a.seq != b.seq)
            return a.seq > b.seq;
        if (a.area != b.area)
            return a.area < b.area;
        return a.depth > b.depth;
    });
    int n = 0;
    for (auto &h : hits) {
        if (n >= max)
            break;
        out[n++] = h.idx;
    }
    return n;
}

/* Action of the deepest element under a point, climbing the ancestors until one
 * carries a `data-action` or an `id`. The equivalent of a browser bubbling the
 * click upwards, and it does not depend on litehtml's internal state: it
 * survives the document being reloaded between the press and the release. */
const char *lh_action_at(const lh_ctx *ctx, float x, float y) {
    int best = -1;
    float best_area = 0;
    int best_depth = -1;
    int best_seq = -1;
    for (size_t i = 0; i < ctx->c.el_boxes.size(); i++) {
        const ElBox &b = ctx->c.el_boxes[i];
        if (!b.known)
            continue;
        if (!ctx->c.box_hit((int)i, x, y))
            continue;
        if (i >= ctx->c.el_actions.size() || ctx->c.el_actions[i].empty())
            continue;
        float area = b.w * b.h;
        int depth = lh_depth_of(ctx, (int)i);
        int seq = b.seq;
        /* PAINT ORDER FIRST, geometry second. What is on top is what was
         * painted last, and `seq` is exactly that: litehtml walks the stacking
         * contexts and honors `z-index`, and `begin_element` stamps the order
         * as it goes. Deciding by "the smallest box wins" instead, which is
         * what this did, hands the click to whatever happens to be narrower
         * under the pointer: an open dropdown handed every one of its options
         * to the button underneath it, so a list could be opened and never
         * chosen from. It also broke the plainer case of a child that exactly
         * fills its parent (the value box of that same dropdown), where equal
         * areas kept the first found, always the ancestor.
         *
         * With the same paint order, the smaller box is the one in front, and
         * with the same box the deeper element is the real target, which is
         * what a browser reports. */
        if (best < 0 || seq > best_seq || (seq == best_seq && area < best_area) ||
            (seq == best_seq && area == best_area && depth > best_depth)) {
            best = (int)i;
            best_area = area;
            best_depth = depth;
            best_seq = seq;
        }
    }
    return best < 0 ? "" : ctx->c.el_actions[best].c_str();
}

/* The raw `style` attribute of an element, so lumo can read its own properties
 * out of it. That is what allows frame by frame animation from the app. */
/* The `id` attribute of an element, or "" when there is none. It works as a
 * stable identity across document rebuilds. */
const char *lh_element_path(const lh_ctx *ctx, int idx) {
    if (idx < 0 || idx >= (int)ctx->c.el_paths.size())
        return "";
    return ctx->c.el_paths[(size_t)idx].c_str();
}

const char *lh_element_id_of(const lh_ctx *ctx, int idx) {
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return "";
    return ctx->c.el_names[idx].c_str();
}

const char *lh_element_style(const lh_ctx *ctx, int idx) {
    if (idx < 0 || idx >= (int)ctx->c.el_styles.size())
        return "";
    return ctx->c.el_styles[idx].c_str();
}

int lh_element_parent(const lh_ctx *ctx, int idx) {
    if (idx < 0 || idx >= (int)ctx->c.el_parent_of.size())
        return -1;
    return ctx->c.el_parent_of[idx];
}

/* Queues a layout declaration for an element. Returns 1 when it differs from
 * the last applied one, that is, when layout has to be redone. */
int lh_set_layout_style(lh_ctx *ctx, int idx, const char *decls) {
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return 0;
    std::string d = decls ? decls : "";
    auto it = ctx->c.layout_applied.find(idx);
    if (it != ctx->c.layout_applied.end() && it->second == d)
        return 0;
    ctx->c.layout_styles[idx] = d;
    return 1;
}

/* Applies the pending declarations and recomputes the styles. Returns 1 when
 * something changed, so the caller redoes layout. */
int lh_flush_layout_styles(lh_ctx *ctx) {
    if (ctx->c.layout_styles.empty() || !ctx->c.doc || !ctx->c.doc->root())
        return 0;
    bool algo = false;
    for (auto &kv : ctx->c.layout_styles) {
        auto it = ctx->c.el_index.begin();
        const litehtml::element *el = nullptr;
        for (; it != ctx->c.el_index.end(); ++it)
            if (it->second == kv.first) {
                el = it->first;
                break;
            }
        if (!el)
            continue;
        auto *tag = const_cast<litehtml::html_tag *>(
            dynamic_cast<const litehtml::html_tag *>(el));
        if (!tag)
            continue;
        litehtml::style st;
        st.add(kv.second, "", &ctx->c);
        tag->add_style(st);
        ctx->c.layout_applied[kv.first] = kv.second;
        algo = true;
    }
    ctx->c.layout_styles.clear();
    if (algo)
        ctx->c.doc->root()->compute_styles();
    return algo ? 1 : 0;
}

/* Does this element scroll on its own? 0 no, 1 yes (`overflow: auto | scroll`).
 * And how much content it holds, which is what tells how far it can move. */
int lh_scroll_info(lh_ctx *ctx, int idx, float *content_h, float *box_h,
                   float *content_w, float *box_w) {
    if (content_h) *content_h = 0;
    if (box_h) *box_h = 0;
    if (content_w) *content_w = 0;
    if (box_w) *box_w = 0;
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return 0;
    /* find the element by index */
    const litehtml::element *el = nullptr;
    for (auto &kv : ctx->c.el_index)
        if (kv.second == idx) {
            el = kv.first;
            break;
        }
    if (!el)
        return 0;
    auto ov = el->css().get_overflow();
    if (ov != litehtml::overflow_scroll && ov != litehtml::overflow_auto)
        return 0;

    auto ri = const_cast<litehtml::element *>(el)->get_render_item();
    if (!ri)
        return 0;
    /* the height of the content box and the real height of what is inside: the
     * latter comes from the child that ends lowest */
    float caja = (float)ri->pos().height;
    float ancho = (float)ri->pos().width;
    float fondo = 0;
    float derecha = 0;
    for (const auto &hijo : ri->children()) {
        float b = (float)(hijo->pos().y + hijo->pos().height) +
                  (float)hijo->get_margins().bottom;
        if (b > fondo)
            fondo = b;
        float r = (float)(hijo->pos().x + hijo->pos().width) +
                  (float)hijo->get_margins().right;
        if (r > derecha)
            derecha = r;
    }
    if (fondo < caja)
        fondo = caja;
    if (derecha < ancho)
        derecha = ancho;
    if (content_h) *content_h = fondo;
    if (box_h) *box_h = caja;
    if (content_w) *content_w = derecha;
    if (box_w) *box_w = ancho;
    return 1;
}

/* Is it `position: sticky`? Returns 1 and leaves the offset it has to stick at
 * in `top`. The sticking itself is done by lumo while painting: it is the only
 * part of the cycle that knows where the scroll is. */
float lh_scroll_y(const lh_ctx *ctx) { return ctx->c.scroll_y; }

/* ═══════════════════════════════════════════════════════
 * System file dialogs
 *
 * SDL opens them asynchronously and answers through a callback. Since the
 * callback has to be C, it is handled here: what was chosen is stored and the
 * app polls it whenever it likes, without blocking the frame loop for an
 * instant.
 * ═══════════════════════════════════════════════════════ */
namespace {
std::vector<std::string> dlg_result;
int dlg_state = 0; /* 0 nada, 1 abierto, 2 listo, 3 cancelado */

void SDLCALL dlg_cb(void *, const char *const *filelist, int) {
    dlg_result.clear();
    if (!filelist) {
        dlg_state = 3; /* error */
        return;
    }
    for (int i = 0; filelist[i]; i++)
        dlg_result.push_back(filelist[i]);
    dlg_state = dlg_result.empty() ? 3 : 2;
}
} // namespace

void lh_open_file_dialog(void *win, int allow_many) {
    dlg_state = 1;
    dlg_result.clear();
    SDL_ShowOpenFileDialog(dlg_cb, nullptr, (SDL_Window *)win, nullptr, 0,
                           nullptr, allow_many != 0);
}

void lh_save_file_dialog(void *win) {
    dlg_state = 1;
    dlg_result.clear();
    SDL_ShowSaveFileDialog(dlg_cb, nullptr, (SDL_Window *)win, nullptr, 0,
                           nullptr);
}

void lh_pick_folder_dialog(void *win) {
    dlg_state = 1;
    dlg_result.clear();
    SDL_ShowOpenFolderDialog(dlg_cb, nullptr, (SDL_Window *)win, nullptr, false);
}

int lh_dialog_state(void) { return dlg_state; }
int lh_dialog_count(void) { return (int)dlg_result.size(); }

const char *lh_dialog_path(int i) {
    if (i < 0 || i >= (int)dlg_result.size())
        return "";
    return dlg_result[i].c_str();
}

void lh_dialog_clear(void) {
    dlg_state = 0;
    dlg_result.clear();
}

int lh_sticky_info(lh_ctx *ctx, int idx, float *top) {
    if (top) *top = 0;
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return 0;
    const litehtml::element *el = nullptr;
    for (auto &kv : ctx->c.el_index)
        if (kv.second == idx) {
            el = kv.first;
            break;
        }
    if (!el || el->css().get_position() != litehtml::element_position_sticky)
        return 0;
    auto t = el->css().get_offsets().top;
    if (top)
        *top = t.is_predefined() ? 0.f : (float)t.val();
    return 1;
}

/* ── accessibility tree ────────────────────────────────
 *
 * There is no bridge to AT-SPI or UIA (that is platform work), but there is
 * everything needed to build one, or for the app itself to narrate what it
 * shows: the role of each element, its accessible name and its box.
 *
 * The role comes from the tag and from `role=`, and the name from `aria-label`,
 * `alt`, `title` or the text it contains, in that order, which is the algorithm
 * browsers use. */
const char *lh_a11y_role(lh_ctx *ctx, int idx) {
    static std::string out;
    out.clear();
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return "";
    const litehtml::element *el = nullptr;
    for (auto &kv : ctx->c.el_index)
        if (kv.second == idx) {
            el = kv.first;
            break;
        }
    if (!el)
        return "";
    const char *r = el->get_attr("role");
    if (r && *r) {
        out = r;
        return out.c_str();
    }
    std::string tag = litehtml::_s(el->tag());
    if (tag == "a")
        out = "link";
    else if (tag == "button")
        out = "button";
    else if (tag == "input")
        out = "textbox";
    else if (tag == "img")
        out = "image";
    else if (tag == "ul" || tag == "ol")
        out = "list";
    else if (tag == "li")
        out = "listitem";
    else if (tag.size() == 2 && tag[0] == 'h' && tag[1] >= '1' && tag[1] <= '6')
        out = "heading";
    else if (tag == "nav")
        out = "navigation";
    else if (tag == "header")
        out = "banner";
    else if (tag == "footer")
        out = "contentinfo";
    else if (tag == "main")
        out = "main";
    else if (tag == "table")
        out = "table";
    else
        out = "";
    return out.c_str();
}

const char *lh_a11y_name(lh_ctx *ctx, int idx) {
    static std::string out;
    out.clear();
    if (idx < 0 || idx >= (int)ctx->c.el_names.size())
        return "";
    const litehtml::element *el = nullptr;
    for (auto &kv : ctx->c.el_index)
        if (kv.second == idx) {
            el = kv.first;
            break;
        }
    if (!el)
        return "";
    const char *a = el->get_attr("aria-label");
    if (!a || !*a)
        a = el->get_attr("alt");
    if (!a || !*a)
        a = el->get_attr("title");
    if (a && *a) {
        out = a;
        return out.c_str();
    }
    const_cast<litehtml::element *>(el)->get_text(out);
    /* trim spaces and collapse the inner ones */
    std::string limpio;
    bool espacio = false;
    for (char c : out) {
        if (c == ' ' || c == '\n' || c == '\t' || c == '\r') {
            espacio = !limpio.empty();
            continue;
        }
        if (espacio) {
            limpio += ' ';
            espacio = false;
        }
        limpio += c;
    }
    out = limpio;
    return out.c_str();
}

int lh_pseudo_of(const lh_ctx *ctx, int idx, int kind) {
    if (idx < 0 || idx >= (int)ctx->c.el_before_of.size())
        return -1;
    return kind == 0 ? ctx->c.el_before_of[idx] : ctx->c.el_after_of[idx];
}

int lh_element_index(lh_ctx *ctx, const char *id) {
    auto it = ctx->c.el_ids.find(id ? id : "");
    return it == ctx->c.el_ids.end() ? -1 : it->second;
}

static int element_rect_impl(lh_ctx *ctx, const char *sel, float *x, float *y,
                             float *w, float *h, bool viewport) {
    if (!ctx->c.doc || !ctx->c.doc->root())
        return 0;
    auto el = ctx->c.doc->root()->select_one(sel ? sel : "");
    if (!el)
        return 0;

    /* The box recorded while drawing is preferred: it is the **border box**
     * (padding and border included), which is what getBoundingClientRect returns
     * on the web, and it is in viewport coordinates. litehtml's
     * `get_placement()` gives the content box and in some flex containers is not
     * even populated. */
    {
        int idx = ctx->c.index_of(el.get());
        if (idx >= 0 && idx < (int)ctx->c.el_boxes.size() &&
            ctx->c.el_boxes[idx].known) {
            const ElBox &b = ctx->c.el_boxes[idx];
            if (x) *x = b.x;
            if (y) *y = b.y + (viewport ? 0.f : ctx->c.scroll_y);
            if (w) *w = b.w;
            if (h) *h = b.h;
            return 1;
        }
    }

    /* Fallback: elements with no tag of their own (img, li, a, ...). */
    litehtml::position p = el->get_placement();
    if (x) *x = (float)p.x;
    if (y) *y = (float)p.y - (viewport ? ctx->c.scroll_y : 0.f);
    if (w) *w = (float)p.width;
    if (h) *h = (float)p.height;
    return 1;
}

/* Viewport coordinates, like getBoundingClientRect(). */
int lh_element_rect(lh_ctx *ctx, const char *sel, float *x, float *y, float *w,
                    float *h) {
    return element_rect_impl(ctx, sel, x, y, w, h, true);
}

/* Document coordinates, like offsetTop: what you need to work out where to
 * scroll to. */
int lh_element_doc_rect(lh_ctx *ctx, const char *sel, float *x, float *y,
                        float *w, float *h) {
    return element_rect_impl(ctx, sel, x, y, w, h, false);
}

int lh_element_id(lh_ctx *ctx, const char *sel) {
    if (!ctx->c.doc || !ctx->c.doc->root())
        return -1;
    auto el = ctx->c.doc->root()->select_one(sel ? sel : "");
    if (!el)
        return -1;
    const char *id = el->get_attr("id");
    if (!id)
        return -1;
    auto it = ctx->c.el_ids.find(id);
    return it == ctx->c.el_ids.end() ? -1 : it->second;
}

void lh_register_image(lh_ctx *ctx, const char *url, int w, int h, int id) {
    if (!url)
        return;
    litehtml::size sz;
    sz.width = w;
    sz.height = h;
    ctx->c.image_sizes[url] = sz;
    ctx->c.image_ids[url] = id;
}

int lh_pending_image_count(const lh_ctx *ctx) {
    return (int)ctx->c.pending_images.size();
}
const char *lh_pending_image(const lh_ctx *ctx, int i) {
    if (i < 0 || i >= (int)ctx->c.pending_images.size())
        return "";
    return ctx->c.pending_images[i].c_str();
}
void lh_clear_pending_images(lh_ctx *ctx) { ctx->c.pending_images.clear(); }

unsigned char *lh_decode_image(const char *path, int *w, int *h) {
    int n = 0;
    /* four fixed channels: RGBA, which is what SDL's texture expects */
    unsigned char *px = stbi_load(path, w, h, &n, 4);
    return px;
}

void lh_free_image(unsigned char *px) { stbi_image_free(px); }

/* ── SVG ──────────────────────────────────────────────── */
static unsigned char *rasterizar(NSVGimage *svg, float scale, int req_w, int req_h,
                                 int *out_w, int *out_h) {
    if (!svg) {
        return nullptr;
    }
    float base_w = svg->width > 0 ? svg->width : 100.f;
    float base_h = svg->height > 0 ? svg->height : 100.f;

    /* If a specific size is asked for, the scale is adjusted to fill it, just as
     * a browser does with the width and height of an <img>. */
    float sx = req_w > 0 ? static_cast<float>(req_w) / base_w : 1.f;
    float sy = req_h > 0 ? static_cast<float>(req_h) / base_h : 1.f;
    float s = req_w > 0 && req_h > 0 ? std::min(sx, sy) : (req_w > 0 ? sx : (req_h > 0 ? sy : 1.f));
    s *= scale > 0 ? scale : 1.f;

    int w = static_cast<int>(base_w * s + 0.5f);
    int h = static_cast<int>(base_h * s + 0.5f);
    if (w < 1) w = 1;
    if (h < 1) h = 1;

    auto *px = static_cast<unsigned char *>(malloc(static_cast<size_t>(w) * h * 4));
    if (!px) {
        nsvgDelete(svg);
        return nullptr;
    }
    NSVGrasterizer *rast = nsvgCreateRasterizer();
    /* nanosvgrast does analytic coverage antialiasing, which is exactly what
     * lumo's shape rasterizer lacks. */
    nsvgRasterize(rast, svg, 0, 0, s, px, w, h, w * 4);
    nsvgDeleteRasterizer(rast);
    nsvgDelete(svg);

    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
    return px;
}

unsigned char *lh_rasterize_svg(const char *path, float scale, int req_w, int req_h,
                                int *out_w, int *out_h) {
    if (!path) {
        return nullptr;
    }
    return rasterizar(nsvgParseFromFile(path, "px", 96.0f), scale, req_w, req_h, out_w, out_h);
}

/* ═══════════════════════════════════════════════════════
 * Background image loader
 *
 * Decoding a PNG or rasterizing an SVG takes milliseconds, and doing it inside
 * the frame loop is exactly how a view that opens with twenty images gets a
 * visible hitch. The decoding happens on a worker thread; what stays on the
 * frame loop is only the part that has to, which is creating the GPU texture.
 *
 * The queue is deliberately small and dumb: a list of paths in, a list of
 * decoded buffers out, one mutex around each. The worker never touches SDL's
 * renderer, only stb_image and nanosvg, both of which are reentrant.
 * ═══════════════════════════════════════════════════════ */
namespace {

    struct LoadJob {
        std::string path;
        float scale;
    };

    struct LoadDone {
        std::string path;
        unsigned char *pixels;
        int w, h;
        bool is_svg;
    };

    SDL_Mutex *loader_mtx = nullptr;
    SDL_Condition *loader_cv = nullptr;
    SDL_Thread *loader_thread = nullptr;
    std::vector<LoadJob> loader_jobs;
    std::vector<LoadDone> loader_done;
    bool loader_quit = false;

    bool path_is_svg(const std::string &p) {
        if (p.size() < 4)
            return false;
        std::string tail = p.substr(p.size() - 4);
        for (char &c : tail)
            c = (char)std::tolower((unsigned char)c);
        return tail == ".svg";
    }

    int SDLCALL loader_main(void *) {
        for (;;) {
            LoadJob job;
            SDL_LockMutex(loader_mtx);
            while (loader_jobs.empty() && !loader_quit)
                SDL_WaitCondition(loader_cv, loader_mtx);
            if (loader_quit && loader_jobs.empty()) {
                SDL_UnlockMutex(loader_mtx);
                return 0;
            }
            job = loader_jobs.front();
            loader_jobs.erase(loader_jobs.begin());
            SDL_UnlockMutex(loader_mtx);

            LoadDone out;
            out.path = job.path;
            out.pixels = nullptr;
            out.w = 0;
            out.h = 0;
            out.is_svg = path_is_svg(job.path);
            if (out.is_svg) {
                out.pixels = lh_rasterize_svg(job.path.c_str(), job.scale, 0, 0,
                                              &out.w, &out.h);
            } else {
                out.pixels = lh_decode_image(job.path.c_str(), &out.w, &out.h);
            }

            SDL_LockMutex(loader_mtx);
            loader_done.push_back(out);
            SDL_UnlockMutex(loader_mtx);
        }
    }

} // namespace

void lh_loader_request(const char *path, float scale) {
    if (!path || !*path)
        return;
    if (!loader_mtx) {
        loader_mtx = SDL_CreateMutex();
        loader_cv = SDL_CreateCondition();
    }
    SDL_LockMutex(loader_mtx);
    loader_jobs.push_back({std::string(path), scale});
    SDL_UnlockMutex(loader_mtx);
    if (!loader_thread)
        loader_thread = SDL_CreateThread(loader_main, "lumo-images", nullptr);
    SDL_SignalCondition(loader_cv);
}

int lh_loader_ready(void) {
    if (!loader_mtx)
        return 0;
    SDL_LockMutex(loader_mtx);
    int n = (int)loader_done.size();
    SDL_UnlockMutex(loader_mtx);
    return n;
}

unsigned char *lh_loader_take(char *path_out, int path_max, int *w, int *h,
                              int *is_svg) {
    if (!loader_mtx)
        return nullptr;
    SDL_LockMutex(loader_mtx);
    if (loader_done.empty()) {
        SDL_UnlockMutex(loader_mtx);
        return nullptr;
    }
    LoadDone d = loader_done.front();
    loader_done.erase(loader_done.begin());
    SDL_UnlockMutex(loader_mtx);

    if (path_out && path_max > 0) {
        int n = (int)d.path.size();
        if (n > path_max - 1)
            n = path_max - 1;
        memcpy(path_out, d.path.c_str(), (size_t)n);
        path_out[n] = 0;
    }
    if (w)
        *w = d.w;
    if (h)
        *h = d.h;
    if (is_svg)
        *is_svg = d.is_svg ? 1 : 0;
    return d.pixels;
}

void lh_loader_stop(void) {
    if (!loader_thread)
        return;
    SDL_LockMutex(loader_mtx);
    loader_quit = true;
    SDL_UnlockMutex(loader_mtx);
    SDL_SignalCondition(loader_cv);
    SDL_WaitThread(loader_thread, nullptr);
    loader_thread = nullptr;
    for (LoadDone &d : loader_done)
        if (d.pixels)
            lh_free_image(d.pixels);
    loader_done.clear();
}

/* ═══════════════════════════════════════════════════════
 * Background jobs
 *
 * The frame loop is a single thread and has to stay that way: it owns the
 * document, the renderer and the state of the application. Anything that takes
 * longer than a frame (parsing a file, a query, a computation) has to run
 * somewhere else, and the result has to come back at a point where touching the
 * state is safe.
 *
 * That is what this is: a pool of worker threads that call back into the
 * application's own Mojo function, and a queue of results the frame loop drains
 * at the top of each frame, marking the frame dirty so the interface redraws
 * with what arrived.
 *
 * The application's entry point is a symbol, not a pointer, because Mojo can
 * export a function with the C ABI but cannot hand out a callable address:
 *
 *     @export("lumo_job_run", abi("C"))
 *     def job_run(id: Int, kind: Int, payload: Int) -> Int32: ...
 *
 * It is declared weak, so a program that queues no jobs does not have to define
 * it. The built-in kinds below need no Mojo at all.
 * ═══════════════════════════════════════════════════════ */

extern "C" {
/* Implemented in Mojo by the application. Weak: absent is fine. */
__attribute__((weak)) int lumo_job_run(long id, long kind, const char *payload);
}

namespace {

    struct Job {
        int id;
        int kind;
        std::string payload;
    };

    struct JobDone {
        int id;
        int kind;
        std::string result;
    };

    SDL_Mutex *job_mtx = nullptr;
    SDL_Condition *job_cv = nullptr;
    std::vector<SDL_Thread *> job_threads;
    std::vector<Job> job_queue;
    std::vector<JobDone> job_done;
    std::map<int, std::string> job_results; /* what a job left with lh_job_result */
    int job_next_id = 1;
    bool job_quit = false;

    /* Reads a whole file. The one job every interface ends up needing, and it
     * needs no callback into the application. */
    std::string job_read_file(const std::string &path) {
        FILE *f = fopen(path.c_str(), "rb");
        if (!f)
            return std::string();
        std::string out;
        char buf[8192];
        size_t n;
        while ((n = fread(buf, 1, sizeof(buf), f)) > 0)
            out.append(buf, n);
        fclose(f);
        return out;
    }

    int SDLCALL job_worker(void *) {
        for (;;) {
            Job job;
            SDL_LockMutex(job_mtx);
            while (job_queue.empty() && !job_quit)
                SDL_WaitCondition(job_cv, job_mtx);
            if (job_quit && job_queue.empty()) {
                SDL_UnlockMutex(job_mtx);
                return 0;
            }
            job = job_queue.front();
            job_queue.erase(job_queue.begin());
            SDL_UnlockMutex(job_mtx);

            std::string result;
            if (job.kind == LH_JOB_READ_FILE) {
                result = job_read_file(job.payload);
            } else if (lumo_job_run) {
                /* The application computes and leaves its answer with
                 * `lh_job_result`, so the string is copied on this side and
                 * nothing of Mojo's has to survive the trip. */
                lumo_job_run(job.id, job.kind, job.payload.c_str());
                SDL_LockMutex(job_mtx);
                auto it = job_results.find(job.id);
                if (it != job_results.end()) {
                    result = it->second;
                    job_results.erase(it);
                }
                SDL_UnlockMutex(job_mtx);
            }

            SDL_LockMutex(job_mtx);
            job_done.push_back({job.id, job.kind, result});
            SDL_UnlockMutex(job_mtx);
        }
    }

    void job_pool_start(int workers) {
        if (!job_mtx) {
            job_mtx = SDL_CreateMutex();
            job_cv = SDL_CreateCondition();
        }
        while ((int)job_threads.size() < workers)
            job_threads.push_back(SDL_CreateThread(job_worker, "lumo-job", nullptr));
    }

} // namespace

int lh_job_start(int kind, const char *payload, int workers) {
    job_pool_start(workers > 0 ? workers : 2);
    SDL_LockMutex(job_mtx);
    int id = job_next_id++;
    job_queue.push_back({id, kind, payload ? std::string(payload) : std::string()});
    SDL_UnlockMutex(job_mtx);
    SDL_SignalCondition(job_cv);
    return id;
}

void lh_job_result(int id, const char *text) {
    if (!job_mtx)
        return;
    SDL_LockMutex(job_mtx);
    job_results[id] = text ? std::string(text) : std::string();
    SDL_UnlockMutex(job_mtx);
}

int lh_job_ready(void) {
    if (!job_mtx)
        return 0;
    SDL_LockMutex(job_mtx);
    int n = (int)job_done.size();
    SDL_UnlockMutex(job_mtx);
    return n;
}

int lh_job_take(int *kind, char *out, int max) {
    if (!job_mtx)
        return 0;
    SDL_LockMutex(job_mtx);
    if (job_done.empty()) {
        SDL_UnlockMutex(job_mtx);
        return 0;
    }
    JobDone d = job_done.front();
    job_done.erase(job_done.begin());
    SDL_UnlockMutex(job_mtx);

    if (kind)
        *kind = d.kind;
    if (out && max > 0) {
        int n = (int)d.result.size();
        if (n > max - 1)
            n = max - 1;
        memcpy(out, d.result.c_str(), (size_t)n);
        out[n] = 0;
    }
    return d.id;
}

int lh_job_result_size(void) {
    if (!job_mtx)
        return 0;
    SDL_LockMutex(job_mtx);
    int n = job_done.empty() ? 0 : (int)job_done.front().result.size();
    SDL_UnlockMutex(job_mtx);
    return n;
}

void lh_job_stop(void) {
    if (job_threads.empty())
        return;
    SDL_LockMutex(job_mtx);
    job_quit = true;
    SDL_UnlockMutex(job_mtx);
    SDL_BroadcastCondition(job_cv);
    for (SDL_Thread *t : job_threads)
        SDL_WaitThread(t, nullptr);
    job_threads.clear();
}

/* ── Subpixel antialiasing ────────────────────────────── */
unsigned char *lh_text_lcd(void *font3x, const char *text, int len, int cr, int cg,
                           int cb, int *out_w, int *out_h) {
    /* The length arrives explicitly: Mojo strings built in memory are not NUL
     * terminated, and measuring them with strlen read past the end. */
    if (!font3x || !text || len <= 0) {
        return nullptr;
    }
    /* Rasterized at triple size: the columns of the result are the subpixels of
     * the panel. */
    SDL_Color blanco = {255, 255, 255, 255};
    SDL_Surface *s = TTF_RenderText_Blended(static_cast<TTF_Font *>(font3x), text,
                                            static_cast<size_t>(len), blanco);
    if (!s) {
        return nullptr;
    }
    SDL_Surface *conv = SDL_ConvertSurface(s, SDL_PIXELFORMAT_RGBA32);
    SDL_DestroySurface(s);
    if (!conv) {
        return nullptr;
    }

    int w3 = conv->w;
    int h3 = conv->h;
    int w = w3 / 3;
    int h = h3 / 3;
    if (w < 1) w = 1;
    if (h < 1) h = 1;

    auto *src = static_cast<unsigned char *>(conv->pixels);
    int pitch = conv->pitch;

    /* coverage per subpixel: the vertical average of the three rows */
    std::vector<float> cov(static_cast<size_t>(w3) * h, 0.f);
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w3; x++) {
            float acc = 0;
            for (int k = 0; k < 3; k++) {
                int sy = y * 3 + k;
                if (sy >= h3) break;
                acc += static_cast<float>(src[sy * pitch + x * 4 + 3]) / 255.f;
            }
            cov[static_cast<size_t>(y) * w3 + x] = acc / 3.f;
        }
    }
    SDL_DestroySurface(conv);

    /* A 5 tap FIR filter over the subpixels. Without it a vertical edge shows
     * color fringes; the filter spreads the energy across neighbours and cancels
     * them, which is the key step in ClearType. */
    static const float fir[5] = {1.f / 9, 2.f / 9, 3.f / 9, 2.f / 9, 1.f / 9};

    auto *out = static_cast<unsigned char *>(malloc(static_cast<size_t>(w) * h * 4));
    if (!out) {
        return nullptr;
    }
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            float canal[3];
            for (int c = 0; c < 3; c++) {
                int centro = x * 3 + c;
                float acc = 0;
                for (int t = -2; t <= 2; t++) {
                    int sx = centro + t;
                    if (sx < 0 || sx >= w3) continue;
                    acc += cov[static_cast<size_t>(y) * w3 + sx] * fir[t + 2];
                }
                canal[c] = acc > 1.f ? 1.f : acc;
            }
            size_t o = (static_cast<size_t>(y) * w + x) * 4;
            /* color already multiplied by the coverage of its channel */
            out[o + 0] = static_cast<unsigned char>(static_cast<float>(cr) * canal[0]);
            out[o + 1] = static_cast<unsigned char>(static_cast<float>(cg) * canal[1]);
            out[o + 2] = static_cast<unsigned char>(static_cast<float>(cb) * canal[2]);
            out[o + 3] = static_cast<unsigned char>(255.f * (canal[0] + canal[1] + canal[2]) / 3.f);
        }
    }
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
    return out;
}

unsigned char *lh_rasterize_svg_data(const char *data, float scale, int req_w,
                                     int req_h, int *out_w, int *out_h) {
    if (!data) {
        return nullptr;
    }
    /* nsvgParse modifies the buffer, so it gets a copy */
    std::vector<char> copia(data, data + strlen(data) + 1);
    return rasterizar(nsvgParse(copia.data(), "px", 96.0f), scale, req_w, req_h, out_w, out_h);
}

} // extern "C"
