"""Test of the SDL layer that needs no screen: constants, colour packing, the
round trip of a 32-bit float, UTF-8 byte lengths and building a synthetic
event. All of it must give the same result under python3 and under zy."""

import lumo.sdl as sdl


def main():
    print(sdl.INIT_VIDEO, sdl.EVENT_QUIT, sdl.EVENT_TEXT_INPUT,
          sdl.PIXELFORMAT_RGBA32, sdl.CURSOR_POINTER)
    print(sdl.pack_color(255, 128, 64, 32), sdl.pack_color(0, 0, 0, 255))

    # Round trip of a 32-bit float through the event's four bytes.
    vals = [0.0, 1.0, -1.0, 100.5, 3.25, -7.125, 1234.0, 0.5, 640.0, -0.25]
    for v in vals:
        b = bytearray(4)
        bits = sdl.f32_bits(v)
        i = 0
        while i < 4:
            b[i] = (bits >> (i * 8)) & 255
            i = i + 1
        print(v, bits, sdl.read_f32(b, 0))

    # A mouse event built byte by byte and read back.
    ev = sdl._new_event(sdl.EVENT_MOUSE_DOWN)
    ev[sdl.OFF_MOUSE_BUTTON] = 1
    ev[sdl.OFF_MOUSE_BUTTON + 1] = 1
    ev[sdl.OFF_MOUSE_BUTTON + 2] = 2
    sdl._write_u32(ev, sdl.OFF_MOUSE_X, sdl.f32_bits(12.5))
    sdl._write_u32(ev, sdl.OFF_MOUSE_Y, sdl.f32_bits(-4.75))
    sdl._write_u32(ev, sdl.OFF_WINDOW_ID, 7)
    print(sdl.ev_type(ev), sdl.read_u32(ev, sdl.OFF_WINDOW_ID),
          sdl.read_f32(ev, sdl.OFF_MOUSE_X), sdl.read_f32(ev, sdl.OFF_MOUSE_Y),
          sdl.read_u8(ev, sdl.OFF_MOUSE_CLICKS))

    ev2 = sdl._new_event(sdl.EVENT_TEXT_INPUT)
    sdl._write_u64(ev2, sdl.OFF_TEXT_PTR, 1311768467463790320)
    print(sdl.ev_type(ev2), sdl.read_ptr(ev2, sdl.OFF_TEXT_PTR))

    # UTF-8: length in bytes and back to characters.
    for s in ["hola", "héllo", "año→x", "日本語", ""]:
        b = sdl.cstr(s)
        n = sdl.byte_len(s)
        print(len(s), n, len(b), sdl.utf8_str(b, n))

    print(len(sdl.get_error()), sdl.read_cstring_at(0))


main()
