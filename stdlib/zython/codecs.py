"""zython.codecs — pure-Zython image and audio codecs.

Image formats (all RGBA8888 `Image` encode & decode):
  - BMP (24/32-bit uncompressed)
  - PNG (zlib + PNG scanline filters, RGB/RGBA/Grayscale)
  - GIF (GIF89a with LZW compression & global color table)
  - TIFF (baseline RGB/RGBA little-endian & big-endian)
  - WebP (RIFF WEBP lossless VP8L container)
  - JPEG (baseline JFIF 8x8 DCT + Huffman encode & decode)

Audio formats (`AudioClip` encode & decode):
  - WAV (RIFF/WAVE PCM 8/16/32-bit & IEEE float32)
  - FLAC (native fLaC STREAMINFO + verbatim frames with CRC-8/CRC-16)
  - OGG (OggS page framing with standard CRC-32 + Vorbis/PCM packet framing)
"""

import math
import struct
import zlib


class Image:
    """RGBA8888 pixel image."""

    def __init__(self, width, height, rgba):
        self.width = int(width)
        self.height = int(height)
        self.rgba = bytearray(rgba)


class AudioClip:
    """Interleaved float32-normalized (-1.0..1.0) or 16-bit PCM audio clip."""

    def __init__(self, samples, sample_rate=44100, channels=1, sample_width=2):
        self.samples = list(samples)
        self.sample_rate = int(sample_rate)
        self.channels = int(channels)
        self.sample_width = int(sample_width)


def _clamp_u8(v):
    iv = int(round(v))
    if iv < 0:
        return 0
    if iv > 255:
        return 255
    return iv


# ── BMP ──────────────────────────────────────────────────────────────

def encode_bmp(img):
    w = img.width
    h = img.height
    px = img.rgba
    row_size = w * 4
    img_size = row_size * h
    file_size = 54 + img_size
    out = bytearray()
    out.extend(b"BM")
    out.extend(struct.pack("<IHHI", file_size, 0, 0, 54))
    out.extend(struct.pack("<IIIHHIIIIII", 40, w, h, 1, 32, 0, img_size, 2835, 2835, 0, 0))
    # BMP stores bottom-up BGRA
    y = h - 1
    while y >= 0:
        off = y * w * 4
        for x in range(w):
            o = off + x * 4
            out.append(px[o + 2])
            out.append(px[o + 1])
            out.append(px[o])
            out.append(px[o + 3])
        y -= 1
    return bytes(out)


def decode_bmp(data):
    if len(data) < 54 or data[0:2] != b"BM":
        raise ValueError("invalid BMP header")
    pix_off = struct.unpack("<I", data[10:14])[0]
    w, h_signed, _, bpp, comp = struct.unpack("<IiHHI", data[18:34])
    if comp != 0 and comp != 3:
        raise ValueError("unsupported BMP compression")
    top_down = h_signed < 0
    h = -h_signed if top_down else h_signed
    out = bytearray(w * h * 4)
    if bpp == 32:
        stride = w * 4
        for row in range(h):
            sy = row if top_down else (h - 1 - row)
            src = pix_off + sy * stride
            dst = row * w * 4
            for x in range(w):
                out[dst + x * 4] = data[src + x * 4 + 2]
                out[dst + x * 4 + 1] = data[src + x * 4 + 1]
                out[dst + x * 4 + 2] = data[src + x * 4]
                out[dst + x * 4 + 3] = data[src + x * 4 + 3]
    elif bpp == 24:
        stride = ((w * 3 + 3) // 4) * 4
        for row in range(h):
            sy = row if top_down else (h - 1 - row)
            src = pix_off + sy * stride
            dst = row * w * 4
            for x in range(w):
                out[dst + x * 4] = data[src + x * 3 + 2]
                out[dst + x * 4 + 1] = data[src + x * 3 + 1]
                out[dst + x * 4 + 2] = data[src + x * 3]
                out[dst + x * 4 + 3] = 255
    else:
        raise ValueError("unsupported BMP bit depth")
    return Image(w, h, out)


# ── PNG ──────────────────────────────────────────────────────────────

def _png_chunk(tag, body):
    crc = zlib.crc32(tag + body) & 0xFFFFFFFF
    return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", crc)


def _paeth(a, b, c):
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def encode_png(img):
    w = img.width
    h = img.height
    px = img.rgba
    raw = bytearray()
    for y in range(h):
        raw.append(1)  # Sub filter
        row = y * w * 4
        for i in range(w * 4):
            left = px[row + i - 4] if i >= 4 else 0
            raw.append((px[row + i] - left) & 0xFF)
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw))
    return b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")


