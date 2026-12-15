"""
math.autograd — automatic derivatives (reverse mode) of functions written with
ordinary floats.

    import math

    def f(x):
        return x * math.sin(x) + math.exp(x) / x

    df = math.grad(f)            # the derivative with respect to the first argument
    print(df(1.5))
    v, g = math.value_and_grad(f)(1.5)

The compiler rewrites `math.grad(f)` as a function that calls `f` with a
`Var` instead of the float: `f` is specialised for `Var` as for any other
type, so it is written once and needs no special annotations. Every operation
on a `Var` records on the tape which values it comes from and its local
derivative; `backward` walks the tape in reverse adding up the derivatives
(the chain rule).
"""
import math


class Var:
    def __init__(self, value: float):
        self.value = value
        self.grad = 0.0
        # The variables it comes from and the derivative with respect to each.
        self.parents: list[Var] = []
        self.locals_: list[float] = []

    def _dep(self, a, da: float) -> None:
        self.parents.append(a)
        self.locals_.append(da)

    # ── Arithmetic ────────────────────────────────────────────────────
    def __add__(self, o):
        if isinstance(o, Var):
            r = Var(self.value + o.value)
            r._dep(self, 1.0)
            r._dep(o, 1.0)
            return r
        r = Var(self.value + o)
        r._dep(self, 1.0)
        return r

    def __radd__(self, o):
        r = Var(o + self.value)
        r._dep(self, 1.0)
        return r

    def __sub__(self, o):
        if isinstance(o, Var):
            r = Var(self.value - o.value)
            r._dep(self, 1.0)
            r._dep(o, -1.0)
            return r
        r = Var(self.value - o)
        r._dep(self, 1.0)
        return r

    def __rsub__(self, o):
        r = Var(o - self.value)
        r._dep(self, -1.0)
        return r

    def __mul__(self, o):
        if isinstance(o, Var):
            r = Var(self.value * o.value)
            r._dep(self, o.value)
            r._dep(o, self.value)
            return r
        r = Var(self.value * o)
        r._dep(self, o)
        return r

    def __rmul__(self, o):
        r = Var(o * self.value)
        r._dep(self, o)
        return r

    def __truediv__(self, o):
        if isinstance(o, Var):
            r = Var(self.value / o.value)
            r._dep(self, 1.0 / o.value)
            r._dep(o, -self.value / (o.value * o.value))
            return r
        r = Var(self.value / o)
        r._dep(self, 1.0 / o)
        return r

    def __rtruediv__(self, o):
        r = Var(o / self.value)
        r._dep(self, -o / (self.value * self.value))
        return r

    def __pow__(self, k):
        if isinstance(k, Var):
            r = Var(self.value ** k.value)
            r._dep(self, k.value * self.value ** (k.value - 1.0))
            r._dep(k, r.value * math.log(self.value))
            return r
        r = Var(self.value ** k)
        r._dep(self, k * self.value ** (k - 1))
        return r

    def __neg__(self):
        r = Var(-self.value)
        r._dep(self, -1.0)
        return r

    # ── Comparisons: on the value ─────────────────────────────────────
    def __lt__(self, o) -> bool:
        return self.value < (o.value if isinstance(o, Var) else o)

    def __gt__(self, o) -> bool:
        return self.value > (o.value if isinstance(o, Var) else o)

    def __le__(self, o) -> bool:
        return self.value <= (o.value if isinstance(o, Var) else o)

    def __ge__(self, o) -> bool:
        return self.value >= (o.value if isinstance(o, Var) else o)

    def __float__(self) -> float:
        return self.value

    def __repr__(self) -> str:
        return f"Var({self.value})"

    # ── math functions (math.sin(v) calls v.sin()) ────────────────
    def _un(self, value: float, d: float):
        r = Var(value)
        r._dep(self, d)
        return r

    def sin(self):
        return self._un(math.sin(self.value), math.cos(self.value))

    def cos(self):
        return self._un(math.cos(self.value), -math.sin(self.value))

    def tan(self):
        t = math.tan(self.value)
        return self._un(t, 1.0 + t * t)

    def exp(self):
        e = math.exp(self.value)
        return self._un(e, e)

    def log(self):
        return self._un(math.log(self.value), 1.0 / self.value)

    def sqrt(self):
        s = math.sqrt(self.value)
        return self._un(s, 0.5 / s)

    def tanh(self):
        t = math.tanh(self.value)
        return self._un(t, 1.0 - t * t)

    def fabs(self):
        return self._un(abs(self.value), 1.0 if self.value >= 0.0 else -1.0)


