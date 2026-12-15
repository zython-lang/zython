"""Allocators for programs without an operating system (`bare.alloc`).

Each allocator manages memory from a region the program owns (given as a base
address and size):
  - `Arena`: O(1) bump allocator with bulk reset.
  - `Pages`: 64-bit word-bitmap page allocator with scan-hint fast skipping.
  - `Buddy`: SMP-safe O(1) binary buddy allocator (orders 0..18: 4 KiB .. 1 GiB
    contiguous frames, 2 MiB/1 GiB huge pages, and DMA buffers with coalescing).
  - `PerCpuPageCache`: Lock-free per-CPU magazine cache for 4 KiB (order 0) and
    2 MiB (order 9) frames backed by a shared `Buddy` allocator.
  - `Slab`: O(1) intrusive free-list allocator for fixed-size objects.
"""
import bare.atomic as atomic
import bare.mem as mem
from zython.lowlevel import Ptr, u32, u64

_U64_ALL_ONES = 0xFFFFFFFFFFFFFFFF
_BUDDY_MAX_ORDER = 19  # orders 0..18 -> 1..262144 pages (4 KiB .. 1 GiB)
_PCP_ORDER_4K = 0
_PCP_ORDER_2M = 9
_PCP_DEFAULT_CAP_4K = 64
_PCP_DEFAULT_CAP_2M = 8


class Arena:
    """A bump allocator over `[base, base + size)`."""

    def __init__(self, base: int, size: int):
        self.base = base
        self.size = size
        self.used = 0

    def alloc(self, n: int, align: int = 8) -> int:
        """The address of `n` free bytes aligned to `align`, or 0 if full."""
        start = (self.base + self.used + align - 1) // align * align
        end = start + n
        if end > self.base + self.size:
            return 0
        self.used = end - self.base
        return start

    def reset(self):
        """Everything handed out is free again."""
        self.used = 0

    def free_bytes(self) -> int:
        return self.size - self.used


class Pages:
    """`count` pages of `page_size` bytes from `base` using a 64-bit word
    bitmap with a rolling scan hint (skips 64 occupied pages per word)."""

    def __init__(self, base: int, count: int, page_size: int = 4096):
        self.page_size = page_size
        words = (count + 63) // 64
        bitmap_bytes = words * 8
        reserved = (bitmap_bytes + page_size - 1) // page_size
        self.bitmap = base
        self.first = base + reserved * page_size
        self.count = count - reserved
        self.words = (self.count + 63) // 64
        mem.zero(self.bitmap, bitmap_bytes)
        self.taken = 0
        self.hint = 0

    def alloc_page(self) -> int:
        """The address of a free page, or 0 when none is left."""
        if self.taken >= self.count:
            return 0
        w = self.hint
        checked = 0
        while checked < self.words:
            word = mem.read64(self.bitmap + w * 8)
            if word != _U64_ALL_ONES:
                b = 0
                base_idx = w * 64
                while b < 64 and base_idx + b < self.count:
                    mask = 1 << b
                    if (word & mask) == 0:
                        mem.write64(self.bitmap + w * 8, word | mask)
                        self.taken += 1
                        self.hint = w
                        return self.first + (base_idx + b) * self.page_size
                    b += 1
            w += 1
            if w >= self.words:
                w = 0
            checked += 1
        return 0

    def free_page(self, address: int):
        i = (address - self.first) // self.page_size
        if i < 0 or i >= self.count:
            return
        w = i >> 6
        mask = 1 << (i & 63)
        word = mem.read64(self.bitmap + w * 8)
        if (word & mask) != 0:
            mem.write64(self.bitmap + w * 8, word & (~mask))
            self.taken -= 1
            if w < self.hint:
                self.hint = w


