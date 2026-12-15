# Third-party notices

Zython is released under the [MIT License](LICENSE). The repository also carries
the components below, each under its own license, which stays with the files.
None of them is linked into a program you build unless you use the part of the
standard library that needs it (`lumo`, `math.plot`, or a module taken from
CPython).

| Component | Where | License |
|---|---|---|
| [litehtml](https://github.com/litehtml/litehtml) — HTML/CSS layout | `stdlib/lumo/vendor/litehtml` | BSD 3-Clause (`LICENSE` in that folder) |
| [gumbo-parser](https://github.com/google/gumbo-parser) — HTML5 parser, inside litehtml | `stdlib/lumo/vendor/litehtml/src/gumbo` | Apache License 2.0 (`LICENSE` in that folder) |
| [nanosvg](https://github.com/memononen/nanosvg) — SVG parser and rasteriser | `stdlib/lumo/vendor/nanosvg*.h` | zlib License (header of each file) |
| [stb_image](https://github.com/nothings/stb) — image loader | `stdlib/lumo/vendor/stb_image.h` | Public domain / MIT (end of the file) |
| DejaVu Sans font | `stdlib/math/fonts` | Bitstream Vera / DejaVu license (`LICENSE_DEJAVU`) |
| [CPython](https://github.com/python/cpython) 3.14 `Lib/` — pure-Python standard library modules (`configparser`, `html`, `ipaddress`, `stat`, ...) | `stdlib/cpython` | Python Software Foundation License Version 2 (`LICENSE` in that folder; changes listed in `CHANGES.md`) |

## Downloaded at run time, not included

- **Zig** ([ziglang.org](https://ziglang.org), MIT License): `zy` downloads the
  official release the first time it builds a program, verifies its SHA-256 and
  keeps it in `~/.zython/zig`. It is the compiler backend; it is not part of the
  Zython packages.

## Programs you build

A compiled program contains parts of Zython's runtime, which is MIT. Keep the
MIT notice with a program you distribute (a copy of this file's first
paragraph and `LICENSE` is enough). If it uses `lumo` or `math.plot`, add the
notices of the components above that it embeds. If it imports a module from
`stdlib/cpython`, add that folder's `LICENSE` (PSF License).