# ── Tensors: the same on `math` arrays ─────────────────────────────────
#
# The value is an array of dynamic rank (arrays of any shape fit in the same
# type) and each operation keeps its code and operands; `backward` applies the
# chain rule of each code. The broadcasting undone on the way back is the usual
# one in neural networks: a scalar or a row vector (the bias) added to a
# matrix.

_ADD = 1
_SUB = 2
_MUL = 3
_MATMUL = 4
_SCALE = 5
_SHIFT = 6
_SUM = 7
_MEAN = 8
_EXP = 9
_LOG = 10
_TANH = 11
_RELU = 12
_POW = 13
_SIGMOID = 14
_DIV = 15


class Tensor:
    def __init__(self, value, op: int, k: float):
        self.value = value
        self.grad = math.zeros_like(value)
        self.parents: list[Tensor] = []
        self.op = op
        self.k = k

    def _with(self, value, op: int, k: float, a, b):
        r = Tensor(value, op, k)
        r.parents.append(a)
        if b is not None:
            r.parents.append(b)
        return r

    # ── Arithmetic ────────────────────────────────────────────────────
    def __add__(self, o):
        if isinstance(o, Tensor):
            return self._with(self.value + o.value, _ADD, 0.0, self, o)
        return self._with(self.value + o, _SHIFT, 0.0, self, None)

    def __radd__(self, o):
        return self._with(self.value + o, _SHIFT, 0.0, self, None)

    def __sub__(self, o):
        if isinstance(o, Tensor):
            return self._with(self.value - o.value, _SUB, 0.0, self, o)
        return self._with(self.value - o, _SHIFT, 0.0, self, None)

    def __rsub__(self, o):
        return self._with(o - self.value, _SCALE, -1.0, self, None) + 0.0

    def __mul__(self, o):
        if isinstance(o, Tensor):
            return self._with(self.value * o.value, _MUL, 0.0, self, o)
        return self._with(self.value * o, _SCALE, o, self, None)

    def __rmul__(self, o):
        return self._with(self.value * o, _SCALE, o, self, None)

    def __truediv__(self, o):
        if isinstance(o, Tensor):
            return self._with(self.value / o.value, _DIV, 0.0, self, o)
        return self._with(self.value / o, _SCALE, 1.0 / o, self, None)

    def __neg__(self):
        return self._with(self.value * -1.0, _SCALE, -1.0, self, None)

    def __pow__(self, k):
        kf = float(k)
        return self._with(self.value ** kf, _POW, kf, self, None)

    def __matmul__(self, o):
        if isinstance(o, Tensor):
            return self._with(self.value @ o.value, _MATMUL, 0.0, self, o)
        return self._with(self.value @ o, _MATMUL, 0.0, self, _const(o))

    def __rmatmul__(self, o):
        return self._with(o @ self.value, _MATMUL, 0.0, _const(o), self)

    # ── Reducciones y funciones ────────────────────────────────────
    def sum(self):
        return self._with(math.full([], self.value.sum()), _SUM, 0.0, self, None)

    def mean(self):
        return self._with(math.full([], self.value.mean()), _MEAN, 0.0, self, None)

    def exp(self):
        return self._with(math.exp(self.value), _EXP, 0.0, self, None)

    def log(self):
        return self._with(math.log(self.value), _LOG, 0.0, self, None)

    def tanh(self):
        return self._with(math.tanh(self.value), _TANH, 0.0, self, None)

    def relu(self):
        return self._with(math.maximum(self.value, 0.0), _RELU, 0.0, self, None)

    def sigmoid(self):
        return self._with(1.0 / (1.0 + math.exp(self.value * -1.0)), _SIGMOID, 0.0, self, None)

    def __repr__(self) -> str:
        return f"Tensor({self.value})"


def _const(x) -> Tensor:
    """An array that is not differentiated, as a node of the tape."""
    return Tensor(_dyn(x), 0, 0.0)


def _dyn(x):
    """Any array as one of dynamic rank (the type tensors use)."""
    dims: list[int] = []
    for d in x.shape:
        dims.append(d)
    return x.reshape(dims)


def _unb(g, like):
    """Undo broadcasting: sum over the axes `like` did not have."""
    while g.ndim > like.ndim:
        g = g.sum(axis=0)
    return g


def _acc(t: Tensor, g) -> None:
    t.grad = t.grad + g


