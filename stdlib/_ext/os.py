"""Parts of `os` written in Python (the rest is native)."""
import abc
import os
import posix


class PathLike(abc.ABC):
    """An object that has a file system path (`__fspath__`)."""

    @abc.abstractmethod
    def __fspath__(self):
        raise NotImplementedError


def fspath(path):
    """The file system path of `path`: a str or bytes as it is, else what
    its `__fspath__` gives."""
    if isinstance(path, (str, bytes)):
        return path
    if hasattr(path, "__fspath__"):
        p = path.__fspath__()
        if isinstance(p, (str, bytes)):
            return p
        raise TypeError("expected " + type(path).__name__ + ".__fspath__() to return str or bytes, not " + type(p).__name__)
    raise TypeError("expected str, bytes or os.PathLike object, not " + type(path).__name__)


def walk(top, topdown=True, onerror=None, followlinks=False):
    """(dirpath, dirnames, filenames) for each directory under `top`, as
    CPython's: lazily, so a caller that edits `dirnames` in place (topdown)
    prunes what is walked."""
    stack = [fspath(top)]
    islink, join, isdir = os.path.islink, os.path.join, os.path.isdir
    while stack:
        top = stack.pop()
        if isinstance(top, tuple):
            yield top
            continue
        dirs = []
        nondirs = []
        walk_dirs = []
        try:
            names = os.listdir(top)
        except OSError as error:
            if onerror is not None:
                onerror(error)
            continue
        for name in names:
            full = join(top, name)
            is_dir = isdir(full)
            if is_dir:
                dirs.append(name)
            else:
                nondirs.append(name)
            if not topdown and is_dir:
                if followlinks or not islink(full):
                    walk_dirs.append(full)
        if topdown:
            yield top, dirs, nondirs
            for dirname in reversed(dirs):
                new_path = join(top, dirname)
                if followlinks or not islink(new_path):
                    stack.append(new_path)
        else:
            stack.append((top, dirs, nondirs))
            for new_path in reversed(walk_dirs):
                stack.append(new_path)


def fsencode(filename):
    """The path as bytes (UTF-8 with surrogateescape)."""
    filename = fspath(filename)
    if isinstance(filename, bytes):
        return filename
    return filename.encode("utf-8", "surrogateescape")


def fsdecode(filename):
    """The path as text (UTF-8 with surrogateescape)."""
    filename = fspath(filename)
    if isinstance(filename, bytes):
        return filename.decode("utf-8", "surrogateescape")
    return filename


class DirEntry:
    """An entry of a directory, as `scandir` gives it."""

    def __init__(self, dirpath, name):
        self.name = name
        self.path = os.path.join(dirpath, name)

    def __fspath__(self):
        return self.path

    def __repr__(self):
        return "<DirEntry " + repr(self.name) + ">"

    def is_dir(self, *, follow_symlinks=True):
        if not follow_symlinks and os.path.islink(self.path):
            return False
        return os.path.isdir(self.path)

    def is_file(self, *, follow_symlinks=True):
        if not follow_symlinks and os.path.islink(self.path):
            return False
        return os.path.isfile(self.path)

    def is_symlink(self):
        return os.path.islink(self.path)

    def is_junction(self):
        return False

    def stat(self, *, follow_symlinks=True):
        if follow_symlinks:
            return os.stat(self.path)
        return os.lstat(self.path)

    def inode(self):
        return os.lstat(self.path).st_ino


class _ScandirIterator:
    """The entries of a directory, one at a time; also a context manager."""

    def __init__(self, dirpath):
        self._dir = dirpath
        self._names = os.listdir(dirpath)
        self._i = 0

    def __iter__(self):
        return self

    def __next__(self):
        if self._i >= len(self._names):
            raise StopIteration
        name = self._names[self._i]
        self._i += 1
        return DirEntry(self._dir, name)

    def close(self):
        self._i = len(self._names)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()
        return False


def scandir(dirpath="."):
    """An iterator of `DirEntry` objects for the entries of `dirpath`."""
    return _ScandirIterator(dirpath)


