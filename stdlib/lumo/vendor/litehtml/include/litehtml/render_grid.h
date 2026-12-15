#ifndef LITEHTML_RENDER_GRID_H
#define LITEHTML_RENDER_GRID_H

#include "render_block.h"
#include <string>
#include <vector>

namespace litehtml
{
    /**
     * CSS Grid — implementado para lumo.
     *
     * It covers the subset that gets used in practice:
     *
     *   display: grid | inline-grid
     *   grid-template-columns / grid-template-rows
     *       con px, %, em, rem, vw, vh, fr, auto, min-content, max-content,
     *       repeat(n, ...) y minmax(min, max)
     *   grid-auto-rows / grid-auto-columns
     *   gap / row-gap / column-gap
     *   grid-column / grid-row con `span N`
     *   align-items / justify-items: stretch | start | center | end
     *
     * Not covered: named areas, explicit line-number placement,
     * `grid-auto-flow: dense` ni subgrid.
     *
     * The track sizing algorithm follows the order of the specification: the
     * fixed size tracks are resolved first, then the `auto` ones according to
     * their content, and the space left over is shared among the `fr` tracks in
     * proportion to their factor.
     */
    class render_item_grid : public render_item_block
    {
      public:
        /// One track (column or row) of the grid.
        struct track
        {
            enum kind
            {
                k_length,   ///< px, em, vw..., already resolved to pixels
                k_percent,  ///< % of the container
                k_fr,       ///< fraction of the free space
                k_auto,     ///< whatever the content asks for
                k_min_content,
                k_max_content,
            };

            kind    min_kind = k_auto;
            float   min_value = 0;
            kind    max_kind = k_auto;
            float   max_value = 0;
            pixel_t size = 0_px; ///< the result of the sizing
        };

        /// One element placed on the grid.
        struct cell
        {
            std::shared_ptr<render_item> item;
            int row = 0;
            int col = 0;
            int row_span = 1;
            int col_span = 1;
        };

        explicit render_item_grid(std::shared_ptr<element> src_el) :
            render_item_block(std::move(src_el))
        {
        }

        std::shared_ptr<render_item> clone() override
        {
            return std::make_shared<render_item_grid>(src_el());
        }

        /// Without this, `render_item_block::init()` replaces the grid with a
        /// block context as soon as its children are blocks, and the grid
        /// layout never runs. Flex solves the same problem the same way.
        std::shared_ptr<render_item> init() override;

      protected:
        rendered_width _render_content(pixel_t x, pixel_t y, bool second_pass,
                                       const containing_block_context& self_size,
                                       formatting_context*             fmt_ctx) override;

      private:
        std::vector<track> parse_tracks(const std::string& value, pixel_t available) const;
        pixel_t            length_to_px(const std::string& tok, pixel_t available) const;
        pixel_t            gap_of(string_id prop, pixel_t available) const;
        void               size_tracks(std::vector<track>& tracks, pixel_t available, pixel_t gap) const;
    };
} // namespace litehtml

#endif // LITEHTML_RENDER_GRID_H