class Buddy:
    """SMP-safe O(1) binary buddy allocator over `[base, base + count * page_size)`.
    Supports power-of-two orders 0..18 (4 KiB .. 1 GiB) with automatic buddy
    coalescing; metadata and a 64-byte-aligned spinlock live in the first
    page(s) of the managed region."""

    def __init__(self, base: int, count: int, page_size: int = 4096):
        self.page_size = page_size
        # Header layout at `base`:
        #   [0..63]                   : cache-line isolated SMP spinlock word
        #   [64..64+19*8)             : 19 doubly-linked free-list heads
        #   [64+19*8..+count)         : 1-byte state tag per page
        #                               (0 = allocated/non-head, order+1 = free head)
        lock_bytes = 64
        heads_bytes = _BUDDY_MAX_ORDER * 8
        hdr_bytes = lock_bytes + heads_bytes
        meta_bytes = hdr_bytes + count
        reserved = (meta_bytes + page_size - 1) // page_size
        self.lock_addr = base
        self.heads = base + lock_bytes
        self.tags = base + hdr_bytes
        self.first = base + reserved * page_size
        self.base_pfn = self.first // page_size
        self.count = count - reserved
        self.free_pages = 0
        mem.zero(base, hdr_bytes)
        mem.zero(self.tags, self.count)
        # Seed maximal physically aligned power-of-two blocks into free lists
        # (ensures order 9 -> 2 MiB aligned, order 18 -> 1 GiB aligned for hardware huge pages)
        idx = 0
        while idx < self.count:
            pfn = self.base_pfn + idx
            order = _BUDDY_MAX_ORDER - 1
            while order > 0:
                span = 1 << order
                if (pfn & (span - 1)) == 0 and idx + span <= self.count:
                    break
                order -= 1
            self._push(order, idx)
            idx += 1 << order

    def _lock(self):
        atomic.spin_lock(Ptr[u32].at(self.lock_addr))

    def _unlock(self):
        atomic.spin_unlock(Ptr[u32].at(self.lock_addr))

    def _push(self, order: int, idx: int):
        addr = self.first + idx * self.page_size
        head = mem.read64(self.heads + order * 8)
        mem.write64(addr + 0, head)
        mem.write64(addr + 8, 0)
        if head != 0:
            mem.write64(head + 8, addr)
        mem.write64(self.heads + order * 8, addr)
        mem.write8(self.tags + idx, order + 1)
        self.free_pages += 1 << order

    def _remove(self, order: int, idx: int):
        addr = self.first + idx * self.page_size
        nxt = mem.read64(addr + 0)
        prv = mem.read64(addr + 8)
        if prv != 0:
            mem.write64(prv + 0, nxt)
        else:
            mem.write64(self.heads + order * 8, nxt)
        if nxt != 0:
            mem.write64(nxt + 8, prv)
        mem.write8(self.tags + idx, 0)
        self.free_pages -= 1 << order

    def _alloc_order_unlocked(self, order: int) -> int:
        if order < 0 or order >= _BUDDY_MAX_ORDER:
            return 0
        cur = order
        while cur < _BUDDY_MAX_ORDER:
            head = mem.read64(self.heads + cur * 8)
            if head != 0:
                idx = (head - self.first) // self.page_size
                self._remove(cur, idx)
                while cur > order:
                    cur -= 1
                    self._push(cur, idx + (1 << cur))
                return head
            cur += 1
        return 0

    def _free_order_unlocked(self, address: int, order: int):
        if order < 0 or order >= _BUDDY_MAX_ORDER:
            return
        idx = (address - self.first) // self.page_size
        if idx < 0 or idx >= self.count:
            return
        cur = order
        while cur + 1 < _BUDDY_MAX_ORDER:
            pfn = self.base_pfn + idx
            buddy_pfn = pfn ^ (1 << cur)
            buddy = buddy_pfn - self.base_pfn
            if buddy < 0 or buddy + (1 << cur) > self.count:
                break
            if mem.read8(self.tags + buddy) != cur + 1:
                break
            self._remove(cur, buddy)
            if buddy < idx:
                idx = buddy
            cur += 1
        self._push(cur, idx)

    def alloc_order(self, order: int) -> int:
        """Allocate `2**order` contiguous pages (orders 0..18), or 0 if OOM."""
        self._lock()
        res = self._alloc_order_unlocked(order)
        self._unlock()
        return res

    def alloc_page(self) -> int:
        return self.alloc_order(0)

    def alloc_batch(self, order: int, out_buf: int, count: int) -> int:
        """Allocate up to `count` blocks of `order` under a single lock acquire."""
        self._lock()
        got = 0
        while got < count:
            blk = self._alloc_order_unlocked(order)
            if blk == 0:
                break
            mem.write64(out_buf + got * 8, blk)
            got += 1
        self._unlock()
        return got

    def free_order(self, address: int, order: int):
        """Free a `2**order`-page block previously returned by `alloc_order`."""
        self._lock()
        self._free_order_unlocked(address, order)
        self._unlock()

    def free_page(self, address: int):
        self.free_order(address, 0)

    def free_batch(self, order: int, in_buf: int, count: int):
        """Return `count` blocks of `order` under a single lock acquire."""
        self._lock()
        i = 0
        while i < count:
            blk = mem.read64(in_buf + i * 8)
            if blk != 0:
                self._free_order_unlocked(blk, order)
            i += 1
        self._unlock()


