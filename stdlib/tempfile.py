"""tempfile: temporary files and directories."""

import os
import shutil

TMP_MAX = 10000
template = "tmp"


def _chars():
    return "abcdefghijklmnopqrstuvwxyz0123456789_"


def _random_name():
    alphabet = _chars()
    out = []
    for b in os.urandom(8):
        out.append(alphabet[b % len(alphabet)])
    return "".join(out)


def gettempdir():
    """The directory for temporary files."""
    for var in ["TMPDIR", "TEMP", "TMP"]:
        d = os.getenv(var, "")
        if d != "" and os.path.isdir(d):
            return d
    if os.name == "nt":
        return "C:\\Windows\\Temp"
    return "/tmp"


def gettempprefix():
    return template


def mkdtemp(suffix="", prefix="tmp", dir=None):
    """Create a new directory with a unique name; returns its path."""
    base = gettempdir() if dir is None else dir
    for _ in range(TMP_MAX):
        p = os.path.join(base, prefix + _random_name() + suffix)
        # Readable and writable by its owner only, as CPython's.
        try:
            os.mkdir(p, 0o700)
        except FileExistsError:
            continue
        return os.path.abspath(p)
    raise FileExistsError("No usable temporary directory name found")


def mkstemp(suffix="", prefix="tmp", dir=None, text=False):
    """Create a new file with a unique name: (0, path) (no descriptor)."""
    base = gettempdir() if dir is None else dir
    for _ in range(TMP_MAX):
        p = os.path.join(base, prefix + _random_name() + suffix)
        # Made here and nowhere else (O_EXCL), its owner's only, as CPython's:
        # the open descriptor and the absolute path.
        try:
            fd = os.open(p, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            continue
        return (fd, os.path.abspath(p))
    raise FileExistsError("No usable temporary file name found")


def mktemp(suffix="", prefix="tmp", dir=None):
    base = gettempdir() if dir is None else dir
    return os.path.join(base, prefix + _random_name() + suffix)


class TemporaryDirectory:
    """A directory removed (with its contents) when the `with` ends."""

    def __init__(self, suffix="", prefix="tmp", dir=None, ignore_cleanup_errors=False):
        self.name = mkdtemp(suffix, prefix, dir)

    def __enter__(self):
        return self.name

    def __exit__(self, et, ev, tb):
        self.cleanup()
        return False

    def cleanup(self):
        if os.path.exists(self.name):
            shutil.rmtree(self.name)


class _TempFile:
    def __init__(self, mode, suffix, prefix, dir, delete):
        self.name = mkstemp(suffix, prefix, dir)[1]
        self._f = open(self.name, mode)
        self.delete = delete
        self.mode = mode

    def write(self, data):
        return self._f.write(data)

    def read(self, n=-1):
        return self._f.read(n)

    def readline(self):
        return self._f.readline()

    def seek(self, pos, whence=0):
        return self._f.seek(pos, whence)

    def tell(self):
        return self._f.tell()

    def flush(self):
        self._f.flush()

    def close(self):
        self._f.close()
        if self.delete and os.path.exists(self.name):
            os.remove(self.name)

    def __enter__(self):
        return self

    def __exit__(self, et, ev, tb):
        self.close()
        return False


class _TemporaryFileWrapper:
    """A file opened for temporary use, removed when closed (`delete`); what
    it does not have itself is the file's (`urllib.response.addbase`)."""

    def __init__(self, file, name, delete=True, delete_on_close=True):
        self.file = file
        self.name = name
        self.delete = delete
        self._delete_on_close = delete_on_close
        self._closed = False

    def __getattr__(self, name):
        return getattr(self.file, name)

    def __enter__(self):
        self.file.__enter__()
        return self

    def __exit__(self, exc, value, tb):
        result = self.file.__exit__(exc, value, tb)
        self._cleanup()
        return result

    def close(self):
        if not self._closed:
            self._closed = True
            self.file.close()
            self._cleanup()

    def _cleanup(self):
        if self.delete and self._delete_on_close and isinstance(self.name, str) and os.path.exists(self.name):
            os.remove(self.name)

    def __iter__(self):
        for line in self.file:
            yield line


def NamedTemporaryFile(mode="w+b", buffering=-1, encoding=None, newline=None, suffix="", prefix="tmp", dir=None, delete=True):
    """A temporary file with a name on disk, removed when closed."""
    return _TempFile(mode, suffix, prefix, dir, delete)


def TemporaryFile(mode="w+b", buffering=-1, encoding=None, newline=None, suffix="", prefix="tmp", dir=None):
    return _TempFile(mode, suffix, prefix, dir, True)
