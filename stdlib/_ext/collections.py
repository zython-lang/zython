"""Parts of `collections` written in Python (the rest is native)."""

import sys as _sys
from keyword import iskeyword as _iskeyword


class ChainMap:
    """A view of several dicts as one: lookups search them in order,
    writes and deletions go to the first one."""

    def __init__(self, *maps):
        self.maps = list(maps)
        if not self.maps:
            self.maps.append({})

    def __missing__(self, key):
        raise KeyError(key)

    def __getitem__(self, key):
        for mapping in self.maps:
            if key in mapping:
                return mapping[key]
        return self.__missing__(key)

    def get(self, key, default=None):
        for mapping in self.maps:
            if key in mapping:
                return mapping[key]
        return default

    def __len__(self):
        return len(self._keys())

    def _keys(self):
        seen = []
        for mapping in reversed(self.maps):
            for k in mapping:
                if k not in seen:
                    seen.append(k)
        return seen

    def __iter__(self):
        return iter(self._keys())

    def __contains__(self, key):
        for mapping in self.maps:
            if key in mapping:
                return True
        return False

    def __bool__(self):
        for mapping in self.maps:
            if mapping:
                return True
        return False

    def keys(self):
        return self._keys()

    def values(self):
        return [self[k] for k in self._keys()]

    def items(self):
        return [(k, self[k]) for k in self._keys()]

    def __repr__(self):
        return "ChainMap(" + ", ".join(repr(m) for m in self.maps) + ")"

    def copy(self):
        return ChainMap(self.maps[0].copy(), *self.maps[1:])

    __copy__ = copy

    def new_child(self, m=None):
        if m is None:
            m = {}
        return ChainMap(m, *self.maps)

    @property
    def parents(self):
        return ChainMap(*self.maps[1:])

    def __setitem__(self, key, value):
        self.maps[0][key] = value

    def __delitem__(self, key):
        try:
            del self.maps[0][key]
        except KeyError:
            raise KeyError("Key not found in the first mapping: " + repr(key))

    def pop(self, key, *args):
        try:
            return self.maps[0].pop(key, *args)
        except KeyError:
            raise KeyError("Key not found in the first mapping: " + repr(key))

    def clear(self):
        self.maps[0].clear()


class UserList:
    """A list kept in `self.data`, for subclassing (`class L(list)` is
    built on it too)."""

    def __init__(self, initlist=None):
        self.data: list = []
        if initlist is not None:
            for x in initlist:
                self.data.append(x)

    def __repr__(self):
        return repr(self.data)

    def __len__(self):
        return len(self.data)

    def __bool__(self):
        return len(self.data) != 0

    def __iter__(self):
        return iter(self.data)

    def __reversed__(self):
        return reversed(self.data)

    def __contains__(self, item):
        return item in self.data

    def __getitem__(self, i):
        if isinstance(i, slice):
            return self.__class__(self.data[i])
        return self.data[i]

    def __setitem__(self, i, item):
        self.data[i] = item

    def __delitem__(self, i):
        del self.data[i]

    def __eq__(self, other):
        if isinstance(other, UserList):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def __lt__(self, other):
        if isinstance(other, UserList):
            return self.data < other.data
        return self.data < other

    def __le__(self, other):
        if isinstance(other, UserList):
            return self.data <= other.data
        return self.data <= other

    def __gt__(self, other):
        if isinstance(other, UserList):
            return self.data > other.data
        return self.data > other

    def __ge__(self, other):
        if isinstance(other, UserList):
            return self.data >= other.data
        return self.data >= other

    def __add__(self, other):
        if isinstance(other, UserList):
            return self.__class__(self.data + other.data)
        return self.__class__(self.data + list(other))

    def __radd__(self, other):
        return self.__class__(list(other) + self.data)

    def __iadd__(self, other):
        for x in other:
            self.data.append(x)
        return self

    def __mul__(self, n):
        return self.__class__(self.data * n)

    __rmul__ = __mul__

    def __imul__(self, n):
        self.data *= n
        return self

    def append(self, item):
        self.data.append(item)

    def insert(self, i, item):
        self.data.insert(i, item)

    def pop(self, i=-1):
        return self.data.pop(i)

    def remove(self, item):
        self.data.remove(item)

    def clear(self):
        self.data.clear()

    def copy(self):
        return self.__class__(self.data)

    def count(self, item):
        return self.data.count(item)

    def index(self, item, *args):
        return self.data.index(item, *args)

    def reverse(self):
        self.data.reverse()

    def sort(self, key=None, reverse=False):
        self.data.sort(key=key, reverse=reverse)

    def extend(self, other):
        for x in other:
            self.data.append(x)


