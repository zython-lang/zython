"""select: wait until descriptors are ready for reading or writing.

`select()` and the `poll` objects, on the system's poll(2). The selectors
module uses `poll` (`PollSelector` is its default here).
"""

import _zyselect

error = OSError

POLLIN = 0x001
POLLPRI = 0x002
POLLOUT = 0x004
POLLERR = 0x008
POLLHUP = 0x010
POLLNVAL = 0x020
POLLRDNORM = 0x040
POLLRDBAND = 0x080
POLLWRNORM = 0x100
POLLWRBAND = 0x200
POLLMSG = 0x400
POLLRDHUP = 0x2000


def _fileno(obj):
    """The descriptor of `obj`: an int, or what its `fileno()` gives."""
    if isinstance(obj, int):
        fd = obj
    else:
        try:
            fd = obj.fileno()
        except AttributeError:
            raise TypeError("argument must be an int, or have a fileno() method.")
        if not isinstance(fd, int):
            raise TypeError("fileno() returned a non-integer")
    if fd < 0:
        raise ValueError("file descriptor cannot be a negative integer (%d)" % fd)
    return fd


def _timeout_ms(timeout, scale):
    """A timeout in milliseconds for poll(2): -1 waits for ever."""
    if timeout is None:
        return -1
    if not isinstance(timeout, (int, float)):
        raise TypeError("timeout must be an integer or None")
    ms = timeout * scale
    if ms < 0:
        return -1
    n = int(ms)
    # (Rounded up, as CPython does: a short wait is not none.)
    return n + 1 if n < ms else n


def select(rlist, wlist, xlist, timeout=None, /):
    """Wait until one or more of the objects is ready: the ones of each
    list that are, as three lists."""
    if timeout is not None:
        if not isinstance(timeout, (int, float)):
            raise TypeError("timeout must be a float or None")
        if timeout < 0:
            raise ValueError("timeout must be non-negative")
    rs = list(rlist)
    ws = list(wlist)
    xs = list(xlist)
    fds = []
    events = []
    where = {}
    for objs, ev in ((rs, POLLIN), (ws, POLLOUT), (xs, POLLPRI)):
        for obj in objs:
            fd = _fileno(obj)
            if fd in where:
                events[where[fd]] |= ev
            else:
                where[fd] = len(fds)
                fds.append(fd)
                events.append(ev)
    revents = _zyselect.poll(fds, events, _timeout_ms(timeout, 1000))
    for fd, r in zip(fds, revents):
        if r & POLLNVAL:
            raise OSError(9, "Bad file descriptor")
    rr = [o for o in rs if revents[where[_fileno(o)]] & (POLLIN | POLLHUP | POLLERR)]
    wr = [o for o in ws if revents[where[_fileno(o)]] & (POLLOUT | POLLERR)]
    xr = [o for o in xs if revents[where[_fileno(o)]] & POLLPRI]
    return rr, wr, xr


class poll:
    """A set of descriptors to wait on (`register`), with the events of
    each: `poll()` gives the `(fd, event)` pairs that happened."""

    def __init__(self):
        self._fds = {}

    def register(self, fd, eventmask=POLLIN | POLLPRI | POLLOUT, /):
        self._fds[_fileno(fd)] = eventmask

    def modify(self, fd, eventmask, /):
        fd = _fileno(fd)
        if fd not in self._fds:
            raise FileNotFoundError(2, "No such file or directory")
        self._fds[fd] = eventmask

    def unregister(self, fd, /):
        fd = _fileno(fd)
        if fd not in self._fds:
            raise KeyError(fd)
        del self._fds[fd]

    def poll(self, timeout=None, /):
        fds = list(self._fds)
        events = [self._fds[fd] for fd in fds]
        revents = _zyselect.poll(fds, events, _timeout_ms(timeout, 1))
        return [(fd, r) for fd, r in zip(fds, revents) if r]