class PerCpuPageCache:
    """Lock-free per-CPU magazine layer for 4 KiB (order 0) and 2 MiB (order 9)
    frames backed by a shared `Buddy` allocator.

    Each CPU owns its own `PerCpuPageCache` backed by a 1-page metadata buffer
    `meta_buf` (>= `(cap_4k + cap_2m) * 8` bytes). Steady-state `alloc_4k()` /
    `free_4k()` and `alloc_2m()` / `free_2m()` execute without acquiring any
    lock or touching remote cache lines; refill/drain happens in half-magazine
    batches under a single `Buddy` lock acquire."""

    def __init__(
        self,
        meta_buf: int,
        cap_4k: int = _PCP_DEFAULT_CAP_4K,
        cap_2m: int = _PCP_DEFAULT_CAP_2M,
    ):
        self.buf_4k = meta_buf
        self.cap_4k = cap_4k
        self.cnt_4k = 0
        self.buf_2m = meta_buf + cap_4k * 8
        self.cap_2m = cap_2m
        self.cnt_2m = 0

    def alloc_4k(self, buddy: Buddy) -> int:
        if self.cnt_4k == 0:
            batch = self.cap_4k // 2
            if batch < 1:
                batch = 1
            self.cnt_4k = buddy.alloc_batch(_PCP_ORDER_4K, self.buf_4k, batch)
            if self.cnt_4k == 0:
                return 0
        self.cnt_4k -= 1
        return mem.read64(self.buf_4k + self.cnt_4k * 8)

    def free_4k(self, buddy: Buddy, addr: int):
        if addr == 0:
            return
        if self.cnt_4k >= self.cap_4k:
            drain = self.cap_4k // 2
            if drain < 1:
                drain = 1
            keep = self.cnt_4k - drain
            buddy.free_batch(_PCP_ORDER_4K, self.buf_4k + keep * 8, drain)
            self.cnt_4k = keep
        mem.write64(self.buf_4k + self.cnt_4k * 8, addr)
        self.cnt_4k += 1

    def alloc_2m(self, buddy: Buddy) -> int:
        if self.cnt_2m == 0:
            batch = self.cap_2m // 2
            if batch < 1:
                batch = 1
            self.cnt_2m = buddy.alloc_batch(_PCP_ORDER_2M, self.buf_2m, batch)
            if self.cnt_2m == 0:
                return 0
        self.cnt_2m -= 1
        return mem.read64(self.buf_2m + self.cnt_2m * 8)

    def free_2m(self, buddy: Buddy, addr: int):
        if addr == 0:
            return
        if self.cnt_2m >= self.cap_2m:
            drain = self.cap_2m // 2
            if drain < 1:
                drain = 1
            keep = self.cnt_2m - drain
            buddy.free_batch(_PCP_ORDER_2M, self.buf_2m + keep * 8, drain)
            self.cnt_2m = keep
        mem.write64(self.buf_2m + self.cnt_2m * 8, addr)
        self.cnt_2m += 1

    def drain_all(self, buddy: Buddy):
        """Return all cached pages back to the backing `Buddy` (e.g. CPU offline)."""
        if self.cnt_4k > 0:
            buddy.free_batch(_PCP_ORDER_4K, self.buf_4k, self.cnt_4k)
            self.cnt_4k = 0
        if self.cnt_2m > 0:
            buddy.free_batch(_PCP_ORDER_2M, self.buf_2m, self.cnt_2m)
            self.cnt_2m = 0


class Slab:
    """Objects of `obj_size` bytes (at least 8) from `[base, base + size)`;
    the free ones are a list linked through their first 8 bytes."""

    def __init__(self, base: int, size: int, obj_size: int):
        if obj_size < 8:
            obj_size = 8
        self.obj_size = (obj_size + 7) // 8 * 8
        self.head = 0
        n = size // self.obj_size
        i = n - 1
        while i >= 0:
            obj = base + i * self.obj_size
            mem.write64(obj, self.head)
            self.head = obj
            i -= 1

    def alloc(self) -> int:
        """The address of a free object, or 0 when none is left."""
        obj = self.head
        if obj != 0:
            self.head = mem.read64(obj)
        return obj

    def free(self, address: int):
        mem.write64(address, self.head)
        self.head = address