class _UserList(UserList):
    """A list kept in `self.data`: `class L(list)` is built on it. Its
    slices, sums, products and copies are lists, as a list's are."""

    def __getitem__(self, i):
        return self.data[i]

    def __add__(self, other):
        if isinstance(other, UserList):
            return self.data + other.data
        return self.data + list(other)

    def __radd__(self, other):
        return list(other) + self.data

    def __mul__(self, n):
        return self.data * n

    __rmul__ = __mul__

    def copy(self):
        return list(self.data)


class _UserSet:
    """A set kept in `self.data`: `class S(set)` is built on it. Its
    combinations and copies are sets, as a set's are; it shows as
    `S({1, 2})`."""

    def __init__(self, iterable=None):
        self.data: set = set()
        if iterable is not None:
            for x in iterable:
                self.data.add(x)

    def __repr__(self):
        if not self.data:
            return type(self).__name__ + "()"
        return type(self).__name__ + "(" + repr(self.data) + ")"

    def __len__(self):
        return len(self.data)

    def __bool__(self):
        return len(self.data) != 0

    def __iter__(self):
        return iter(self.data)

    def __contains__(self, x):
        return x in self.data

    @staticmethod
    def _of(other):
        return other.data if isinstance(other, _UserSet) else set(other)

    def __eq__(self, other):
        if isinstance(other, (set, frozenset, _UserSet)):
            return self.data == _UserSet._of(other)
        return NotImplemented

    def __ne__(self, other):
        r = self.__eq__(other)
        return r if r is NotImplemented else not r

    def __le__(self, other):
        return self.data <= _UserSet._of(other)

    def __lt__(self, other):
        return self.data < _UserSet._of(other)

    def __ge__(self, other):
        return self.data >= _UserSet._of(other)

    def __gt__(self, other):
        return self.data > _UserSet._of(other)

    def __or__(self, other):
        return self.data | _UserSet._of(other)

    def __and__(self, other):
        return self.data & _UserSet._of(other)

    def __sub__(self, other):
        return self.data - _UserSet._of(other)

    def __xor__(self, other):
        return self.data ^ _UserSet._of(other)

    __ror__ = __or__
    __rand__ = __and__
    __rxor__ = __xor__

    def __rsub__(self, other):
        return _UserSet._of(other) - self.data

    def __ior__(self, other):
        self.data |= _UserSet._of(other)
        return self

    def __iand__(self, other):
        self.data &= _UserSet._of(other)
        return self

    def __isub__(self, other):
        self.data -= _UserSet._of(other)
        return self

    def __ixor__(self, other):
        self.data ^= _UserSet._of(other)
        return self

    __hash__ = None

    def add(self, x):
        self.data.add(x)

    def discard(self, x):
        self.data.discard(x)

    def remove(self, x):
        self.data.remove(x)

    def pop(self):
        return self.data.pop()

    def clear(self):
        self.data.clear()

    def copy(self):
        return set(self.data)

    def update(self, *others):
        for o in others:
            self.data.update(o)

    def intersection_update(self, *others):
        for o in others:
            self.data.intersection_update(o)

    def difference_update(self, *others):
        for o in others:
            self.data.difference_update(o)

    def symmetric_difference_update(self, other):
        self.data.symmetric_difference_update(other)

    def union(self, *others):
        return self.data.union(*others)

    def intersection(self, *others):
        return self.data.intersection(*others)

    def difference(self, *others):
        return self.data.difference(*others)

    def symmetric_difference(self, other):
        return self.data.symmetric_difference(other)

    def issubset(self, other):
        return self.data.issubset(other)

    def issuperset(self, other):
        return self.data.issuperset(other)

    def isdisjoint(self, other):
        return self.data.isdisjoint(other)