class uname_result:
    """What `uname()` gives: a sequence of five texts with named fields."""

    n_fields = 5
    n_sequence_fields = 5
    n_unnamed_fields = 0

    def __init__(self, fields):
        self._fields = tuple(fields)
        self.sysname = self._fields[0]
        self.nodename = self._fields[1]
        self.release = self._fields[2]
        self.version = self._fields[3]
        self.machine = self._fields[4]

    def __len__(self):
        return 5

    def __getitem__(self, i):
        return self._fields[i]

    def __iter__(self):
        return iter(self._fields)

    def __eq__(self, other):
        if isinstance(other, uname_result):
            return self._fields == other._fields
        if isinstance(other, tuple):
            return self._fields == other
        return NotImplemented

    def __hash__(self):
        return hash(self._fields)

    def __repr__(self):
        return ("posix.uname_result(sysname=" + repr(self.sysname) + ", nodename=" + repr(self.nodename)
                + ", release=" + repr(self.release) + ", version=" + repr(self.version)
                + ", machine=" + repr(self.machine) + ")")


def uname():
    """The name of the system, the machine and the kernel (`uname(2)`)."""
    return uname_result(os._uname())


def getcwdb():
    """The current directory as bytes."""
    return fsencode(os.getcwd())


# `register_at_fork` hooks, in the order they were registered.
_at_fork_before = []
_at_fork_child = []
_at_fork_parent = []


def register_at_fork(*, before=None, after_in_child=None, after_in_parent=None):
    """Callables `fork()` calls: `before` it forks (the last registered
    first), `after_in_child` and `after_in_parent` after it (in order)."""
    if before is None and after_in_child is None and after_in_parent is None:
        raise TypeError("At least one argument is required.")
    if before is not None and not callable(before):
        raise TypeError("'before' must be callable, not " + type(before).__name__)
    if after_in_child is not None and not callable(after_in_child):
        raise TypeError("'after_in_child' must be callable, not " + type(after_in_child).__name__)
    if after_in_parent is not None and not callable(after_in_parent):
        raise TypeError("'after_in_parent' must be callable, not " + type(after_in_parent).__name__)
    if before is not None:
        _at_fork_before.append(before)
    if after_in_child is not None:
        _at_fork_child.append(after_in_child)
    if after_in_parent is not None:
        _at_fork_parent.append(after_in_parent)


def fork():
    """Fork a child process: 0 in the child, the child's pid in the parent;
    the `register_at_fork` hooks around it."""
    for f in reversed(_at_fork_before):
        f()
    pid = posix.fork()
    if pid == 0:
        for f in _at_fork_child:
            f()
    else:
        for f in _at_fork_parent:
            f()
    return pid


class stat_result:
    """The class of what `os.stat()` gives (that object is native): its
    fields, as names of the class (`hasattr(os.stat_result, 'st_mode')`)."""
    n_sequence_fields = 10
    n_fields = 10
    st_mode = None
    st_ino = None
    st_dev = None
    st_nlink = None
    st_uid = None
    st_gid = None
    st_size = None
    st_atime = None
    st_mtime = None
    st_ctime = None


class statvfs_result(tuple):
    """What `os.statvfs()` gives: its ten fields by index and by name."""
    n_sequence_fields = 10
    n_fields = 11

    @property
    def f_bsize(self):
        return self[0]

    @property
    def f_frsize(self):
        return self[1]

    @property
    def f_blocks(self):
        return self[2]

    @property
    def f_bfree(self):
        return self[3]

    @property
    def f_bavail(self):
        return self[4]

    @property
    def f_files(self):
        return self[5]

    @property
    def f_ffree(self):
        return self[6]

    @property
    def f_favail(self):
        return self[7]

    @property
    def f_flag(self):
        return self[8]

    @property
    def f_namemax(self):
        return self[9]

    def __repr__(self):
        names = ("f_bsize", "f_frsize", "f_blocks", "f_bfree", "f_bavail", "f_files", "f_ffree", "f_favail", "f_flag", "f_namemax")
        return "os.statvfs_result(" + ", ".join(n + "=" + str(v) for n, v in zip(names, self)) + ")"


def statvfs(path):
    """Statistics of the file system that holds `path`."""
    from os import _zy_statvfs
    return statvfs_result(_zy_statvfs(fspath(path)))


def _get_exports_list(module):
    """The names `from module import *` takes: its `__all__`, else its names
    that do not start with `_`."""
    try:
        return list(module.__all__)
    except AttributeError:
        return [n for n in dir(module) if n[0] != '_']
