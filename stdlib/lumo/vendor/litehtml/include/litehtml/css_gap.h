#ifndef LITEHTML_CSS_GAP_H
#define LITEHTML_CSS_GAP_H

#include "types.h"
#include "string_id.h"

namespace litehtml
{
    class element;

    /**
     * Resolves `gap`, `row-gap` and `column-gap` for a flex or grid container.
     *
     * The three properties are kept as raw text by the parser, so they are read
     * and converted here. `prop` is `_row_gap_` or `_column_gap_`; when that
     * longhand is absent the `gap` shorthand is used, whose first value is the
     * row gap and whose second (optional) value is the column gap.
     *
     * `available` is the size a percentage refers to, and `font_size` the one
     * `em` and `rem` refer to.
     */
    pixel_t resolve_gap(const std::shared_ptr<element>& el, string_id prop, pixel_t available, pixel_t font_size);
} // namespace litehtml

#endif // LITEHTML_CSS_GAP_H
