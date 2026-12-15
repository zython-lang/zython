/*
 * lumo_html — a C API over litehtml.
 *
 * litehtml parses the HTML, applies the CSS cascade (with real specificity and
 * inheritance) and computes the layout. It draws nothing: it emits calls into a
 * "document_container". This shim implements that container and, instead of
 * drawing, **records a flat command list** that Mojo reads and rasterizes with
 * its own painter on SDL3.
 *
 * The boundary is plain C and POD: Mojo only has to read arrays of structs,
 * with no function pointers and no C++ in the way.
 */
#ifndef LUMO_HTML_H
#define LUMO_HTML_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ── command kinds ─────────────────────────────────────── */
enum lh_cmd_kind {
    LH_CMD_RECT = 0,      /* solid fill with radii              */
    LH_CMD_LINEAR = 1,    /* linear gradient                    */
    LH_CMD_RADIAL = 2,    /* radial gradient                    */
    LH_CMD_CONIC = 3,     /* conic gradient                     */
    LH_CMD_TEXT = 4,      /* one run of text                    */
    LH_CMD_BORDERS = 5,   /* the four borders of a box          */
    LH_CMD_IMAGE = 6,     /* image                              */
    LH_CMD_CLIP_PUSH = 7, /* clip begins                        */
    LH_CMD_CLIP_POP = 8,  /* clip ends                          */
    LH_CMD_MARKER = 9     /* list bullet                        */
};

/* One draw command. All POD, so Mojo reads it straight from memory. */
typedef struct {
    int32_t kind;
    float x, y, w, h;

    /* per corner radii (x and y separately, as in CSS) */
    float rtl_x, rtl_y, rtr_x, rtr_y, rbr_x, rbr_y, rbl_x, rbl_y;

    /* main color */
    uint8_t r, g, b, a;

    /* gradients: endpoints plus the stop range in the global array */
    float gx1, gy1, gx2, gy2, grad_r1, grad_r2, grad_angle;
    int32_t stop_first, stop_count;

    /* text: offset into the text buffer plus the font */
    int32_t text_off, text_len, font_id;

    /* borders: width and color per side (t, r, b, l) */
    float bw_t, bw_r, bw_b, bw_l;
    uint8_t bc[16];
    int32_t bstyle[4];

    /* image */
    int32_t image_id;

    /* the element that produced the command: lets it animate with no relayout */
    int32_t el_id;
} lh_cmd;

typedef struct {
    float offset;
    uint8_t r, g, b, a;
} lh_stop;

/* Data of a font the CSS asked for. Mojo opens the same file. */
typedef struct {
    int32_t face;   /* index into the registered family table */
    float size;     /* pixels */
    int32_t bold;
    int32_t italic;
    int32_t underline;
    int32_t strikethrough;
    /* letter-spacing in pixels: added after each character, so the text has to
     * be drawn letter by letter. */
    float spacing;
} lh_font_info;

typedef struct lh_ctx lh_ctx;

/* ── lifecycle ─────────────────────────────────────────── */
lh_ctx *lh_create(void);
void lh_destroy(lh_ctx *ctx);

/* Registers a font file for a CSS family.
 * `family` is what you write in `font-family` ("Inter", "monospace", ...).
 * Returns the face index that later shows up in lh_font_info. */
int lh_add_font(lh_ctx *ctx, const char *family, const char *path_regular,
                const char *path_bold, const char *path_italic,
                const char *path_bold_italic);
void lh_set_default_font(lh_ctx *ctx, const char *family, float size_px);
/* Adds a face to the glyph fallback chain, by the index `lh_add_font` returned.
 * When the family the CSS asked for has no glyph for a character, the fallbacks
 * are tried in registration order, exactly as a browser does. */
void lh_add_fallback_font(lh_ctx *ctx, int face);

/* Supersampling factor of the rasterizer. Fonts are opened at size*scale and
 * metrics are returned divided by scale, so layout uses exactly the same widths
 * the drawing will later use. */
void lh_set_scale(lh_ctx *ctx, float scale);
/* User preferences that `@media` can query: `prefers-reduced-motion` and
 * `prefers-color-scheme`. */
void lh_set_prefs(lh_ctx *ctx, int reduced_motion, int dark_scheme);

/* ── document ──────────────────────────────────────────── */
void lh_load(lh_ctx *ctx, const char *html, const char *user_css);
float lh_render(lh_ctx *ctx, float width, float viewport_h);
float lh_content_height(lh_ctx *ctx);

/* Builds the command list for the current viewport. */
void lh_draw(lh_ctx *ctx, float scroll_y);
int lh_cmd_count(const lh_ctx *ctx);
const lh_cmd *lh_cmds(const lh_ctx *ctx);
const lh_stop *lh_stops(const lh_ctx *ctx);
const char *lh_text_buf(const lh_ctx *ctx);