class UserDict:
    """A dict kept in `self.data`, for subclassing (`class D(dict)` is built
    on it too). A subclass may define `__missing__`."""

    def __init__(self, data=None, **kwargs):
        self.data: dict = {}
        if data is not None:
            self.update(data)
        for k in kwargs:
            self.data[k] = kwargs[k]

    def __repr__(self):
        return repr(self.data)

    def __len__(self):
        return len(self.data)

    def __bool__(self):
        return len(self.data) != 0

    def __iter__(self):
        return iter(self.data)

    def __contains__(self, key):
        return key in self.data

    def __getitem__(self, key):
        if key in self.data:
            return self.data[key]
        return self.__missing__(key)

    def __missing__(self, key):
        # A subclass may define its own (`defaultdict`-like classes).
        raise KeyError(key)

    def __setitem__(self, key, item):
        self.data[key] = item

    def __delitem__(self, key):
        del self.data[key]

    def __eq__(self, other):
        if isinstance(other, UserDict):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def __or__(self, other):
        new = self.copy()
        new.update(other)
        return new

    def __ior__(self, other):
        self.update(other)
        return self

    def keys(self):
        return self.data.keys()

    def values(self):
        return self.data.values()

    def items(self):
        return self.data.items()

    def get(self, key, default=None):
        if key in self:
            return self[key]
        return default

    def pop(self, key, *default):
        return self.data.pop(key, *default)

    def popitem(self):
        return self.data.popitem()

    def setdefault(self, key, default=None):
        if key not in self.data:
            self.data[key] = default
        return self.data[key]

    def clear(self):
        self.data.clear()

    def copy(self):
        new = UserDict()
        new.data = self.data.copy()
        return new

    def update(self, other=None, **kwargs):
        if other is not None:
            if hasattr(other, "keys"):
                for k in other.keys():
                    self[k] = other[k]
            else:
                for k, v in other:
                    self[k] = v
        for k in kwargs:
            self[k] = kwargs[k]

    @classmethod
    def fromkeys(cls, iterable, value=None):
        d = cls()
        for key in iterable:
            d[key] = value
        return d


class UserString:
    """A str kept in `self.data`, for subclassing (`class S(str)` is built on
    it too)."""

    def __init__(self, seq=""):
        self.data = str(seq)

    def __str__(self):
        return self.data

    def __repr__(self):
        return repr(self.data)

    def __len__(self):
        return len(self.data)

    def __hash__(self):
        return hash(self.data)

    def __iter__(self):
        return iter(self.data)

    def __contains__(self, char):
        return char in self.data

    def __getitem__(self, index):
        return UserString(self.data[index])

    def __eq__(self, other):
        if isinstance(other, UserString):
            return self.data == other.data
        return self.data == other

    def __lt__(self, other):
        if isinstance(other, UserString):
            return self.data < other.data
        return self.data < other

    def __add__(self, other):
        if isinstance(other, UserString):
            return UserString(self.data + other.data)
        return UserString(self.data + str(other))

    def __radd__(self, other):
        return UserString(str(other) + self.data)

    def __mul__(self, n):
        return UserString(self.data * n)

    def __mod__(self, args):
        return UserString(self.data % args)

    def upper(self):
        return UserString(self.data.upper())

    def lower(self):
        return UserString(self.data.lower())

    def strip(self, chars=None):
        return UserString(self.data.strip(chars))

    def startswith(self, prefix, *args):
        return self.data.startswith(prefix, *args)

    def endswith(self, suffix, *args):
        return self.data.endswith(suffix, *args)

    def find(self, sub, *args):
        return self.data.find(sub, *args)

    def replace(self, old, new, count=-1):
        return UserString(self.data.replace(old, new, count))

    def split(self, sep=None, maxsplit=-1):
        return self.data.split(sep, maxsplit)

    def join(self, seq):
        return self.data.join(seq)

    def format(self, *args, **kwargs):
        return self.data.format(*args, **kwargs)


