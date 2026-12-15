"""Parts of `queue` written in Python (the rest is native).

`LifoQueue` and `PriorityQueue` share `_BaseQueue`: a lock guards the
items, and a blocking `put`/`get` waits by polling until there is room or
an item (or until its timeout runs out).
"""

import heapq
import threading
import time
from queue import Empty, Full

_POLL = 0.0005


class _BaseQueue:
    def __init__(self, maxsize=0):
        self.maxsize = maxsize
        self.mutex = threading.Lock()
        self.unfinished_tasks = 0
        self._init(maxsize)

    def qsize(self):
        """The number of items in the queue (approximate under threads)."""
        self.mutex.acquire()
        n = len(self.queue)
        self.mutex.release()
        return n

    def empty(self):
        return self.qsize() == 0

    def full(self):
        return 0 < self.maxsize <= self.qsize()

    def _deadline(self, timeout):
        if timeout is None:
            return -1.0
        if timeout < 0:
            raise ValueError("'timeout' must be a non-negative number")
        return time.monotonic() + timeout

    def put(self, item, block=True, timeout=None):
        """Add `item`; when the queue is full, wait (`block`) up to
        `timeout` seconds, then raise `Full`."""
        deadline = self._deadline(timeout) if block else 0.0
        while True:
            self.mutex.acquire()
            if self.maxsize <= 0 or len(self.queue) < self.maxsize:
                self._put(item)
                self.unfinished_tasks += 1
                self.mutex.release()
                return
            self.mutex.release()
            if not block or (deadline >= 0.0 and time.monotonic() >= deadline):
                raise Full
            time.sleep(_POLL)

    def get(self, block=True, timeout=None):
        """Remove and return an item; when the queue is empty, wait
        (`block`) up to `timeout` seconds, then raise `Empty`."""
        deadline = self._deadline(timeout) if block else 0.0
        while True:
            self.mutex.acquire()
            if len(self.queue) > 0:
                item = self._get()
                self.mutex.release()
                return item
            self.mutex.release()
            if not block or (deadline >= 0.0 and time.monotonic() >= deadline):
                raise Empty
            time.sleep(_POLL)

    def put_nowait(self, item):
        return self.put(item, False)

    def get_nowait(self):
        return self.get(False)

    def task_done(self):
        """Mark one item taken with `get` as processed (see `join`)."""
        self.mutex.acquire()
        if self.unfinished_tasks <= 0:
            self.mutex.release()
            raise ValueError("task_done() called too many times")
        self.unfinished_tasks -= 1
        self.mutex.release()

    def join(self):
        """Wait until every item put has been marked with `task_done`."""
        while True:
            self.mutex.acquire()
            pending = self.unfinished_tasks
            self.mutex.release()
            if pending == 0:
                return
            time.sleep(_POLL)


class LifoQueue(_BaseQueue):
    """A queue that returns the most recently added item first."""

    def _init(self, maxsize):
        self.queue = []

    def _put(self, item):
        self.queue.append(item)

    def _get(self):
        return self.queue.pop()


class PriorityQueue(_BaseQueue):
    """A queue that returns the smallest item first (entries are often
    `(priority, data)` tuples)."""

    def _init(self, maxsize):
        self.queue = []

    def _put(self, item):
        heapq.heappush(self.queue, item)

    def _get(self):
        return heapq.heappop(self.queue)