/* ── fonts ─────────────────────────────────────────────── */
int lh_font_count(const lh_ctx *ctx);
lh_font_info lh_font_at(const lh_ctx *ctx, int font_id);
/* Same as lh_font_at but writing into caller memory: it avoids depending on how
 * each ABI returns structs by value. */
void lh_font_at_into(const lh_ctx *ctx, int font_id, lh_font_info *out);

/* ── events ────────────────────────────────────────────── */
/* They return 1 when the document changed and has to be redrawn. */
int lh_mouse_move(lh_ctx *ctx, float x, float y);
int lh_mouse_down(lh_ctx *ctx, float x, float y);
int lh_mouse_up(lh_ctx *ctx, float x, float y);
int lh_mouse_leave(lh_ctx *ctx);
/* id / data-action of the last clicked element ("" when there was none). */
const char *lh_last_click(const lh_ctx *ctx);
const char *lh_last_href(const lh_ctx *ctx);
const char *lh_cursor(const lh_ctx *ctx);
/* id of the element under the pointer, for tooltips or custom states. */
const char *lh_hover_id(const lh_ctx *ctx);
/* Action (`data-action`, or `id` when absent) of the element under a point.
 * It does not depend on engine state, so it keeps working even if the document
 * was reloaded between the press and the release. */
const char *lh_action_at(const lh_ctx *ctx, float x, float y);

/* ── DOM queries ───────────────────────────────────────── */
/* COORDINATE CONVENTION: everything entering or leaving this API is in
 * **viewport** pixels (what is on screen), exactly as on the web with
 * getBoundingClientRect and mouse events. The conversion into document space is
 * done by the shim using the scroll of the last draw pass.
 *
 * Rectangle of an element in viewport coordinates. 1 when it was found. */
int lh_element_rect(lh_ctx *ctx, const char *selector, float *x, float *y,
                    float *w, float *h);
/* The same but in document coordinates (like offsetTop), for computing scroll
 * targets. */
int lh_element_doc_rect(lh_ctx *ctx, const char *selector, float *x, float *y,
                        float *w, float *h);
/* Internal element index for a selector (to animate by el_id). */
int lh_element_id(lh_ctx *ctx, const char *selector);
/* Index from the id attribute, and the inverse: element box by index. */
int lh_element_index(lh_ctx *ctx, const char *id);
/* Resolves a CSS selector to element indices using litehtml's own matcher (it
 * supports descendants, classes, attributes, :nth-child, and so on).
 * Returns how many it wrote into `out`. */
int lh_select(lh_ctx *ctx, const char *selector, int *out, int max);
int lh_element_count(const lh_ctx *ctx);
/* The containing element of another (-1 at the root), to tell whether a command
 * belongs to an element's subtree. */
int lh_element_parent(const lh_ctx *ctx, int idx);
/* ── accessibility ─────────────────────────────────────── */
/* Accessible role and name of an element, following the same rules a browser
 * uses. They are there to narrate the interface or to build a bridge to the
 * system accessibility service. */
const char *lh_a11y_role(lh_ctx *ctx, int idx);
const char *lh_a11y_name(lh_ctx *ctx, int idx);

/* ── system file dialogs ───────────────────────────────── */
/* They open without blocking; the result is polled with lh_dialog_state():
 * 0 nothing, 1 open, 2 a result is ready, 3 cancelled. */
void lh_open_file_dialog(void *win, int allow_many);
void lh_save_file_dialog(void *win);
void lh_pick_folder_dialog(void *win);
int lh_dialog_state(void);
int lh_dialog_count(void);
const char *lh_dialog_path(int i);
void lh_dialog_clear(void);

/* The scroll offset the last frame was drawn with. */
float lh_scroll_y(const lh_ctx *ctx);
/* `position: sticky`: 1 when it is, leaving the stick offset in `top`. */
int lh_sticky_info(lh_ctx *ctx, int idx, float *top);
/* A container that scrolls on its own (`overflow: auto|scroll`): returns 1 and
 * leaves the inner height in `content_h` and the box height in `box_h`. */
int lh_scroll_info(lh_ctx *ctx, int idx, float *content_h, float *box_h,
                   float *content_w, float *box_w);
/* Pseudo-element of an element: kind 0 = ::before, 1 = ::after. -1 when there
 * is none. The CSS cascade creates them, not the HTML, but they have their own
 * index and animate like any other element. */
int lh_pseudo_of(const lh_ctx *ctx, int idx, int kind);
/* Animated properties that change layout: they go back to litehtml before
 * measuring. `set` queues one and returns 1 when it changed; `flush` applies
 * them and returns 1 when layout has to be redone. */