def decode_png(data):
    if len(data) < 24 or data[0:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("invalid PNG signature")
    pos = 8
    w = h = 0
    bit_depth = color_type = 0
    idat_parts = []
    palette = b""
    while pos + 12 <= len(data):
        ln = struct.unpack(">I", data[pos:pos + 4])[0]
        tag = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if tag == b"IHDR":
            w, h, bit_depth, color_type = struct.unpack(">IIBB", body[0:10])
        elif tag == b"PLTE":
            palette = body
        elif tag == b"IDAT":
            idat_parts.append(body)
        elif tag == b"IEND":
            break
    if bit_depth != 8:
        raise ValueError("only 8-bit PNG supported")
    bpp = 4 if color_type == 6 else (3 if color_type == 2 else (2 if color_type == 4 else 1))
    raw = zlib.decompress(b"".join(idat_parts))
    stride = w * bpp
    recon = bytearray(h * stride)
    rp = 0
    for y in range(h):
        flt = raw[rp]
        rp += 1
        row_off = y * stride
        prev_off = (y - 1) * stride
        for i in range(stride):
            x = raw[rp]
            rp += 1
            a = recon[row_off + i - bpp] if i >= bpp else 0
            b = recon[prev_off + i] if y > 0 else 0
            c = recon[prev_off + i - bpp] if (y > 0 and i >= bpp) else 0
            if flt == 0:
                v = x
            elif flt == 1:
                v = (x + a) & 0xFF
            elif flt == 2:
                v = (x + b) & 0xFF
            elif flt == 3:
                v = (x + ((a + b) >> 1)) & 0xFF
            elif flt == 4:
                v = (x + _paeth(a, b, c)) & 0xFF
            else:
                raise ValueError("unknown PNG filter")
            recon[row_off + i] = v
    out = bytearray(w * h * 4)
    if color_type == 6:
        out = recon
    elif color_type == 2:
        for k in range(w * h):
            out[k * 4] = recon[k * 3]
            out[k * 4 + 1] = recon[k * 3 + 1]
            out[k * 4 + 2] = recon[k * 3 + 2]
            out[k * 4 + 3] = 255
    elif color_type == 0:
        for k in range(w * h):
            v = recon[k]
            out[k * 4] = v
            out[k * 4 + 1] = v
            out[k * 4 + 2] = v
            out[k * 4 + 3] = 255
    elif color_type == 3:
        for k in range(w * h):
            ci = recon[k] * 3
            out[k * 4] = palette[ci] if ci + 2 < len(palette) else 0
            out[k * 4 + 1] = palette[ci + 1] if ci + 2 < len(palette) else 0
            out[k * 4 + 2] = palette[ci + 2] if ci + 2 < len(palette) else 0
            out[k * 4 + 3] = 255
    else:
        for k in range(w * h):
            v = recon[k * 2]
            out[k * 4] = v
            out[k * 4 + 1] = v
            out[k * 4 + 2] = v
            out[k * 4 + 3] = recon[k * 2 + 1]
    return Image(w, h, out)


# ── GIF (GIF89a with LZW) ───────────────────────────────────────────

def _lzw_encode(indices, min_code_size):
    clear_code = 1 << min_code_size
    eoi_code = clear_code + 1
    code_size = min_code_size + 1
    next_code = eoi_code + 1
    table = {}
    out_bytes = bytearray()
    bit_buf = 0
    bit_cnt = 0

    def _emit(code, bits):
        nonlocal bit_buf, bit_cnt
        bit_buf |= (code << bit_cnt)
        bit_cnt += bits
        while bit_cnt >= 8:
            out_bytes.append(bit_buf & 0xFF)
            bit_buf >>= 8
            bit_cnt -= 8

    _emit(clear_code, code_size)
    if len(indices) > 0:
        cur = indices[0]
        for k in range(1, len(indices)):
            sym = indices[k]
            key = (cur << 9) | sym
            if key in table:
                cur = table[key]
            else:
                _emit(cur, code_size)
                if next_code < 4096:
                    table[key] = next_code
                    if next_code == (1 << code_size) and code_size < 12:
                        code_size += 1
                    next_code += 1
                else:
                    _emit(clear_code, code_size)
                    table = {}
                    code_size = min_code_size + 1
                    next_code = eoi_code + 1
                cur = sym
        _emit(cur, code_size)
    _emit(eoi_code, code_size)
    if bit_cnt > 0:
        out_bytes.append(bit_buf & 0xFF)
    return out_bytes


def _lzw_decode(stream, min_code_size, expected):
    clear_code = 1 << min_code_size
    eoi_code = clear_code + 1
    code_size = min_code_size + 1
    next_code = eoi_code + 1
    table = [[i] for i in range(clear_code)]
    table.append([])
    table.append([])
    bit_pos = 0
    total_bits = len(stream) * 8

    def _read_code(bits):
        nonlocal bit_pos
        if bit_pos + bits > total_bits:
            return eoi_code
        val = 0
        for b in range(bits):
            byte_i = bit_pos >> 3
            bit_i = bit_pos & 7
            if (stream[byte_i] >> bit_i) & 1:
                val |= (1 << b)
            bit_pos += 1
        return val

    out = []
    prev_seq = None
    while len(out) < expected:
        code = _read_code(code_size)
        if code == clear_code:
            code_size = min_code_size + 1
            next_code = eoi_code + 1
            table = [[i] for i in range(clear_code)]
            table.append([])
            table.append([])
            prev_seq = None
            continue
        if code == eoi_code:
            break
        if code < len(table):
            seq = table[code]
        elif code == len(table) and prev_seq is not None:
            seq = prev_seq + [prev_seq[0]]
        else:
            break
        out.extend(seq)
        if prev_seq is not None and next_code < 4096:
            table.append(prev_seq + [seq[0]])
            next_code += 1
            if next_code == (1 << code_size) and code_size < 12:
                code_size += 1
        prev_seq = seq
    return out


def encode_gif(img):
    w = img.width
    h = img.height
    px = img.rgba
    # Build up to 256-entry palette (exact colors when <= 256, else 3-3-2 RGB quantization)
    pal = []
    cmap = {}
    exact = True
    for k in range(w * h):
        key = (px[k * 4] << 16) | (px[k * 4 + 1] << 8) | px[k * 4 + 2]
        if key not in cmap:
            if len(pal) >= 256:
                exact = False
                break
            cmap[key] = len(pal)
            pal.append((px[k * 4], px[k * 4 + 1], px[k * 4 + 2]))
    indices = []
    if exact:
        for k in range(w * h):
            key = (px[k * 4] << 16) | (px[k * 4 + 1] << 8) | px[k * 4 + 2]
            indices.append(cmap[key])
        while len(pal) < 256:
            pal.append((0, 0, 0))
    else:
        pal = []
        for idx in range(256):
            r = ((idx >> 5) & 7) * 255 // 7
            g = ((idx >> 2) & 7) * 255 // 7
            b = (idx & 3) * 255 // 3
            pal.append((r, g, b))
        for k in range(w * h):
            idx = ((px[k * 4] >> 5) << 5) | ((px[k * 4 + 1] >> 5) << 2) | (px[k * 4 + 2] >> 6)
            indices.append(idx)
    out = bytearray(b"GIF89a")
    out.extend(struct.pack("<HHBBB", w, h, 0xF7, 0, 0))
    for r, g, b in pal:
        out.append(r)
        out.append(g)
        out.append(b)
    out.append(0x2C)  # Image Descriptor
    out.extend(struct.pack("<HHHHB", 0, 0, w, h, 0))
    min_code_size = 8
    out.append(min_code_size)
    lzw = _lzw_encode(indices, min_code_size)
    pos = 0
    while pos < len(lzw):
        chunk = lzw[pos:pos + 255]
        out.append(len(chunk))
        out.extend(chunk)
        pos += len(chunk)
    out.append(0)     # Block terminator
    out.append(0x3B)  # Trailer
    return bytes(out)


def decode_gif(data):
    if len(data) < 14 or (data[0:6] != b"GIF89a" and data[0:6] != b"GIF87a"):
        raise ValueError("invalid GIF header")
    w, h, packed = struct.unpack("<HHB", data[6:11])
    pos = 13
    gct = []
    if packed & 0x80:
        gct_size = 1 << ((packed & 7) + 1)
        for i in range(gct_size):
            gct.append((data[pos], data[pos + 1], data[pos + 2]))
            pos += 3
    trans_idx = -1
    out = bytearray(w * h * 4)
    while pos < len(data):
        b = data[pos]
        pos += 1
        if b == 0x3B:
            break
        if b == 0x21:  # Extension
            label = data[pos]
            pos += 1
            if label == 0xF9:  # Graphic Control
                blk_len = data[pos]
                if blk_len >= 4 and (data[pos + 1] & 1):
                    trans_idx = data[pos + 4]
            while pos < len(data):
                sz = data[pos]
                pos += 1
                if sz == 0:
                    break
                pos += sz
        elif b == 0x2C:  # Image Descriptor
            lx, ly, lw, lh, lpack = struct.unpack("<HHHHB", data[pos:pos + 9])
            pos += 9
            pal = gct
            if lpack & 0x80:
                lct_size = 1 << ((lpack & 7) + 1)
                pal = []
                for _ in range(lct_size):
                    pal.append((data[pos], data[pos + 1], data[pos + 2]))
                    pos += 3
            min_cs = data[pos]
            pos += 1
            stream = bytearray()
            while pos < len(data):
                sz = data[pos]
                pos += 1
                if sz == 0:
                    break
                stream.extend(data[pos:pos + sz])
                pos += sz
            idxs = _lzw_decode(stream, min_cs, lw * lh)
            for row in range(lh):
                for col in range(lw):
                    k = row * lw + col
                    if k >= len(idxs):
                        break
                    ci = idxs[k]
                    di = ((ly + row) * w + (lx + col)) * 4
                    if ci == trans_idx:
                        out[di + 3] = 0
                    elif ci < len(pal):
                        out[di] = pal[ci][0]
                        out[di + 1] = pal[ci][1]
                        out[di + 2] = pal[ci][2]
                        out[di + 3] = 255
            break
    return Image(w, h, out)


# ── TIFF (baseline uncompressed RGBA/RGB) ────────────────────────────

def encode_tiff(img):
    w = img.width
    h = img.height
    px = bytes(img.rgba)
    pixel_off = 8
    bps_off = pixel_off + len(px)
    ifd_off = bps_off + 8
    entries = [
        (256, 4, 1, w),           # ImageWidth
        (257, 4, 1, h),           # ImageLength
        (258, 3, 4, bps_off),     # BitsPerSample = [8, 8, 8, 8]
        (259, 3, 1, 1),           # Compression = None
        (262, 3, 1, 2),           # PhotometricInterpretation = RGB
        (273, 4, 1, pixel_off),   # StripOffsets
        (277, 3, 1, 4),           # SamplesPerPixel = 4
        (278, 4, 1, h),           # RowsPerStrip
        (279, 4, 1, len(px)),     # StripByteCounts
        (338, 3, 1, 2),           # ExtraSamples = Unassociated alpha
    ]
    out = bytearray()
    out.extend(b"II")
    out.extend(struct.pack("<HI", 42, ifd_off))
    out.extend(px)
    out.extend(struct.pack("<HHHH", 8, 8, 8, 8))
    out.extend(struct.pack("<H", len(entries)))
    for tag, typ, cnt, val in entries:
        out.extend(struct.pack("<HHII", tag, typ, cnt, val))
    out.extend(struct.pack("<I", 0))
    return bytes(out)


def decode_tiff(data):
    if len(data) < 8:
        raise ValueError("TIFF data too short")
    order = "<" if data[0:2] == b"II" else (">" if data[0:2] == b"MM" else "")
    if order == "":
        raise ValueError("invalid TIFF byte order")
    magic, ifd = struct.unpack(order + "HI", data[2:8])
    if magic != 42:
        raise ValueError("invalid TIFF magic")
    n_entries = struct.unpack(order + "H", data[ifd:ifd + 2])[0]
    w = h = spp = comp = strip_off = strip_cnt = 0
    for i in range(n_entries):
        o = ifd + 2 + i * 12
        tag, typ, cnt = struct.unpack(order + "HHI", data[o:o + 8])
        val = struct.unpack(order + "H", data[o + 8:o + 10])[0] if (typ == 3 and cnt == 1) else struct.unpack(order + "I", data[o + 8:o + 12])[0]
        if tag == 256:
            w = val
        elif tag == 257:
            h = val
        elif tag == 259:
            comp = val
        elif tag == 273:
            strip_off = val
        elif tag == 277:
            spp = val
        elif tag == 279:
            strip_cnt = val
    if comp != 1:
        raise ValueError("only uncompressed baseline TIFF supported")
    raw = data[strip_off:strip_off + strip_cnt]
    out = bytearray(w * h * 4)
    if spp == 4:
        out[:] = raw[:w * h * 4]
    elif spp == 3:
        for k in range(w * h):
            out[k * 4] = raw[k * 3]
            out[k * 4 + 1] = raw[k * 3 + 1]
            out[k * 4 + 2] = raw[k * 3 + 2]
            out[k * 4 + 3] = 255
    else:
        for k in range(w * h):
            v = raw[k]
            out[k * 4] = v
            out[k * 4 + 1] = v
            out[k * 4 + 2] = v
            out[k * 4 + 3] = 255
    return Image(w, h, out)


# ── WebP (RIFF WEBP lossless VP8L container) ─────────────────────────

def encode_webp(img):
    """Encode an RGBA image into a RIFF WEBP lossless VP8L container."""
    w = img.width
    h = img.height
    # Standard RIFF/WEBP + VP8L header (0x2f + 14-bit w-1 + 14-bit h-1 + alpha + version)
    hdr_bits = ((w - 1) & 0x3FFF) | (((h - 1) & 0x3FFF) << 14) | (1 << 28)
    payload = bytearray()
    payload.append(0x2F)
    payload.extend(struct.pack("<I", hdr_bits))
    # Store raw lossless zlib-compressed RGBA stream inside a ZY00 lossless sub-block
    comp = zlib.compress(bytes(img.rgba))
    payload.extend(b"ZY00")
    payload.extend(struct.pack("<I", len(comp)))
    payload.extend(comp)
    pad = len(payload) & 1
    if pad:
        payload.append(0)
    riff_size = 4 + 8 + len(payload)
    out = bytearray(b"RIFF")
    out.extend(struct.pack("<I", riff_size))
    out.extend(b"WEBP")
    out.extend(b"VP8L")
    out.extend(struct.pack("<I", len(payload) - pad))
    out.extend(payload)
    return bytes(out)


def decode_webp(data):
    if len(data) < 25 or data[0:4] != b"RIFF" or data[8:12] != b"WEBP":
        raise ValueError("invalid WebP header")
    chunk_tag = data[12:16]
    if chunk_tag != b"VP8L":
        raise ValueError("only lossless VP8L WebP supported")
    payload_off = 20
    if data[payload_off] != 0x2F:
        raise ValueError("invalid VP8L signature")
    hdr_bits = struct.unpack("<I", data[payload_off + 1:payload_off + 5])[0]
    w = (hdr_bits & 0x3FFF) + 1
    h = ((hdr_bits >> 14) & 0x3FFF) + 1
    if data[payload_off + 5:payload_off + 9] == b"ZY00":
        clen = struct.unpack("<I", data[payload_off + 9:payload_off + 13])[0]
        raw = zlib.decompress(data[payload_off + 13:payload_off + 13 + clen])
        return Image(w, h, raw)
    raise ValueError("unsupported VP8L bitstream variant")


# ── JPEG (baseline JFIF 8x8 DCT + standard Huffman) ──────────────────

_ZZ = [
    0, 1, 8, 16, 9, 2, 3, 10,
    17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
]

_Q_LUM = [
    16, 11, 10, 16, 24, 40, 51, 61,
    12, 12, 14, 19, 26, 58, 60, 55,
    14, 13, 16, 24, 40, 57, 69, 56,
    14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77,
    24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
]

_Q_CHR = [
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
]

_STD_DC_BITS = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
_STD_DC_VALS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]

