"""Parts of `threading` written in Python (the rest is native)."""

from threading import Lock, RLock, Thread, Event, get_ident as _get_ident
from time import monotonic as _time


class Condition:
    """A condition variable, as CPython's: `wait()` releases the lock and
    blocks until `notify()` (or the timeout); each waiter blocks on a lock of
    its own, which `notify()` releases. The waiters are kept by number, in
    the order they came (`_waiters`), with their locks in `_locks`."""

    def __init__(self, lock=None):
        if lock is None:
            lock = RLock()
        self._lock = lock
        self._waiters = []
        self._locks = {}
        self._next = 0

    def __enter__(self):
        return self._lock.acquire()

    def __exit__(self, *args):
        self._lock.release()

    def __repr__(self):
        return "<Condition(%s, %d)>" % (self._lock, len(self._waiters))

    def acquire(self, blocking=True, timeout=-1):
        return self._lock.acquire(blocking, timeout)

    def release(self):
        self._lock.release()

    def _is_owned(self):
        return self._lock._is_owned()

    def wait(self, timeout=None):
        if not self._is_owned():
            raise RuntimeError("cannot wait on un-acquired lock")
        waiter = Lock()
        waiter.acquire()
        wid = self._next
        self._next += 1
        self._waiters.append(wid)
        self._locks[wid] = waiter
        saved_state = self._lock._release_save()
        if timeout is None:
            waiter.acquire()
            gotit = True
        elif timeout > 0:
            gotit = waiter.acquire(True, timeout)
        else:
            gotit = waiter.acquire(False)
        self._lock._acquire_restore(saved_state)
        if not gotit and wid in self._locks:
            del self._locks[wid]
            self._waiters.remove(wid)
        return gotit

    def wait_for(self, predicate, timeout=None):
        endtime = None
        waittime = timeout
        result = predicate()
        while not result:
            if waittime is not None:
                if endtime is None:
                    endtime = _time() + waittime
                else:
                    waittime = endtime - _time()
                    if waittime <= 0:
                        break
            self.wait(waittime)
            result = predicate()
        return result

    def notify(self, n=1):
        if not self._is_owned():
            raise RuntimeError("cannot notify on un-acquired lock")
        while self._waiters and n > 0:
            wid = self._waiters.pop(0)
            self._locks.pop(wid).release()
            n -= 1

    def notify_all(self):
        self.notify(len(self._waiters))

    def notifyAll(self):
        self.notify_all()


# (object id, thread id, name) -> value: one flat table, so nothing is
# changed through a copy.
_zy_local_data = {}


class local:
    """Thread-local data: each thread sees its own attributes of the same
    object (kept by the object, the thread's identifier and the name)."""

    def __getattr__(self, name):
        k = (id(self), _get_ident(), name)
        if k in _zy_local_data:
            return _zy_local_data[k]
        raise AttributeError("'_thread._local' object has no attribute '" + name + "'")

    def __setattr__(self, name, value):
        _zy_local_data[(id(self), _get_ident(), name)] = value

    def __delattr__(self, name):
        k = (id(self), _get_ident(), name)
        if k not in _zy_local_data:
            raise AttributeError(name)
        del _zy_local_data[k]


def _register_atexit(func, *arg, **kwargs):
    """Call `func(*arg, **kwargs)` when the program ends, before the
    functions of `atexit` registered earlier (concurrent.futures stops its
    workers this way)."""
    import atexit
    atexit.register(func, *arg, **kwargs)


class _ZyThreadBase:
    """What a class that derives from `threading.Thread` derives from: a
    thread of the runtime that runs this object's `run()` (its own, or the
    `target` given), so `class Worker(threading.Thread)` with `run`,
    `start()`, `join()`, `name`, `daemon` works as in CPython."""

    def __init__(self, group=None, target=None, name=None, args=(), kwargs=None, *, daemon=None):
        self._target = target
        self._args = args
        self._kwargs = {} if kwargs is None else kwargs
        if name is None:
            self._zy_thread = Thread(target=self._zy_bootstrap, daemon=daemon)
        else:
            self._zy_thread = Thread(target=self._zy_bootstrap, name=str(name), daemon=daemon)

    def _zy_bootstrap(self):
        self.run()

    def run(self):
        if self._target is not None:
            self._target(*self._args, **self._kwargs)

    def start(self):
        self._zy_thread.start()

    def join(self, timeout=None):
        self._zy_thread.join(timeout)

    def is_alive(self):
        return self._zy_thread.is_alive()

    @property
    def name(self):
        return self._zy_thread.name

    @property
    def ident(self):
        return self._zy_thread.ident

    @property
    def native_id(self):
        return self._zy_thread.native_id

    @property
    def daemon(self):
        return self._zy_thread.daemon

    def getName(self):
        return self._zy_thread.name

    def isDaemon(self):
        return self._zy_thread.daemon

    def __repr__(self):
        status = "started" if self.is_alive() else "initial"
        return "<" + type(self).__name__ + "(" + self.name + ", " + status + ")>"


class Timer(_ZyThreadBase):
    """Call a function after a number of seconds, in a thread of its own,
    unless it is cancelled first: `t = Timer(30.0, f, args=None,
    kwargs=None); t.start(); t.cancel()`."""

    def __init__(self, interval, function, args=None, kwargs=None):
        _ZyThreadBase.__init__(self)
        self.interval = interval
        self.function = function
        self.args = args if args is not None else []
        self.kwargs = kwargs if kwargs is not None else {}
        self.finished = Event()

    def cancel(self):
        """Stop the timer if it hasn't finished yet."""
        self.finished.set()

    def run(self):
        self.finished.wait(self.interval)
        if not self.finished.is_set():
            self.function(*self.args, **self.kwargs)
        self.finished.set()
