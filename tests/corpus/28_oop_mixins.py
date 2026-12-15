"""Object-oriented design with cooperative multiple inheritance: mixins for
serialization, validation, change tracking and comparison; an Enum and a
Flag for state and permissions; NamedTuple records; class methods as
alternative constructors; __getattr__ delegation; and the MRO itself.
"""
import json
from enum import Enum, Flag, auto
from typing import NamedTuple


class Perm(Flag):
    READ = auto()
    WRITE = auto()
    DELETE = auto()
    ADMIN = READ | WRITE | DELETE


class Status(Enum):
    DRAFT = "draft"
    ACTIVE = "active"
    RETIRED = "retired"

    def can_become(self, other):
        return (self, other) in {(Status.DRAFT, Status.ACTIVE), (Status.ACTIVE, Status.RETIRED), (Status.DRAFT, Status.RETIRED)}


class Point(NamedTuple):
    x: int
    y: int = 0

    def norm1(self):
        return abs(self.x) + abs(self.y)


class Base:
    fields = ()

    def __init__(self, **kwargs):
        for f in self.fields:
            setattr(self, f, kwargs.pop(f, None))
        if kwargs:
            raise TypeError(f"unexpected fields: {', '.join(sorted(kwargs))}")
        self.init_log = getattr(self, "init_log", []) + ["Base"]

    def describe(self):
        return [type(self).__name__]


class JsonMixin:
    def to_json(self):
        data = {}
        for f in self.fields:
            v = getattr(self, f)
            data[f] = v.value if isinstance(v, Enum) else v
        return json.dumps(data, sort_keys=True)

    @classmethod
    def from_json(cls, text):
        data = json.loads(text)
        return cls(**data)

    def describe(self):
        return super().describe() + ["json"]


class ValidateMixin:
    rules = {}

    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.init_log.append("Validate")
        self.validate()

    def validate(self):
        errors = []
        for f, (check, msg) in sorted(self.rules.items()):
            if not check(getattr(self, f)):
                errors.append(f"{f}: {msg}")
        if errors:
            raise ValueError("; ".join(errors))

    def describe(self):
        return super().describe() + ["validated"]


class TrackMixin:
    def __init__(self, **kwargs):
        object.__setattr__(self, "changes", [])
        super().__init__(**kwargs)
        self.init_log.append("Track")
        self.changes.clear()

    def __setattr__(self, name, value):
        if name in self.fields and hasattr(self, name) and getattr(self, name) != value:
            self.changes.append((name, getattr(self, name), value))
        object.__setattr__(self, name, value)

    def describe(self):
        return super().describe() + ["tracked"]


class CompareMixin:
    key_fields = ()

    def _key(self):
        return tuple(getattr(self, f) for f in self.key_fields)

    def __eq__(self, other):
        return type(other) is type(self) and self._key() == other._key()

    def __lt__(self, other):
        return self._key() < other._key()

    def __hash__(self):
        return hash(self._key())


class Product(CompareMixin, TrackMixin, ValidateMixin, JsonMixin, Base):
    fields = ("sku", "name", "price", "status")
    key_fields = ("sku",)
    rules = {
        "sku": (lambda v: isinstance(v, str) and v.isupper() and len(v) >= 3, "must be 3+ uppercase characters"),
        "price": (lambda v: isinstance(v, (int, float)) and v >= 0, "must be a non-negative number"),
    }

    def __init__(self, **kwargs):
        status = kwargs.get("status", "draft")
        kwargs["status"] = status if isinstance(status, Status) else Status(status)
        super().__init__(**kwargs)

    @property
    def label(self):
        return f"{self.name} ({self.sku}) ${self.price:.2f} [{self.status.value}]"

    def set_status(self, new):
        if not self.status.can_become(new):
            raise ValueError(f"cannot go from {self.status.name} to {new.name}")
        self.status = new

    @classmethod
    def from_row(cls, row):
        sku, name, price = row.split(";")
        return cls(sku=sku.strip(), name=name.strip(), price=float(price))

    def __repr__(self):
        return f"Product({self.sku!r})"


class Proxy:
    def __init__(self, target, allowed):
        self._target = target
        self._allowed = allowed

    def __getattr__(self, name):
        if name.startswith("set_") and not (self._allowed & Perm.WRITE):
            raise PermissionError(f"{name} needs WRITE")
        return getattr(self._target, name)


def main():
    print("MRO:", [c.__name__ for c in Product.__mro__])
    p = Product(sku="ABC", name="Anvil", price=99.5)
    print("init order:", p.init_log, "describe:", p.describe())
    print(p.label, p.to_json())
    p.price = 89.0
    p.name = "Anvil Pro"
    p.name = "Anvil Pro"
    p.set_status(Status.ACTIVE)
    print("changes:", [(f, str(a), str(b)) for f, a, b in p.changes])
    q = Product.from_json(p.to_json())
    print("from json:", q.label, "equal:", p == q, "same:", p is q, "hash equal:", hash(p) == hash(q))
    r = Product.from_row("ZED; Zeppelin model ; 12.25")
    print("from row:", r.label, "sorted:", sorted([r, p]), "in set:", len({p, q, r}))
    for bad in ({"sku": "ab", "name": "x", "price": 1}, {"sku": "OK1", "name": "x", "price": -2},
                {"sku": "OK2", "name": "x", "price": 1, "color": "red"}, {"sku": "OK3", "name": "x", "price": 1, "status": "gone"}):
        try:
            Product(**bad)
        except (ValueError, TypeError) as e:
            print(f"rejected {bad['sku']}: {type(e).__name__}: {e}")
    try:
        p.set_status(Status.DRAFT)
    except ValueError as e:
        print("transition:", e)
    viewer = Proxy(p, Perm.READ)
    editor = Proxy(p, Perm.READ | Perm.WRITE)
    print("viewer reads:", viewer.label)
    try:
        viewer.set_status(Status.RETIRED)
    except PermissionError as e:
        print("viewer:", e)
    editor.set_status(Status.RETIRED)
    print("editor retired it:", p.status, p.status is Status.RETIRED)
    perms = Perm.READ | Perm.DELETE
    print("flags:", perms, Perm.WRITE in perms, Perm.ADMIN & perms, [m.name for m in Perm if m in Perm.ADMIN])
    print("enum:", list(Status), Status("active"), Status["RETIRED"].value, len(Status))
    pt = Point(3, -4)
    print("namedtuple:", pt, pt._replace(y=1), pt.norm1(), Point(5), pt._asdict(), Point._fields)
    print("isinstance:", isinstance(p, JsonMixin), issubclass(Product, CompareMixin), Product.__name__, type(p).__mro__[1].__name__)


if __name__ == "__main__":
    main()