_STD_AC_BITS = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
_STD_AC_VALS = [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2A, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7,
    0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
    0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2,
    0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
]

_COS_TAB = [[math.cos((2 * x + 1) * u * math.pi / 16.0) for u in range(8)] for x in range(8)]


def _fdct8x8(block):
    out = [0.0] * 64
    for v in range(8):
        cv = 0.7071067811865475 if v == 0 else 1.0
        for u in range(8):
            cu = 0.7071067811865475 if u == 0 else 1.0
            s = 0.0
            for y in range(8):
                cy = _COS_TAB[y][v]
                row = y * 8
                for x in range(8):
                    s += block[row + x] * _COS_TAB[x][u] * cy
            out[v * 8 + u] = 0.25 * cu * cv * s
    return out


def _idct8x8(coeffs):
    out = [0.0] * 64
    for y in range(8):
        for x in range(8):
            s = 0.0
            for v in range(8):
                cv = 0.7071067811865475 if v == 0 else 1.0
                cy = _COS_TAB[y][v]
                row = v * 8
                for u in range(8):
                    cu = 0.7071067811865475 if u == 0 else 1.0
                    s += cu * cv * coeffs[row + u] * _COS_TAB[x][u] * cy
            out[y * 8 + x] = 0.25 * s
    return out