class _UserInt:
    """An int kept in `self.data`: `class P(int)` is built on it."""

    def __init__(self, v=0):
        self.data: int = int(v)

    def __repr__(self):
        return repr(self.data)

    def __int__(self):
        return self.data

    def __index__(self):
        return self.data

    def __float__(self):
        return float(self.data)

    def __hash__(self):
        return hash(self.data)

    def __bool__(self):
        return self.data != 0

    def __eq__(self, other):
        if isinstance(other, _UserInt):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def __lt__(self, other):
        if isinstance(other, _UserInt):
            return self.data < other.data
        return self.data < other

    def __le__(self, other):
        if isinstance(other, _UserInt):
            return self.data <= other.data
        return self.data <= other

    def __gt__(self, other):
        if isinstance(other, _UserInt):
            return self.data > other.data
        return self.data > other

    def __ge__(self, other):
        if isinstance(other, _UserInt):
            return self.data >= other.data
        return self.data >= other

    def __add__(self, other):
        if isinstance(other, _UserInt):
            return self.data + other.data
        return self.data + other

    def __radd__(self, other):
        return other + self.data

    def __sub__(self, other):
        if isinstance(other, _UserInt):
            return self.data - other.data
        return self.data - other

    def __rsub__(self, other):
        return other - self.data

    def __mul__(self, other):
        if isinstance(other, _UserInt):
            return self.data * other.data
        return self.data * other

    def __rmul__(self, other):
        return other * self.data

    def __floordiv__(self, other):
        if isinstance(other, _UserInt):
            return self.data // other.data
        return self.data // other

    def __truediv__(self, other):
        if isinstance(other, _UserInt):
            return self.data / other.data
        return self.data / other

    def __mod__(self, other):
        if isinstance(other, _UserInt):
            return self.data % other.data
        return self.data % other

    def __pow__(self, other):
        if isinstance(other, _UserInt):
            return self.data ** other.data
        return self.data ** other

    def __neg__(self):
        return -self.data

    def __pos__(self):
        return self.data

    def __abs__(self):
        return abs(self.data)

    def __and__(self, other):
        if isinstance(other, _UserInt):
            return self.data & other.data
        return self.data & other

    def __or__(self, other):
        if isinstance(other, _UserInt):
            return self.data | other.data
        return self.data | other

    def __xor__(self, other):
        if isinstance(other, _UserInt):
            return self.data ^ other.data
        return self.data ^ other

    def __lshift__(self, other):
        return self.data << other

    def __rshift__(self, other):
        return self.data >> other

    def bit_length(self):
        return self.data.bit_length()