def _backward_tensor(y: Tensor) -> None:
    orden: list[Tensor] = []
    visto: dict[int, bool] = {}
    pila: list[Tensor] = [y]
    salida: list[bool] = [False]
    while len(pila) > 0:
        n = pila.pop()
        fuera = salida.pop()
        if fuera:
            orden.append(n)
            continue
        if id(n) in visto:
            continue
        visto[id(n)] = True
        pila.append(n)
        salida.append(True)
        for p in n.parents:
            if id(p) not in visto:
                pila.append(p)
                salida.append(False)
    y.grad = math.ones_like(y.value)
    i = len(orden) - 1
    while i >= 0:
        n = orden[i]
        g = n.grad
        if n.op == _ADD:
            _acc(n.parents[0], _unb(g, n.parents[0].value))
            _acc(n.parents[1], _unb(g, n.parents[1].value))
        elif n.op == _SUB:
            _acc(n.parents[0], _unb(g, n.parents[0].value))
            _acc(n.parents[1], _unb(g * -1.0, n.parents[1].value))
        elif n.op == _MUL:
            a = n.parents[0]
            b = n.parents[1]
            _acc(a, _unb(g * b.value, a.value))
            _acc(b, _unb(g * a.value, b.value))
        elif n.op == _DIV:
            a = n.parents[0]
            b = n.parents[1]
            _acc(a, _unb(g / b.value, a.value))
            _acc(b, _unb(g * a.value / (b.value * b.value) * -1.0, b.value))
        elif n.op == _MATMUL:
            a = n.parents[0]
            b = n.parents[1]
            _acc(a, g @ b.value.T)
            _acc(b, a.value.T @ g)
        elif n.op == _SCALE:
            _acc(n.parents[0], g * n.k)
        elif n.op == _SHIFT:
            _acc(n.parents[0], _unb(g, n.parents[0].value))
        elif n.op == _SUM:
            _acc(n.parents[0], math.zeros_like(n.parents[0].value) + g)
        elif n.op == _MEAN:
            a = n.parents[0]
            _acc(a, math.zeros_like(a.value) + g / a.value.size)
        elif n.op == _EXP:
            _acc(n.parents[0], g * n.value)
        elif n.op == _LOG:
            _acc(n.parents[0], g / n.parents[0].value)
        elif n.op == _TANH:
            _acc(n.parents[0], g * (1.0 - n.value * n.value))
        elif n.op == _RELU:
            _acc(n.parents[0], g * (n.parents[0].value > 0.0))
        elif n.op == _SIGMOID:
            _acc(n.parents[0], g * n.value * (1.0 - n.value))
        elif n.op == _POW:
            a = n.parents[0]
            _acc(a, g * n.k * a.value ** (n.k - 1.0))
        i -= 1


def leaf(x):
    """The variable to differentiate with respect to: a `Var` for a float, a
    `Tensor` for an array."""
    if isinstance(x, float):
        return Var(x)
    return Tensor(_dyn(x) * 1.0, 0, 0.0)


def backward(y, x):
    """dy/dx, with the shape of `x` (a float, or an array like `x`)."""
    if isinstance(y, Tensor):
        _backward_tensor(y)
        return x.grad
    return _backward_var(y, x)


def grad_as(orig, g):
    """The gradient with the type of the original argument: the same shape."""
    if isinstance(orig, float):
        return g
    return g.reshape(orig.shape)


def _backward_var(y, x) -> float:
    """dy/dx: the derivatives on the tape, from `y` backwards (topological
    order: each variable after every one that depends on it)."""
    if not isinstance(y, Var):
        return 0.0
    orden: list[Var] = []
    visto: dict[int, bool] = {}
    pila: list[Var] = [y]
    salida: list[bool] = [False]
    while len(pila) > 0:
        n = pila.pop()
        fuera = salida.pop()
        if fuera:
            orden.append(n)
            continue
        if id(n) in visto:
            continue
        visto[id(n)] = True
        pila.append(n)
        salida.append(True)
        for p in n.parents:
            if id(p) not in visto:
                pila.append(p)
                salida.append(False)
    y.grad = 1.0
    i = len(orden) - 1
    while i >= 0:
        n = orden[i]
        for k in range(len(n.parents)):
            n.parents[k].grad += n.grad * n.locals_[k]
        i -= 1
    return x.grad


def value_of(y):
    if isinstance(y, Var):
        return y.value
    if isinstance(y, Tensor):
        return float(y.value.sum())
    return float(y)
