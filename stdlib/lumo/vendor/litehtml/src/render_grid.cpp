#include "html.h"
#include "types.h"
#include "render_grid.h"
#include "html_tag.h"
#include "css_gap.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>

namespace litehtml
{

    namespace
    {
        /// Reads a property the parser stored as raw text (the track lists).
        std::string raw_prop(const element::ptr& el, string_id id)
        {
            auto tag = std::dynamic_pointer_cast<html_tag>(el);
            if(!tag)
            {
                return {};
            }
            static const std::string empty_str;
            return tag->get_property<std::string>(id, false, empty_str, 0);
        }

        std::string lower_copy(std::string s)
        {
            std::transform(s.begin(), s.end(), s.begin(),
                           [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            return s;
        }

        /// Splits a list, respecting the parentheses of repeat() and minmax().
        std::vector<std::string> split_tokens(const std::string& s)
        {
            std::vector<std::string> out;
            std::string              cur;
            int                      depth = 0;
            for(char c : s)
            {
                if(c == '(')
                {
                    depth++;
                }
                if(c == ')')
                {
                    depth--;
                }
                if((c == ' ' || c == '\t' || c == '\n') && depth == 0)
                {
                    if(!cur.empty())
                    {
                        out.push_back(cur);
                        cur.clear();
                    }
                    continue;
                }
                cur += c;
            }
            if(!cur.empty())
            {
                out.push_back(cur);
            }
            return out;
        }

        /// Arguments of a `name(a, b)` function.
        std::vector<std::string> fn_args(const std::string& s)
        {
            std::vector<std::string> out;
            auto                     open_pos = s.find('(');
            if(open_pos == std::string::npos)
            {
                return out;
            }
            auto        close_pos = s.rfind(')');
            std::string inner = s.substr(open_pos + 1, close_pos - open_pos - 1);
            std::string cur;
            int         depth = 0;
            for(char c : inner)
            {
                if(c == '(')
                {
                    depth++;
                }
                if(c == ')')
                {
                    depth--;
                }
                if(c == ',' && depth == 0)
                {
                    out.push_back(trim(cur));
                    cur.clear();
                    continue;
                }
                cur += c;
            }
            out.push_back(trim(cur));
            return out;
        }
    } // namespace

    /// Converts a length token to pixels. Viewport relative units arrive
    /// already resolved by lumo's preprocessor, so px, % and em/rem against the
    /// element font size are enough here.
    pixel_t render_item_grid::length_to_px(const std::string& tok, pixel_t available) const
    {
        if(tok.empty())
        {
            return 0_px;
        }
        char* end = nullptr;
        float v = std::strtof(tok.c_str(), &end);
        std::string unit = lower_copy(end ? std::string(end) : std::string());

        if(unit == "%")
        {
            return {static_cast<float>(available) * v / 100.f};
        }
        if(unit == "em" || unit == "rem")
        {
            return {v * static_cast<float>(css().get_font_size())};
        }
        return {v};
    }

    /// Parses a track list, expanding `repeat()` and `minmax()`.
    std::vector<render_item_grid::track> render_item_grid::parse_tracks(const std::string& value,
                                                                       pixel_t            available) const
    {
        std::vector<track> out;
        if(value.empty())
        {
            return out;
        }

        for(const auto& raw : split_tokens(value))
        {
            std::string tok = lower_copy(trim(raw));
            if(tok.empty())
            {
                continue;
            }

            // repeat(n, <list>): expanded n times
            if(tok.rfind("repeat(", 0) == 0)
            {
                auto args = fn_args(tok);
                if(args.size() >= 2)
                {
                    int n = std::atoi(args[0].c_str());
                    // `auto-fit` and `auto-fill` need the available width: how
                    // many columns of the requested size fit
                    if(n <= 0)
                    {
                        const std::string& first_tok = args[1];
                        pixel_t     width_px = length_to_px(first_tok, available);
                        n = width_px > 0_px ? std::max(1, static_cast<int>(static_cast<float>(available) /
                                                                        static_cast<float>(width_px)))
                                         : 1;
                    }
                    std::string rest;
                    for(size_t i = 1; i < args.size(); i++)
                    {
                        rest += args[i] + " ";
                    }
                    for(int k = 0; k < n; k++)
                    {
                        for(auto& t : parse_tracks(rest, available))
                        {
                            out.push_back(t);
                        }
                    }
                }
                continue;
            }

            track t;
            // minmax(a, b)
            if(tok.rfind("minmax(", 0) == 0)
            {
                auto args = fn_args(tok);
                if(args.size() >= 2)
                {
                    auto uno = parse_tracks(args[0], available);
                    auto dos = parse_tracks(args[1], available);
                    if(!uno.empty() && !dos.empty())
                    {
                        t.min_kind = uno[0].max_kind;
                        t.min_value = uno[0].max_value;
                        t.max_kind = dos[0].max_kind;
                        t.max_value = dos[0].max_value;
                        out.push_back(t);
                    }
                }
                continue;
            }

            if(tok == "auto")
            {
                t.min_kind = t.max_kind = track::k_auto;
            } else if(tok == "min-content")
            {
                t.min_kind = t.max_kind = track::k_min_content;
            } else if(tok == "max-content")
            {
                t.min_kind = t.max_kind = track::k_max_content;
            } else if(tok.size() > 2 && tok.substr(tok.size() - 2) == "fr")
            {
                t.max_kind = track::k_fr;
                t.max_value = std::strtof(tok.c_str(), nullptr);
                t.min_kind = track::k_auto;
            } else if(tok.back() == '%')
            {
                t.max_kind = t.min_kind = track::k_percent;
                t.max_value = t.min_value = std::strtof(tok.c_str(), nullptr);
            } else
            {
                t.max_kind = t.min_kind = track::k_length;
                t.max_value = t.min_value = static_cast<float>(length_to_px(tok, available));
            }
            out.push_back(t);
        }
        return out;
    }

    pixel_t render_item_grid::gap_of(string_id prop, pixel_t available) const
    {
        return resolve_gap(src_el(), prop, available, css().get_font_size());
    }

    /// Shares out the space: the fixed tracks first, then the automatic ones,
    /// and what is left among the fractions. That is the order the
    /// specification dictates.
    void render_item_grid::size_tracks(std::vector<track>& tracks, pixel_t available, pixel_t gap) const
    {
        if(tracks.empty())
        {
            return;
        }
        pixel_t free_space = available - gap * pixel_t(static_cast<int>(tracks.size() - 1));
        float   suma_fr = 0;
        pixel_t usado = 0_px;

        for(auto& t : tracks)
        {
            switch(t.max_kind)
            {
            case track::k_length:
                t.size = pixel_t(t.max_value);
                usado += t.size;
                break;
            case track::k_percent:
                t.size = pixel_t(static_cast<float>(available) * t.max_value / 100.f);
                usado += t.size;
                break;
            case track::k_fr:
                suma_fr += t.max_value;
                t.size = 0_px;
                break;
            default: // auto, min-content, max-content: resolved later
                t.size = 0_px;
                break;
            }
        }

        // the `auto` tracks take an equal share of what is left, and when
        // there are `fr` tracks they keep only their minimum so they do not eat
        // the flexible space
        int autos = 0;
        for(auto& t : tracks)
        {
            if(t.max_kind == track::k_auto || t.max_kind == track::k_min_content ||
               t.max_kind == track::k_max_content)
            {
                autos++;
            }
        }
        if(autos > 0)
        {
            pixel_t rest = free_space - usado;
            if(rest < 0_px)
            {
                rest = 0_px;
            }
            pixel_t porcion = suma_fr > 0 ? 0_px : rest / pixel_t(autos);
            for(auto& t : tracks)
            {
                if(t.max_kind == track::k_auto || t.max_kind == track::k_min_content ||
                   t.max_kind == track::k_max_content)
                {
                    t.size = porcion;
                    usado += porcion;
                }
            }
        }

        if(suma_fr > 0)
        {
            pixel_t rest = free_space - usado;
            if(rest < 0_px)
            {
                rest = 0_px;
            }
            for(auto& t : tracks)
            {
                if(t.max_kind == track::k_fr)
                {
                    t.size = pixel_t(static_cast<float>(rest) * t.max_value / suma_fr);
                }
            }
        }

        // honor the minimum declared by minmax()
        for(auto& t : tracks)
        {
            if(t.min_kind == track::k_length && t.size < pixel_t(t.min_value))
            {
                t.size = pixel_t(t.min_value);
            } else if(t.min_kind == track::k_percent)
            {
                auto m = pixel_t(static_cast<float>(available) * t.min_value / 100.f);
                if(t.size < m)
                {
                    t.size = m;
                }
            }
        }
    }

    std::shared_ptr<render_item> render_item_grid::init()
    {
        decltype(m_children) new_children;
        decltype(m_children) inlines;

        // Loose inline children are wrapped in an anonymous box: in grid, as in
        // flex, every child is an item and stray text forms one of its own.
        auto convert_inlines = [&]() {
            if(inlines.empty())
            {
                return;
            }
            auto not_space =
                std::find_if(inlines.rbegin(), inlines.rend(),
                             [&](const std::shared_ptr<render_item>& el) { return !el->src_el()->is_space(); });
            if(not_space != inlines.rend())
            {
                inlines.erase(not_space.base(), inlines.end());
            }
            auto anon_el = std::make_shared<html_tag>(src_el());
            auto anon_ri = std::make_shared<render_item_block>(anon_el);
            for(const auto& inl : inlines)
            {
                anon_ri->add_child(inl);
            }
            anon_ri->parent(shared_from_this());
            new_children.push_back(anon_ri->init());
            inlines.clear();
        };

        for(const auto& el : m_children)
        {
            if(el->src_el()->css().get_display() == display_inline_text)
            {
                if(!inlines.empty() || !el->src_el()->is_white_space())
                {
                    inlines.push_back(el);
                }
                continue;
            }
            convert_inlines();
            if(el->src_el()->is_block_box())
            {
                el->parent(shared_from_this());
                new_children.push_back(el->init());
            } else
            {
                auto anon_el = std::make_shared<html_tag>(el->src_el());
                auto anon_ri = std::make_shared<render_item_block>(anon_el);
                anon_ri->add_child(el->init());
                anon_ri->parent(shared_from_this());
                new_children.push_back(anon_ri->init());
            }
        }
        convert_inlines();
        children() = new_children;

        return shared_from_this();
    }

    rendered_width render_item_grid::_render_content(pixel_t x, pixel_t y, bool /*second_pass*/,
                                                     const containing_block_context& self_size,
                                                     formatting_context*             fmt_ctx)
    {
        pixel_t width_px = self_size.render_width;
        pixel_t gap_col = gap_of(_column_gap_, width_px);
        pixel_t gap_row = gap_of(_row_gap_, width_px);

        auto cols = parse_tracks(raw_prop(src_el(), _grid_template_columns_), width_px);
        if(cols.empty())
        {
            // with no explicit template: a single column, like `grid-auto-flow: row`
            track t;
            t.max_kind = track::k_auto;
            cols.push_back(t);
        }
        size_tracks(cols, width_px, gap_col);

        // ── placement: in order, filling rows ────────────────
        std::vector<cell> cells;
        int               col = 0;
        int               row = 0;
        int               ncols = static_cast<int>(cols.size());

        for(const auto& hijo : m_children)
        {
            if(hijo->src_el()->is_inline() && hijo->src_el()->is_white_space())
            {
                continue;
            }
            if(hijo->src_el()->css().get_display() == display_none)
            {
                continue;
            }

            int span = 1;
            std::string gc = lower_copy(raw_prop(hijo->src_el(), _grid_column_));
            auto        sp = gc.find("span");
            if(sp != std::string::npos)
            {
                span = std::max(1, std::atoi(gc.c_str() + sp + 4));
            }
            span = std::min(span, ncols);

            if(col + span > ncols)
            {
                col = 0;
                row++;
            }

            cell c;
            c.item = hijo;
            c.row = row;
            c.col = col;
            c.col_span = span;
            cells.push_back(c);
            col += span;
            if(col >= ncols)
            {
                col = 0;
                row++;
            }
        }

        int nfilas = 0;
        for(const auto& c : cells)
        {
            nfilas = std::max(nfilas, c.row + c.row_span);
        }

        // ── height of each row ───────────────────────────────
        auto filas_tpl = parse_tracks(raw_prop(src_el(), _grid_template_rows_), self_size.height.value);
        std::string auto_rows = raw_prop(src_el(), _grid_auto_rows_);

        std::vector<pixel_t> alto_fila(static_cast<size_t>(std::max(0, nfilas)), 0_px);
        std::vector<bool>    fila_fija(static_cast<size_t>(std::max(0, nfilas)), false);
        for(int r = 0; r < nfilas; r++)
        {
            if(r < static_cast<int>(filas_tpl.size()) &&
               (filas_tpl[static_cast<size_t>(r)].max_kind == track::k_length ||
                filas_tpl[static_cast<size_t>(r)].max_kind == track::k_percent))
            {
                auto& t = filas_tpl[static_cast<size_t>(r)];
                alto_fila[static_cast<size_t>(r)] =
                    t.max_kind == track::k_length
                        ? pixel_t(t.max_value)
                        : pixel_t(static_cast<float>(self_size.height.value) * t.max_value / 100.f);
                fila_fija[static_cast<size_t>(r)] = true;
            } else if(!auto_rows.empty())
            {
                auto at = parse_tracks(auto_rows, width_px);
                if(!at.empty() && at[0].max_kind == track::k_length)
                {
                    alto_fila[static_cast<size_t>(r)] = pixel_t(at[0].max_value);
                    fila_fija[static_cast<size_t>(r)] = true;
                }
            }
        }

        // ── first pass: measure with the width of its column ─
        for(auto& c : cells)
        {
            pixel_t w = 0_px;
            for(int k = 0; k < c.col_span; k++)
            {
                w += cols[static_cast<size_t>(c.col + k)].size;
            }
            w += gap_col * pixel_t(c.col_span - 1);

            c.item->render(0_px, 0_px,
                           self_size.new_width_height(w - c.item->render_offset_width(),
                                                      alto_fila[static_cast<size_t>(c.row)],
                                                      containing_block_context::size_mode_exact_width),
                           fmt_ctx, false);
            if(!fila_fija[static_cast<size_t>(c.row)])
            {
                alto_fila[static_cast<size_t>(c.row)] =
                    std::max(alto_fila[static_cast<size_t>(c.row)], c.item->height());
            }
        }

        // ── second pass: place and stretch ───────────────────
        // `normal` is the default and in grid it behaves as `stretch`
        auto align = css().get_flex_align_items() & 0xFF;
        bool align_stretch = align == flex_align_items_stretch || align == flex_align_items_normal ||
                             align == flex_align_items_auto;
        auto justify = static_cast<int>(
            std::dynamic_pointer_cast<html_tag>(src_el())
                ? std::dynamic_pointer_cast<html_tag>(src_el())->get_property<int>(
                      _justify_items_, false, flex_align_items_stretch, 0)
                : flex_align_items_stretch);

        pixel_t y_actual = 0_px;
        std::vector<pixel_t> y_de_fila(static_cast<size_t>(std::max(0, nfilas)), 0_px);
        for(int r = 0; r < nfilas; r++)
        {
            y_de_fila[static_cast<size_t>(r)] = y_actual;
            y_actual += alto_fila[static_cast<size_t>(r)];
            if(r + 1 < nfilas)
            {
                y_actual += gap_row;
            }
        }

        for(auto& c : cells)
        {
            pixel_t xc = 0_px;
            for(int k = 0; k < c.col; k++)
            {
                xc += cols[static_cast<size_t>(k)].size + gap_col;
            }
            pixel_t w = 0_px;
            for(int k = 0; k < c.col_span; k++)
            {
                w += cols[static_cast<size_t>(c.col + k)].size;
            }
            w += gap_col * pixel_t(c.col_span - 1);
            pixel_t h = alto_fila[static_cast<size_t>(c.row)];

            // stretch to the row height where it applies
            bool justify_stretch = justify == flex_align_items_stretch ||
                                   justify == flex_align_items_normal ||
                                   justify == flex_align_items_auto;
            bool estirar_v = align_stretch && c.item->src_el()->css().get_height().is_predefined();
            bool estirar_h = justify_stretch && c.item->src_el()->css().get_width().is_predefined();

            pixel_t w_final = estirar_h ? w : std::min(w, c.item->width());
            c.item->render(0_px, 0_px,
                           self_size.new_width_height(
                               w_final - c.item->render_offset_width(),
                               estirar_v ? h - c.item->render_offset_height() : c.item->height(),
                               containing_block_context::size_mode_exact_width |
                                   (estirar_v ? containing_block_context::size_mode_exact_height : 0)),
                           fmt_ctx, false);

            pixel_t dx = 0_px;
            pixel_t dy = 0_px;
            if(!estirar_h)
            {
                if(justify == flex_align_items_center)
                {
                    dx = (w - c.item->width()) / 2_px;
                } else if(justify == flex_align_items_end || justify == flex_align_items_flex_end)
                {
                    dx = w - c.item->width();
                }
            }
            if(!estirar_v)
            {
                if(align == flex_align_items_center)
                {
                    dy = (h - c.item->height()) / 2_px;
                } else if(align == flex_align_items_end || align == flex_align_items_flex_end)
                {
                    dy = h - c.item->height();
                }
            }

            c.item->pos().x = xc + dx + c.item->content_offset_left();
            c.item->pos().y = y_de_fila[static_cast<size_t>(c.row)] + dy + c.item->content_offset_top();
        }

        m_pos.height = y_actual;

        // The final position of the container is set by the block that holds
        // it, as in flex: the children were placed in coordinates relative to
        // the content box and only here is everything translated.
        m_pos.move_to(x, y);
        m_pos.x += content_offset_left();
        m_pos.y += content_offset_top();

        return {width_px, width_px};
    }

} // namespace litehtml
