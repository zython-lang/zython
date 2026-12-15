"""itertools: building blocks for iterating (count, chain, product, groupby...)."""


def count(start=0, step=1):
    """start, start + step, start + 2*step, ... forever."""
    n = start
    while True:
        yield n
        n += step


def cycle(iterable):
    """The items of `iterable`, over and over."""
    saved = list(iterable)
    if len(saved) == 0:
        return
    while True:
        for x in saved:
            yield x


def repeat(obj, times=None):
    """`obj` again and again (`times` times, or forever)."""
    if times is None:
        while True:
            yield obj
    else:
        for _ in range(times):
            yield obj


def accumulate(iterable, func=None, *, initial=None):
    """Running totals (or running results of `func`)."""
    it = iter(iterable)
    if initial is None:
        try:
            total = next(it)
        except StopIteration:
            return
    else:
        total = initial
    yield total
    for x in it:
        if func is None:
            total = total + x
        else:
            total = func(total, x)
        yield total


def batched(iterable, n, *, strict=False):
    """Tuples of `n` consecutive items (the last one may be shorter)."""
    if n < 1:
        raise ValueError("n must be at least one")
    batch = []
    for x in iterable:
        batch.append(x)
        if len(batch) == n:
            yield tuple(batch)
            batch = []
    if len(batch) > 0:
        if strict:
            raise ValueError("batched(): incomplete batch")
        yield tuple(batch)


def chain(*iterables):
    """The items of each iterable, one after another."""
    for it in iterables:
        for x in it:
            yield x


def from_iterable(iterables):
    """`chain.from_iterable`: flatten one level."""
    for it in iterables:
        for x in it:
            yield x


def compress(data, selectors):
    """The items of `data` whose selector is true."""
    for d, s in zip(data, selectors):
        if s:
            yield d


def dropwhile(predicate, iterable):
    """Skip items while `predicate` is true, then yield the rest."""
    dropping = True
    for x in iterable:
        if dropping and predicate(x):
            continue
        dropping = False
        yield x


def takewhile(predicate, iterable):
    """Items while `predicate` is true."""
    for x in iterable:
        if not predicate(x):
            return
        yield x


def filterfalse(predicate, iterable):
    """The items for which `predicate` is false."""
    if predicate is None:
        for x in iterable:
            if not x:
                yield x
    else:
        for x in iterable:
            if not predicate(x):
                yield x


def islice(iterable, *args):
    """`islice(it, stop)` or `islice(it, start, stop[, step])`."""
    start = 0
    stop = None
    step = 1
    if len(args) == 1:
        stop = args[0]
    elif len(args) == 2:
        start = args[0]
        stop = args[1]
    elif len(args) == 3:
        start = args[0]
        stop = args[1]
        step = args[2]
    else:
        raise TypeError("islice expected 2 to 4 arguments")
    if start is None:
        start = 0
    if step is None:
        step = 1
    if stop is not None and stop < 0:
        raise ValueError("Stop argument for islice() must be None or an integer: 0 <= x <= sys.maxsize.")
    if start < 0:
        raise ValueError("Indices for islice() must be None or an integer: 0 <= x <= sys.maxsize.")
    if step < 1:
        raise ValueError("Step for islice() must be a positive integer or None.")
    # As CPython's: the items before the next one taken are skipped, and
    # none is drawn past the last one given (`islice(it, n)` leaves the
    # rest of `it` as it was).
    it = iter(iterable)
    cnt = 0
    nxt = start
    while True:
        while cnt < nxt:
            try:
                next(it)
            except StopIteration:
                return
            cnt += 1
        if stop is not None and cnt >= stop:
            return
        try:
            x = next(it)
        except StopIteration:
            return
        cnt += 1
        nxt += step
        if stop is not None and nxt > stop:
            nxt = stop
        yield x


def pairwise(iterable):
    """Consecutive overlapping pairs: (a, b), (b, c), ..."""
    it = iter(iterable)
    try:
        a = next(it)
    except StopIteration:
        return
    for b in it:
        yield (a, b)
        a = b


def starmap(function, iterable):
    """`function(*args)` for each tuple of arguments."""
    for args in iterable:
        yield function(*args)


