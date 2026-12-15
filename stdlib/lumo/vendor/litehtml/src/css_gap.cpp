#include "html.h"
#include "css_gap.h"
#include "html_tag.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <string>
#include <vector>

namespace litehtml
{

    namespace
    {
        /// Reads a property the parser stored as raw text.
        std::string gap_raw_prop(const element::ptr& el, string_id id)
        {
            auto tag = std::dynamic_pointer_cast<html_tag>(el);
            if(!tag)
            {
                return {};
            }
            static const std::string empty;
            return tag->get_property<std::string>(id, false, empty, 0);
        }

        std::vector<std::string> gap_split(const std::string& s)
        {
            std::vector<std::string> out;
            std::string              cur;
            for(char c : s)
            {
                if(c == ' ' || c == '\t' || c == '\n')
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

        pixel_t gap_length(const std::string& tok, pixel_t available, pixel_t font_size)
        {
            if(tok.empty())
            {
                return 0_px;
            }
            char*       end  = nullptr;
            float       v    = std::strtof(tok.c_str(), &end);
            std::string unit = end ? std::string(end) : std::string();
            std::transform(unit.begin(), unit.end(), unit.begin(),
                           [](unsigned char c) { return static_cast<char>(std::tolower(c)); });

            if(unit == "%")
            {
                return {static_cast<float>(available) * v / 100.f};
            }
            if(unit == "em" || unit == "rem")
            {
                return {v * static_cast<float>(font_size)};
            }
            // `normal` and anything unparsable mean no gap
            if(v == 0.f && !tok.empty() && (tok[0] < '0' || tok[0] > '9') && tok[0] != '.' && tok[0] != '-')
            {
                return 0_px;
            }
            return {v};
        }
    } // namespace

    pixel_t resolve_gap(const element::ptr& el, string_id prop, pixel_t available, pixel_t font_size)
    {
        std::string v = gap_raw_prop(el, prop);
        if(v.empty())
        {
            std::string shorthand = gap_raw_prop(el, _gap_);
            if(shorthand.empty())
            {
                return 0_px;
            }
            auto parts = gap_split(shorthand);
            if(parts.empty())
            {
                return 0_px;
            }
            if(prop == _column_gap_ && parts.size() >= 2)
            {
                return gap_length(parts[1], available, font_size);
            }
            return gap_length(parts[0], available, font_size);
        }
        return gap_length(v, available, font_size);
    }

} // namespace litehtml