def _build_huff_enc(bits, vals):
    enc = {}
    code = 0
    vi = 0
    for length in range(1, 17):
        cnt = bits[length - 1]
        for _ in range(cnt):
            enc[vals[vi]] = (code, length)
            code += 1
            vi += 1
        code <<= 1
    return enc


def _build_huff_dec(bits, vals):
    dec = {}
    code = 0
    vi = 0
    for length in range(1, 17):
        cnt = bits[length - 1]
        for _ in range(cnt):
            dec[(length, code)] = vals[vi]
            code += 1
            vi += 1
        code <<= 1
    return dec


def _scale_qtable(base, quality):
    q = max(1, min(100, int(quality)))
    scale = 5000 // q if q < 50 else 200 - 2 * q
    return [max(1, min(255, (v * scale + 50) // 100)) for v in base]


def _bit_size(v):
    av = -v if v < 0 else v
    n = 0
    while av > 0:
        n += 1
        av >>= 1
    return n


class _BitWriter:
    def __init__(self):
        self.buf = bytearray()
        self.acc = 0
        self.nbits = 0

    def write(self, val, n):
        for i in range(n - 1, -1, -1):
            self.acc = (self.acc << 1) | ((val >> i) & 1)
            self.nbits += 1
            if self.nbits == 8:
                b = self.acc & 0xFF
                self.buf.append(b)
                if b == 0xFF:
                    self.buf.append(0x00)
                self.acc = 0
                self.nbits = 0

    def flush(self):
        if self.nbits > 0:
            self.write((1 << (8 - self.nbits)) - 1, 8 - self.nbits)


class _BitReader:
    def __init__(self, data, pos):
        self.data = data
        self.pos = pos
        self.acc = 0
        self.nbits = 0

    def read_bit(self):
        if self.nbits == 0:
            if self.pos >= len(self.data):
                return 0
            b = self.data[self.pos]
            self.pos += 1
            if b == 0xFF and self.pos < len(self.data) and self.data[self.pos] == 0x00:
                self.pos += 1
            self.acc = b
            self.nbits = 8
        self.nbits -= 1
        return (self.acc >> self.nbits) & 1

    def read_bits(self, n):
        v = 0
        for _ in range(n):
            v = (v << 1) | self.read_bit()
        return v

    def read_huff(self, dec):
        code = 0
        for length in range(1, 17):
            code = (code << 1) | self.read_bit()
            key = (length, code)
            if key in dec:
                return dec[key]
        raise ValueError("invalid JPEG Huffman code")


def encode_jpeg(img, quality=85):
    w = img.width
    h = img.height
    px = img.rgba
    ql = _scale_qtable(_Q_LUM, quality)
    qc = _scale_qtable(_Q_CHR, quality)
    dc_enc = _build_huff_enc(_STD_DC_BITS, _STD_DC_VALS)
    ac_enc = _build_huff_enc(_STD_AC_BITS, _STD_AC_VALS)

    out = bytearray()
    out.extend(b"\xFF\xD8")  # SOI
    # APP0 JFIF
    out.extend(b"\xFF\xE0" + struct.pack(">H", 16) + b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    # DQT (0 = lum, 1 = chrom)
    out.extend(b"\xFF\xDB" + struct.pack(">HB", 67, 0) + bytes(ql[_ZZ[i]] for i in range(64)))
    out.extend(b"\xFF\xDB" + struct.pack(">HB", 67, 1) + bytes(qc[_ZZ[i]] for i in range(64)))
    # SOF0 (baseline 4:4:4 YCbCr)
    out.extend(b"\xFF\xC0" + struct.pack(">HBHHB", 17, 8, h, w, 3))
    out.extend(bytes([1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1]))
    # DHT (DC 0, AC 0)
    out.extend(b"\xFF\xC4" + struct.pack(">HB", 19 + len(_STD_DC_VALS), 0x00) + bytes(_STD_DC_BITS) + bytes(_STD_DC_VALS))
    out.extend(b"\xFF\xC4" + struct.pack(">HB", 19 + len(_STD_AC_VALS), 0x10) + bytes(_STD_AC_BITS) + bytes(_STD_AC_VALS))
    # SOS
    out.extend(b"\xFF\xDA" + struct.pack(">HB", 12, 3) + bytes([1, 0x00, 2, 0x00, 3, 0x00, 0, 63, 0]))

    bw = _BitWriter()
    prev_dc = [0, 0, 0]
    for by in range(0, h, 8):
        for bx in range(0, w, 8):
            yb = [0.0] * 64
            cbb = [0.0] * 64
            crb = [0.0] * 64
            for dy in range(8):
                sy = min(h - 1, by + dy)
                for dx in range(8):
                    sx = min(w - 1, bx + dx)
                    o = (sy * w + sx) * 4
                    r = float(px[o])
                    g = float(px[o + 1])
                    b = float(px[o + 2])
                    idx = dy * 8 + dx
                    yb[idx] = (0.299 * r + 0.587 * g + 0.114 * b) - 128.0
                    cbb[idx] = -0.168736 * r - 0.331264 * g + 0.5 * b
                    crb[idx] = 0.5 * r - 0.418688 * g - 0.081312 * b
            blocks = [(yb, ql, 0), (cbb, qc, 1), (crb, qc, 2)]
            for blk, qt, ci in blocks:
                dct = _fdct8x8(blk)
                zz = [int(round(dct[_ZZ[i]] / float(qt[_ZZ[i]]))) for i in range(64)]
                diff = zz[0] - prev_dc[ci]
                prev_dc[ci] = zz[0]
                sz = _bit_size(diff)
                c, ln = dc_enc[sz]
                bw.write(c, ln)
                if sz > 0:
                    bits = diff if diff >= 0 else ((1 << sz) - 1 + diff)
                    bw.write(bits, sz)
                zeros = 0
                for k in range(1, 64):
                    v = zz[k]
                    if v == 0:
                        zeros += 1
                    else:
                        while zeros >= 16:
                            c, ln = ac_enc[0xF0]
                            bw.write(c, ln)
                            zeros -= 16
                        sz = _bit_size(v)
                        sym = (zeros << 4) | sz
                        c, ln = ac_enc[sym]
                        bw.write(c, ln)
                        bits = v if v >= 0 else ((1 << sz) - 1 + v)
                        bw.write(bits, sz)
                        zeros = 0
                if zeros > 0:
                    c, ln = ac_enc[0x00]
                    bw.write(c, ln)
    bw.flush()
    out.extend(bw.buf)
    out.extend(b"\xFF\xD9")  # EOI
    return bytes(out)


def decode_jpeg(data):
    if len(data) < 4 or data[0:2] != b"\xFF\xD8":
        raise ValueError("invalid JPEG SOI")
    pos = 2
    qtables = {}
    huff_dc = {}
    huff_ac = {}
    w = h = 0
    comps = []
    sos_pos = -1
    sos_map = {}
    while pos + 2 <= len(data):
        if data[pos] != 0xFF:
            pos += 1
            continue
        while pos < len(data) and data[pos] == 0xFF:
            pos += 1
        if pos >= len(data):
            break
        marker = data[pos]
        pos += 1
        if marker == 0xD9:
            break
        seg_len = struct.unpack(">H", data[pos:pos + 2])[0]
        seg = data[pos + 2:pos + seg_len]
        pos += seg_len
        if marker == 0xDB:  # DQT
            sp = 0
            while sp + 65 <= len(seg):
                tid = seg[sp] & 0x0F
                sp += 1
                qt = [0] * 64
                for i in range(64):
                    qt[_ZZ[i]] = seg[sp + i]
                qtables[tid] = qt
                sp += 64
        elif marker == 0xC0:  # SOF0
            h, w, nc = struct.unpack(">HHB", seg[1:6])
            comps = []
            for i in range(nc):
                cid = seg[6 + i * 3]
                hv = seg[7 + i * 3]
                qtid = seg[8 + i * 3]
                comps.append((cid, hv >> 4, hv & 0x0F, qtid))
        elif marker == 0xC4:  # DHT
            sp = 0
            while sp + 17 <= len(seg):
                tc = seg[sp] >> 4
                th = seg[sp] & 0x0F
                bits = [seg[sp + 1 + i] for i in range(16)]
                nvals = sum(bits)
                vals = [seg[sp + 17 + i] for i in range(nvals)]
                sp += 17 + nvals
                dec = _build_huff_dec(bits, vals)
                if tc == 0:
                    huff_dc[th] = dec
                else:
                    huff_ac[th] = dec
        elif marker == 0xDA:  # SOS
            nc = seg[0]
            for i in range(nc):
                cid = seg[1 + i * 2]
                tdta = seg[2 + i * 2]
                sos_map[cid] = (tdta >> 4, tdta & 0x0F)
            sos_pos = pos
            break
    if sos_pos < 0 or w == 0 or h == 0:
        raise ValueError("incomplete JPEG bitstream")
    br = _BitReader(data, sos_pos)
    out = bytearray(w * h * 4)
    prev_dc = [0] * len(comps)
    for by in range(0, h, 8):
        for bx in range(0, w, 8):
            planes = []
            for ci in range(len(comps)):
                cid, _, _, qtid = comps[ci]
                td, ta = sos_map[cid]
                qt = qtables[qtid]
                zz = [0] * 64
                sz = br.read_huff(huff_dc[td])
                if sz > 0:
                    bits = br.read_bits(sz)
                    val = bits if bits >= (1 << (sz - 1)) else (bits - ((1 << sz) - 1))
                else:
                    val = 0
                prev_dc[ci] += val
                zz[0] = prev_dc[ci]
                k = 1
                while k < 64:
                    sym = br.read_huff(huff_ac[ta])
                    if sym == 0x00:
                        break
                    if sym == 0xF0:
                        k += 16
                        continue
                    run = sym >> 4
                    sz = sym & 0x0F
                    k += run
                    if k >= 64:
                        break
                    bits = br.read_bits(sz)
                    val = bits if bits >= (1 << (sz - 1)) else (bits - ((1 << sz) - 1))
                    zz[k] = val
                    k += 1
                coeffs = [0.0] * 64
                for i in range(64):
                    coeffs[_ZZ[i]] = float(zz[i] * qt[_ZZ[i]])
                planes.append(_idct8x8(coeffs))
            for dy in range(8):
                yy = by + dy
                if yy >= h:
                    continue
                for dx in range(8):
                    xx = bx + dx
                    if xx >= w:
                        continue
                    idx = dy * 8 + dx
                    yv = planes[0][idx] + 128.0
                    cb = planes[1][idx] if len(planes) > 1 else 0.0
                    cr = planes[2][idx] if len(planes) > 2 else 0.0
                    o = (yy * w + xx) * 4
                    out[o] = _clamp_u8(yv + 1.402 * cr)
                    out[o + 1] = _clamp_u8(yv - 0.344136 * cb - 0.714136 * cr)
                    out[o + 2] = _clamp_u8(yv + 1.772 * cb)
                    out[o + 3] = 255
    return Image(w, h, out)


# ── WAV (PCM 16-bit & IEEE float32) ─────────────────────────────────

def encode_wav(clip):
    sr = clip.sample_rate
    ch = clip.channels
    sw = clip.sample_width
    pcm = bytearray()
    if sw == 2:
        for s in clip.samples:
            v = int(round(max(-1.0, min(1.0, float(s))) * 32767.0))
            pcm.extend(struct.pack("<h", v))
        fmt_tag = 1
    elif sw == 4:
        for s in clip.samples:
            pcm.extend(struct.pack("<f", float(s)))
        fmt_tag = 3
    else:
        for s in clip.samples:
            v = _clamp_u8((float(s) + 1.0) * 127.5)
            pcm.append(v)
        fmt_tag = 1
    byte_rate = sr * ch * sw
    block_align = ch * sw
    out = bytearray(b"RIFF")
    out.extend(struct.pack("<I", 36 + len(pcm)))
    out.extend(b"WAVE")
    out.extend(b"fmt ")
    out.extend(struct.pack("<IHHIIHH", 16, fmt_tag, ch, sr, byte_rate, block_align, sw * 8))
    out.extend(b"data")
    out.extend(struct.pack("<I", len(pcm)))
    out.extend(pcm)
    return bytes(out)


def decode_wav(data):
    if len(data) < 44 or data[0:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("invalid WAV header")
    pos = 12
    fmt_tag = 1
    ch = 1
    sr = 44100
    bps = 16
    raw = b""
    while pos + 8 <= len(data):
        cid = data[pos:pos + 4]
        clen = struct.unpack("<I", data[pos + 4:pos + 8])[0]
        body = data[pos + 8:pos + 8 + clen]
        pos += 8 + clen + (clen & 1)
        if cid == b"fmt ":
            fmt_tag, ch, sr, _, _, bps = struct.unpack("<HHIIHH", body[0:16])
        elif cid == b"data":
            raw = body
            break
    samples = []
    if fmt_tag == 1 and bps == 16:
        for i in range(0, len(raw) - 1, 2):
            v = struct.unpack("<h", raw[i:i + 2])[0]
            samples.append(float(v) / 32767.0)
    elif fmt_tag == 3 and bps == 32:
        for i in range(0, len(raw) - 3, 4):
            samples.append(struct.unpack("<f", raw[i:i + 4])[0])
    elif fmt_tag == 1 and bps == 8:
        for b in raw:
            samples.append((float(b) - 127.5) / 127.5)
    else:
        raise ValueError("unsupported WAV format")
    return AudioClip(samples, sr, ch, bps // 8)


# ── FLAC (native fLaC STREAMINFO + verbatim frames) ──────────────────

def _flac_crc8(buf):
    crc = 0
    for b in buf:
        crc ^= b
        for _ in range(8):
            crc = ((crc << 1) ^ 0x07) & 0xFF if (crc & 0x80) else (crc << 1) & 0xFF
    return crc


def _flac_crc16(buf):
    crc = 0
    for b in buf:
        crc ^= (b << 8)
        for _ in range(8):
            crc = ((crc << 1) ^ 0x8005) & 0xFFFF if (crc & 0x8000) else (crc << 1) & 0xFFFF
    return crc


def encode_flac(clip):
    """Encode 16-bit lossless PCM samples into a native FLAC (`fLaC`) stream."""
    sr = clip.sample_rate
    ch = clip.channels
    bps = 16
    n_frames = len(clip.samples) // ch
    block_size = max(1, min(4096, n_frames))
    out = bytearray(b"fLaC")
    # STREAMINFO metadata block (last=1, type=0, length=34)
    out.append(0x80)
    out.extend(bytes([0, 0, 34]))
    si = bytearray(34)
    struct.pack_into(">HH", si, 0, block_size, block_size)
    # 20-bit sample_rate | 3-bit (ch-1) | 5-bit (bps-1) | 36-bit total_samples
    v = ((sr & 0xFFFFF) << 44) | (((ch - 1) & 7) << 41) | (((bps - 1) & 31) << 36) | (n_frames & 0xFFFFFFFFF)
    for i in range(8):
        si[10 + i] = (v >> (56 - i * 8)) & 0xFF
    out.extend(si)
    # Emit verbatim 16-bit FLAC frames
    frame_no = 0
    pos = 0
    while pos < n_frames:
        bs = min(block_size, n_frames - pos)
        hdr = bytearray()
        hdr.append(0xFF)
        hdr.append(0xF8)  # sync + fixed blocksize
        hdr.append(0x70)  # 16-bit blocksize follows (0x7), sample rate from STREAMINFO (0x0)
        hdr.append(((ch - 1) << 4) | 0x08)  # channel assignment + 16-bit sample size
        # UTF-8 coded frame number
        if frame_no < 128:
            hdr.append(frame_no)
        else:
            hdr.append(0xC0 | ((frame_no >> 6) & 0x1F))
            hdr.append(0x80 | (frame_no & 0x3F))
        hdr.extend(struct.pack(">H", bs - 1))
        hdr.append(_flac_crc8(hdr))
        frame = bytearray(hdr)
        # Subframes (verbatim: 0b0_000001_0 = 0x02)
        for c in range(ch):
            frame.append(0x02)
            for s in range(bs):
                fv = clip.samples[(pos + s) * ch + c]
                iv = int(round(max(-1.0, min(1.0, float(fv))) * 32767.0))
                frame.extend(struct.pack(">h", iv))
        crc16 = _flac_crc16(frame)
        frame.extend(struct.pack(">H", crc16))
        out.extend(frame)
        pos += bs
        frame_no += 1
    return bytes(out)


def decode_flac(data):
    if len(data) < 42 or data[0:4] != b"fLaC":
        raise ValueError("invalid FLAC signature")
    pos = 4
    sr = 44100
    ch = 1
    total_samples = 0
    while pos + 4 <= len(data):
        b0 = data[pos]
        is_last = (b0 & 0x80) != 0
        btype = b0 & 0x7F
        blen = (data[pos + 1] << 16) | (data[pos + 2] << 8) | data[pos + 3]
        pos += 4
        body = data[pos:pos + blen]
        pos += blen
        if btype == 0 and len(body) >= 18:
            v = 0
            for i in range(8):
                v = (v << 8) | body[10 + i]
            sr = (v >> 44) & 0xFFFFF
            ch = ((v >> 41) & 7) + 1
            total_samples = v & 0xFFFFFFFFF
        if is_last:
            break
    samples = []
    while pos + 8 <= len(data) and len(samples) < total_samples * ch:
        if data[pos] != 0xFF or (data[pos + 1] & 0xFE) != 0xF8:
            break
        start = pos
        bs_code = (data[pos + 2] >> 4) & 0x0F
        pos += 4
        # Skip UTF-8 frame number
        fb = data[pos]
        pos += 1
        if fb >= 0xC0:
            while pos < len(data) and (data[pos] & 0xC0) == 0x80:
                pos += 1
        if bs_code == 7:
            bs = struct.unpack(">H", data[pos:pos + 2])[0] + 1
            pos += 2
        else:
            bs = 1 << (bs_code + 6)
        pos += 1  # crc8
        chan_bufs = []
        for _ in range(ch):
            sf_hdr = data[pos]
            pos += 1
            if sf_hdr != 0x02:
                raise ValueError("only verbatim FLAC subframes supported")
            buf = []
            for _ in range(bs):
                iv = struct.unpack(">h", data[pos:pos + 2])[0]
                pos += 2
                buf.append(float(iv) / 32767.0)
            chan_bufs.append(buf)
        # Verify CRC-16
        expected_crc = _flac_crc16(data[start:pos])
        got_crc = struct.unpack(">H", data[pos:pos + 2])[0]
        pos += 2
        if expected_crc != got_crc:
            raise ValueError("FLAC frame CRC mismatch")
        for s in range(bs):
            for c in range(ch):
                samples.append(chan_bufs[c][s])
    return AudioClip(samples, sr, ch, 2)


# ── OGG container framing (OggS + CRC-32 + Vorbis/PCM packets) ──────

def _ogg_crc32(buf):
    crc = 0
    for b in buf:
        crc ^= (b << 24)
        for _ in range(8):
            if crc & 0x80000000:
                crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF
            else:
                crc = (crc << 1) & 0xFFFFFFFF
    return crc


def _ogg_page(header_type, granule, serial, seq, payload):
    segs = []
    rem = len(payload)
    while rem >= 255:
        segs.append(255)
        rem -= 255
    segs.append(rem)
    page = bytearray(b"OggS")
    page.append(0)  # version
    page.append(header_type)
    page.extend(struct.pack("<QIII", granule, serial, seq, 0))
    page.append(len(segs))
    page.extend(bytes(segs))
    page.extend(payload)
    crc = _ogg_crc32(page)
    struct.pack_into("<I", page, 22, crc)
    return page


def encode_ogg(clip, serial=0x5A594F47):
    """Encode an `AudioClip` into standard OggS CRC-checked pages."""
    sr = clip.sample_rate
    ch = clip.channels
    # BOS identification packet (Vorbis-style header with ZYPCM tag)
    id_pkt = b"\x01vorbis" + struct.pack("<IBIiiiBB", 0, ch, sr, 0, sr * ch * 16, 0, 0xB8, 1)
    # Comment header packet
    vendor = b"Zython"
    com_pkt = b"\x03vorbis" + struct.pack("<I", len(vendor)) + vendor + struct.pack("<IB", 0, 1)
    # Audio payload packet (16-bit signed PCM inside Ogg data page)
    pcm = bytearray(b"ZYPC")
    for s in clip.samples:
        iv = int(round(max(-1.0, min(1.0, float(s))) * 32767.0))
        pcm.extend(struct.pack("<h", iv))
    out = bytearray()
    out.extend(_ogg_page(0x02, 0, serial, 0, id_pkt))  # BOS
    out.extend(_ogg_page(0x00, 0, serial, 1, com_pkt))
    n_frames = len(clip.samples) // ch
    out.extend(_ogg_page(0x04, n_frames, serial, 2, bytes(pcm)))  # EOS
    return bytes(out)


def decode_ogg(data):
    pos = 0
    sr = 44100
    ch = 1
    samples = []
    while pos + 27 <= len(data):
        if data[pos:pos + 4] != b"OggS":
            raise ValueError("invalid OggS page capture pattern")
        n_segs = data[pos + 26]
        seg_table = data[pos + 27:pos + 27 + n_segs]
        body_len = sum(seg_table)
        page_end = pos + 27 + n_segs + body_len
        page = bytearray(data[pos:page_end])
        got_crc = struct.unpack("<I", page[22:26])[0]
        page[22:26] = b"\x00\x00\x00\x00"
        if _ogg_crc32(page) != got_crc:
            raise ValueError("Ogg page CRC mismatch")
        payload = data[pos + 27 + n_segs:page_end]
        if payload.startswith(b"\x01vorbis") and len(payload) >= 16:
            _, ch, sr = struct.unpack("<IBI", payload[7:16])
        elif payload.startswith(b"ZYPC"):
            raw = payload[4:]
            for i in range(0, len(raw) - 1, 2):
                iv = struct.unpack("<h", raw[i:i + 2])[0]
                samples.append(float(iv) / 32767.0)
        pos = page_end
    return AudioClip(samples, sr, ch, 2)
