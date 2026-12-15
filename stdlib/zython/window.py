"""zython.window — native windowing, input events, clipboard, and GPU surface handles.

Provides cross-platform window management backed by Zython's native `_zywindow`
runtime (dynamic X11/Wayland on Linux, Win32 on Windows, Cocoa on macOS) with
automatic headless software fallback for CI and automated tests.
"""

import _zywindow


class Event:
    """Window input or lifecycle event."""

    def __init__(self, kind, a=0, b=0, text=""):
        self.kind = kind
        self.a = int(a)
        self.b = int(b)
        self.text = text
        # Convenient aliases for mouse/resize/key/touch/gamepad events
        self.x = self.a
        self.y = self.b
        self.key = self.a
        self.width = self.a
        self.height = self.b
        self.button = self.a
        self.axis = self.a
        self.value = self.b


class GpuSurfaceInfo:
    """Native handles for Vulkan/OpenGL/Metal surface creation via `zy bindgen`."""

    def __init__(self, backend, display_handle, window_handle):
        self.backend = backend
        self.display_handle = int(display_handle)
        self.window_handle = int(window_handle)

    def api_hint(self):
        if self.backend == "x11":
            return "vulkan_xlib"
        if self.backend == "wayland":
            return "vulkan_wayland"
        if self.backend == "win32":
            return "vulkan_win32"
        if self.backend == "macos":
            return "metal"
        return "software"


def has_display():
    """Return True if a desktop display server is available."""
    return _zywindow.has_display()


def get_clipboard():
    """Read current text from the system or virtual clipboard."""
    return _zywindow.clipboard_get()


def set_clipboard(text):
    """Write text to the system or virtual clipboard."""
    _zywindow.clipboard_set(str(text))


class Window:
    """Native or headless desktop window with RGBA framebuffer and input queue."""

    def __init__(self, width=640, height=480, title="Zython", headless=False):
        self.width = max(1, int(width))
        self.height = max(1, int(height))
        self.title = str(title)
        self._id = _zywindow.create(self.width, self.height, self.title, 1 if headless else 0)
        self.backend = _zywindow.backend(self._id)
        self.open = self._id >= 0

    def set_title(self, title):
        self.title = str(title)
        if self._id >= 0:
            _zywindow.set_title(self._id, self.title)

    def present(self, rgba, width=0, height=0):
        """Present an RGBA8888 `bytes`, `bytearray`, or `zython.gfx2d.Surface`."""
        w = self.width if width <= 0 else int(width)
        h = self.height if height <= 0 else int(height)
        buf = rgba.pixels if hasattr(rgba, "pixels") else rgba
        if hasattr(rgba, "width") and width <= 0:
            w = rgba.width
        if hasattr(rgba, "height") and height <= 0:
            h = rgba.height
        self.width = w
        self.height = h
        if self._id >= 0:
            _zywindow.present(self._id, w, h, buf)

    def read_rgba(self):
        """Return a copy of the last presented RGBA framebuffer."""
        if self._id < 0:
            return bytearray(0)
        return bytearray(_zywindow.read_rgba(self._id))

    def gpu_surface(self):
        """Return native display/window handles for Vulkan/OpenGL/Metal surface creation."""
        if self._id < 0:
            return GpuSurfaceInfo("none", 0, 0)
        dpy, win = _zywindow.surface_handles(self._id)
        return GpuSurfaceInfo(self.backend, dpy, win)

    def push_event(self, kind, a=0, b=0, text=""):
        """Inject a synthetic input or lifecycle event (useful for tests/automation)."""
        if self._id >= 0:
            _zywindow.push_event(self._id, str(kind), int(a), int(b), str(text))

    def poll_events(self):
        """Drain and return all pending `Event` objects."""
        out = []
        if self._id < 0:
            return out
        n = _zywindow.poll_count(self._id)
        for _ in range(n):
            raw = _zywindow.pop_event(self._id)
            if raw == "":
                break
            parts = raw.split("\t")
            kind = parts[0]
            a = int(parts[1]) if len(parts) > 1 and parts[1] != "" else 0
            b = int(parts[2]) if len(parts) > 2 and parts[2] != "" else 0
            text = parts[3] if len(parts) > 3 else ""
            if kind == "close":
                self.open = False
            elif kind == "resize" and a > 0 and b > 0:
                self.width = a
                self.height = b
            out.append(Event(kind, a, b, text))
        return out

    def close(self):
        if self._id >= 0:
            _zywindow.close(self._id)
            self._id = -1
        self.open = False

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        self.close()
        return False