def tee(iterable, n=2):
    """`n` independent iterators over the same items."""
    saved = list(iterable)
    return tuple([iter(list(saved)) for _ in range(n)])


def zip_longest(*iterables, fillvalue=None):
    """Like `zip`, but runs until the longest input ends, padding with `fillvalue`."""
    lists = [list(it) for it in iterables]
    longest = 0
    for l in lists:
        if len(l) > longest:
            longest = len(l)
    for i in range(longest):
        yield tuple([l[i] if i < len(l) else fillvalue for l in lists])


def product(*iterables, repeat=1):
    """Cartesian product, as tuples."""
    pools = [list(p) for p in iterables] * repeat
    n = len(pools)
    for pool in pools:
        if len(pool) == 0:
            return
    idx = [0] * n
    while True:
        yield tuple([pools[i][idx[i]] for i in range(n)])
        k = n - 1
        while k >= 0:
            idx[k] += 1
            if idx[k] < len(pools[k]):
                break
            idx[k] = 0
            k -= 1
        if k < 0:
            return


def permutations(iterable, r=None):
    """Orderings of `r` items (all of them by default), as tuples."""
    pool = list(iterable)
    n = len(pool)
    if r is None:
        r = n
    if r < 0:
        raise ValueError("r must be non-negative")
    if r > n:
        return
    indices = list(range(n))
    cycles = list(range(n, n - r, -1))
    yield tuple([pool[i] for i in indices[:r]])
    while n > 0:
        done = True
        for i in reversed(range(r)):
            cycles[i] -= 1
            if cycles[i] == 0:
                indices[i:] = indices[i + 1 :] + indices[i : i + 1]
                cycles[i] = n - i
            else:
                j = cycles[i]
                indices[i], indices[-j] = indices[-j], indices[i]
                yield tuple([pool[k] for k in indices[:r]])
                done = False
                break
        if done:
            return


def combinations(iterable, r):
    """Subsets of `r` items in input order, as tuples."""
    pool = list(iterable)
    n = len(pool)
    if r < 0:
        raise ValueError("r must be non-negative")
    if r > n:
        return
    indices = list(range(r))
    yield tuple([pool[i] for i in indices])
    while True:
        found = -1
        for i in reversed(range(r)):
            if indices[i] != i + n - r:
                found = i
                break
        if found < 0:
            return
        indices[found] += 1
        for j in range(found + 1, r):
            indices[j] = indices[j - 1] + 1
        yield tuple([pool[i] for i in indices])


def combinations_with_replacement(iterable, r):
    """Like `combinations`, but an item may repeat."""
    pool = list(iterable)
    n = len(pool)
    if r < 0:
        raise ValueError("r must be non-negative")
    if n == 0 and r > 0:
        return
    indices = [0] * r
    yield tuple([pool[i] for i in indices])
    while True:
        found = -1
        for i in reversed(range(r)):
            if indices[i] != n - 1:
                found = i
                break
        if found < 0:
            return
        v = indices[found] + 1
        for j in range(found, r):
            indices[j] = v
        yield tuple([pool[i] for i in indices])


class groupby:
    """(key, items) for each run of consecutive items with the same key.

    As CPython's (its documented equivalent): the groups share the source,
    so advancing to the next group leaves the previous one empty."""

    def __init__(self, iterable, key=None):
        if key is None:
            key = _identity
        self.keyfunc = key
        self.it = iter(iterable)
        self.tgtkey = self.currkey = self.currvalue = object()

    def __iter__(self):
        return self

    def __next__(self):
        self.id = object()
        while self.currkey == self.tgtkey:
            self.currvalue = next(self.it)    # Exit on StopIteration
            self.currkey = self.keyfunc(self.currvalue)
        self.tgtkey = self.currkey
        return (self.currkey, self._grouper(self.tgtkey, self.id))

    def _grouper(self, tgtkey, id):
        while self.id is id and self.currkey == tgtkey:
            yield self.currvalue
            try:
                self.currvalue = next(self.it)
            except StopIteration:
                return
            self.currkey = self.keyfunc(self.currvalue)


def _identity(x):
    return x