int lh_set_layout_style(lh_ctx *ctx, int idx, const char *decls);
int lh_flush_layout_styles(lh_ctx *ctx);
/* The raw `style` attribute, to read lumo's properties out of it. */
const char *lh_element_style(const lh_ctx *ctx, int idx);
/* Element `id` by index: a stable identity across rebuilds. */
const char *lh_element_id_of(const lh_ctx *ctx, int idx);
/* Structural path of an element ("/0/2/1"): the identity of one that carries no
 * `id`, stable across a rebuild that inserts or removes nodes elsewhere. */
const char *lh_element_path(const lh_ctx *ctx, int idx);
/* Elements that can take keyboard focus, in document order: an explicit
 * `tabindex` of zero or more, a natively focusable tag, or anything with a
 * `data-action`. Only elements carrying an `id` are listed, because focus is
 * addressed by id. Returns how many it wrote into `out`. */
int lh_focusables(const lh_ctx *ctx, int *out, int max);
/* `data-action` of an element by index, or its `id` when it has none. */
const char *lh_element_action(const lh_ctx *ctx, int idx);
/* The chain of elements under a point, innermost first. */
int lh_elements_at(const lh_ctx *ctx, float x, float y, int *out, int max);
int lh_element_box(lh_ctx *ctx, int idx, float *x, float *y, float *w, float *h);

/* ── images ────────────────────────────────────────────── */
/* Mojo decodes and registers: the shim only needs the size, for layout. */
void lh_register_image(lh_ctx *ctx, const char *url, int w, int h, int image_id);
/* URLs the document asked for that are not registered yet. */
int lh_pending_image_count(const lh_ctx *ctx);
const char *lh_pending_image(const lh_ctx *ctx, int i);
void lh_clear_pending_images(lh_ctx *ctx);

/* Decodes PNG/JPG/BMP/GIF to RGBA (stb_image, public domain).
 * Returns the pixel buffer, which has to be freed with lh_free_image. */
unsigned char *lh_decode_image(const char *path, int *w, int *h);
void lh_free_image(unsigned char *pixels);

/* Rasterizes an SVG to RGBA with antialiasing.
 *
 * `scale` lets you ask for it at the final resolution (2x, for instance, when
 * the rasterizer works with supersampling): an SVG is vector art, so it is
 * better rasterized at the size it will be seen than scaled as pixels.
 * When `out_w`/`out_h` are 0 the natural size of the SVG document is used. */
unsigned char *lh_rasterize_svg(const char *path, float scale, int req_w, int req_h,
                                int *out_w, int *out_h);
/* The same, but from the SVG source held in memory. */
unsigned char *lh_rasterize_svg_data(const char *data, float scale, int req_w,
                                     int req_h, int *out_w, int *out_h);

/* ── Background jobs ───────────────────────────────────
 * A pool of worker threads for whatever takes longer than a frame. `start`
 * queues a job and returns its id; `ready` says how many finished; `take` hands
 * one over with its kind and its result text (`result_size` is the size of the
 * one waiting at the head, so the caller can size its buffer); `stop` joins the
 * pool.
 *
 * `LH_JOB_READ_FILE` is handled here and needs nothing from the application.
 * Any other kind calls `lumo_job_run(id, kind, payload)`, which the application
 * exports from Mojo, and the answer travels back through `lh_job_result`. */
#define LH_JOB_READ_FILE 1

int lh_job_start(int kind, const char *payload, int workers);
void lh_job_result(int id, const char *text);
int lh_job_ready(void);
int lh_job_result_size(void);
int lh_job_take(int *kind, char *out, int max);
void lh_job_stop(void);

/* ── Background image loader ───────────────────────────
 * Decoding happens on a worker thread so the frame loop never stalls on it.
 * `request` queues a path (an `.svg` is rasterized, anything else decoded),
 * `ready` says how many are waiting and `take` hands one over: the pixels are
 * the caller's to free with `lh_free_image` after uploading them to a texture.
 * `stop` drains the queue and joins the thread. */
void lh_loader_request(const char *path, float scale);
int lh_loader_ready(void);
unsigned char *lh_loader_take(char *path_out, int path_max, int *w, int *h,
                              int *is_svg);
void lh_loader_stop(void);

/* ── Subpixel antialiasing (LCD) ───────────────────────── */
/* Rasterizes text using the three subpixels of an LCD panel: every screen pixel
 * has a red, a green and a blue dot in a row, so measuring coverage separately
 * on each one buys three times the horizontal resolution. It is what ClearType
 * does.
 *
 * `font3x` has to be a font opened at three times the final size. The result is
 * RGBA with the color already multiplied by the coverage of each channel, ready
 * to be drawn with a (ONE, ONE_MINUS_SRC_COLOR) blend. */
unsigned char *lh_text_lcd(void *font3x, const char *text, int len, int r, int g,
                           int b, int *out_w, int *out_h);

#ifdef __cplusplus
}
#endif

#endif /* LUMO_HTML_H */