class _UserFloat:
    """A float kept in `self.data`: `class C(float)` is built on it."""

    def __init__(self, v=0.0):
        self.data: float = float(v)

    def __repr__(self):
        return repr(self.data)

    def __format__(self, spec):
        return format(self.data, spec)

    def __float__(self):
        return self.data

    def __int__(self):
        return int(self.data)

    def __hash__(self):
        return hash(self.data)

    def __bool__(self):
        return self.data != 0.0

    def __eq__(self, other):
        if isinstance(other, _UserFloat):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def __lt__(self, other):
        if isinstance(other, _UserFloat):
            return self.data < other.data
        return self.data < other

    def __le__(self, other):
        if isinstance(other, _UserFloat):
            return self.data <= other.data
        return self.data <= other

    def __gt__(self, other):
        if isinstance(other, _UserFloat):
            return self.data > other.data
        return self.data > other

    def __ge__(self, other):
        if isinstance(other, _UserFloat):
            return self.data >= other.data
        return self.data >= other

    def __add__(self, other):
        if isinstance(other, _UserFloat):
            return self.data + other.data
        return self.data + other

    def __radd__(self, other):
        return other + self.data

    def __sub__(self, other):
        if isinstance(other, _UserFloat):
            return self.data - other.data
        return self.data - other

    def __rsub__(self, other):
        return other - self.data

    def __mul__(self, other):
        if isinstance(other, _UserFloat):
            return self.data * other.data
        return self.data * other

    def __rmul__(self, other):
        return other * self.data

    def __truediv__(self, other):
        if isinstance(other, _UserFloat):
            return self.data / other.data
        return self.data / other

    def __rtruediv__(self, other):
        return other / self.data

    def __floordiv__(self, other):
        if isinstance(other, _UserFloat):
            return self.data // other.data
        return self.data // other

    def __mod__(self, other):
        if isinstance(other, _UserFloat):
            return self.data % other.data
        return self.data % other

    def __pow__(self, other):
        if isinstance(other, _UserFloat):
            return self.data ** other.data
        return self.data ** other

    def __neg__(self):
        return -self.data

    def __pos__(self):
        return self.data

    def __abs__(self):
        return abs(self.data)

    def __round__(self, n=None):
        return round(self.data) if n is None else round(self.data, n)

    def is_integer(self):
        return self.data.is_integer()

    def as_integer_ratio(self):
        return self.data.as_integer_ratio()

    def hex(self):
        return self.data.hex()

class _UserTuple:
    """A tuple kept in `self.data`: `class T(tuple)` is built on it."""

    def __init__(self, seq=None):
        items = []
        if seq is not None:
            for x in seq:
                items.append(x)
        self.data = tuple(items)

    def __repr__(self):
        return repr(self.data)

    def __len__(self):
        return len(self.data)

    def __bool__(self):
        return len(self.data) != 0

    def __iter__(self):
        return iter(self.data)

    def __contains__(self, item):
        return item in self.data

    def __getitem__(self, i):
        return self.data[i]

    def __hash__(self):
        return hash(self.data)

    def __eq__(self, other):
        if isinstance(other, _UserTuple):
            return self.data == other.data
        return self.data == other

    def __ne__(self, other):
        return not self.__eq__(other)

    def __lt__(self, other):
        if isinstance(other, _UserTuple):
            return self.data < other.data
        return self.data < other

    def __add__(self, other):
        if isinstance(other, _UserTuple):
            return self.data + other.data
        return self.data + tuple(other)

    def __mul__(self, n):
        return self.data * n

    def count(self, item):
        return self.data.count(item)

    def index(self, item):
        return self.data.index(item)


def _tuplegetter(index, doc):
    """The field `index` of a named tuple (CPython's C `_tuplegetter`)."""
    return property(lambda self: self[index], doc=doc)


def namedtuple(typename, field_names, *, rename=False, defaults=None, module=None):
    """Returns a new subclass of tuple with named fields.

    CPython's `collections.namedtuple`, made at run time by `type(name,
    (tuple,), ns)`. (A call with literal arguments never gets here: the
    compiler makes it a class.) Its `__new__` binds the fields itself instead
    of being made by `eval`.
    """
    if isinstance(field_names, str):
        field_names = field_names.replace(',', ' ').split()
    field_names = list(map(str, field_names))
    typename = _sys.intern(str(typename))

    if rename:
        seen = set()
        for index, name in enumerate(field_names):
            if (not name.isidentifier()
                or _iskeyword(name)
                or name.startswith('_')
                or name in seen):
                field_names[index] = f'_{index}'
            seen.add(name)

    for name in [typename] + field_names:
        if type(name) is not str:
            raise TypeError('Type names and field names must be strings')
        if not name.isidentifier():
            raise ValueError('Type names and field names must be valid '
                             f'identifiers: {name!r}')
        if _iskeyword(name):
            raise ValueError('Type names and field names cannot be a '
                             f'keyword: {name!r}')

    seen = set()
    for name in field_names:
        if name.startswith('_') and not rename:
            raise ValueError('Field names cannot start with an underscore: '
                             f'{name!r}')
        if name in seen:
            raise ValueError(f'Encountered duplicate field name: {name!r}')
        seen.add(name)

    field_defaults = {}
    if defaults is not None:
        defaults = tuple(defaults)
        if len(defaults) > len(field_names):
            raise TypeError('Got more default values than field names')
        field_defaults = dict(reversed(list(zip(reversed(field_names),
                                                reversed(defaults)))))

    field_names = tuple(field_names)
    num_fields = len(field_names)
    arg_list = ', '.join(field_names)
    if num_fields == 1:
        arg_list += ','
    repr_fmt = '(' + ', '.join(f'{name}=%r' for name in field_names) + ')'
    tuple_new = tuple.__new__

    def __new__(_cls, *args, **kwds):
        # What `lambda _cls, <fields>: _tuple_new(_cls, (<fields>))` with
        # the defaults binds.
        qual = f'{typename}.__new__()'
        if len(args) > num_fields:
            raise TypeError(f'{qual} takes {num_fields + 1} positional arguments '
                            f'but {len(args) + 1} were given')
        values = list(args)
        for name in field_names[:len(args)]:
            if name in kwds:
                raise TypeError(f"{qual} got multiple values for argument '{name}'")
        missing = []
        for name in field_names[len(args):]:
            if name in kwds:
                values.append(kwds.pop(name))
            elif name in field_defaults:
                values.append(field_defaults[name])
            else:
                missing.append(name)
        if kwds:
            raise TypeError(f"{qual} got an unexpected keyword argument "
                            f"'{next(iter(kwds))}'")
        if missing:
            names = [f"'{m}'" for m in missing]
            if len(names) == 1:
                listed = names[0]
            else:
                listed = ', '.join(names[:-1]) + ' and ' + names[-1]
            plural = 'argument' if len(missing) == 1 else 'arguments'
            raise TypeError(f'{qual} missing {len(missing)} required positional '
                            f'{plural}: {listed}')
        return tuple_new(_cls, values)

    @classmethod
    def _make(cls, iterable):
        result = tuple_new(cls, iterable)
        if len(result) != num_fields:
            raise TypeError(f'Expected {num_fields} arguments, got {len(result)}')
        return result

    def _replace(self, /, **kwds):
        result = self._make(map(kwds.pop, field_names, self))
        if kwds:
            raise TypeError(f'Got unexpected field names: {list(kwds)!r}')
        return result

    def __repr__(self):
        'Return a nicely formatted representation string'
        return self.__class__.__name__ + repr_fmt % self

    def _asdict(self):
        'Return a new dict which maps field names to their values.'
        return dict(zip(self._fields, self))

    def __getnewargs__(self):
        'Return self as a plain tuple.  Used by copy and pickle.'
        return tuple(self)

    class_namespace = {
        '__doc__': f'{typename}({arg_list})',
        '__slots__': (),
        '_fields': field_names,
        '_field_defaults': field_defaults,
        '__new__': __new__,
        '_make': _make,
        '__replace__': _replace,
        '_replace': _replace,
        '__repr__': __repr__,
        '_asdict': _asdict,
        '__getnewargs__': __getnewargs__,
        '__match_args__': field_names,
    }
    for index, name in enumerate(field_names):
        doc = f'Alias for field number {index}'
        class_namespace[name] = _tuplegetter(index, doc)

    result = type(typename, (tuple,), class_namespace)

    # The module of the frame that makes it (here the frames are the module
    # level's, `sys._getframe`).
    if module is None:
        try:
            module = _sys._getframe(1).f_globals.get('__name__', '__main__')
        except (AttributeError, ValueError):
            pass
    if module is not None:
        result.__module__ = module
    return result
