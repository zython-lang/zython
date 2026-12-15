// Una extensión con la API completa de CPython (sin Py_LIMITED_API): un
// tipo estático, las macros que leen la memoria de los objetos y
// METH_FASTCALL.
#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <stddef.h>

// Suma de una lista de floats con las macros (sin llamadas por elemento).
static PyObject *suma_floats(PyObject *self, PyObject *lista) {
    if (!PyList_Check(lista)) {
        PyErr_SetString(PyExc_TypeError, "se esperaba una lista");
        return NULL;
    }
    Py_ssize_t n = PyList_GET_SIZE(lista);
    double s = 0;
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *x = PyList_GET_ITEM(lista, i);
        if (PyFloat_Check(x)) s += PyFloat_AS_DOUBLE(x);
        else s += PyFloat_AsDouble(x);
    }
    return PyFloat_FromDouble(s);
}

// METH_FASTCALL: los argumentos en un array.
static PyObject *maximo(PyObject *self, PyObject *const *args, Py_ssize_t n) {
    if (n == 0) {
        PyErr_SetString(PyExc_ValueError, "maximo() sin argumentos");
        return NULL;
    }
    PyObject *m = args[0];
    for (Py_ssize_t i = 1; i < n; i++) {
        int r = PyObject_RichCompareBool(args[i], m, Py_GT);
        if (r < 0) return NULL;
        if (r) m = args[i];
    }
    Py_INCREF(m);
    return m;
}

// Tupla con las macros: (a, b) -> (b, a).
static PyObject *intercambia(PyObject *self, PyObject *t) {
    if (!PyTuple_Check(t) || PyTuple_GET_SIZE(t) != 2) {
        PyErr_SetString(PyExc_TypeError, "se esperaba un par");
        return NULL;
    }
    PyObject *r = PyTuple_New(2);
    PyObject *a = PyTuple_GET_ITEM(t, 0), *b = PyTuple_GET_ITEM(t, 1);
    Py_INCREF(a);
    Py_INCREF(b);
    PyTuple_SET_ITEM(r, 0, b);
    PyTuple_SET_ITEM(r, 1, a);
    return r;
}

static PyObject *longitud_bytes(PyObject *self, PyObject *b) {
    if (!PyBytes_Check(b)) {
        PyErr_SetString(PyExc_TypeError, "se esperaba bytes");
        return NULL;
    }
    const char *p = PyBytes_AS_STRING(b);
    Py_ssize_t n = PyBytes_GET_SIZE(b);
    long unos = 0;
    for (Py_ssize_t i = 0; i < n; i++) unos += p[i] == '1';
    return PyLong_FromLong(unos);
}

// Un tipo estático: una progresión aritmética que se puede recorrer e
// indexar.
typedef struct {
    PyObject_HEAD
    long inicio, paso, n;
} Prog;

typedef struct {
    PyObject_HEAD
    Prog *p;
    long i;
} ProgIter;

static PyTypeObject ProgIterType;

static PyObject *prog_new(PyTypeObject *t, PyObject *args, PyObject *kw) {
    long inicio, paso, n;
    if (!PyArg_ParseTuple(args, "lll", &inicio, &paso, &n)) return NULL;
    Prog *p = (Prog *)t->tp_alloc(t, 0);
    p->inicio = inicio;
    p->paso = paso;
    p->n = n;
    return (PyObject *)p;
}
static void prog_dealloc(PyObject *o) { Py_TYPE(o)->tp_free(o); }
static Py_ssize_t prog_len(PyObject *o) { return ((Prog *)o)->n; }
static PyObject *prog_item(PyObject *o, Py_ssize_t i) {
    Prog *p = (Prog *)o;
    if (i < 0 || i >= p->n) {
        PyErr_SetString(PyExc_IndexError, "fuera de la progresión");
        return NULL;
    }
    return PyLong_FromLong(p->inicio + i * p->paso);
}
static PyObject *prog_iter(PyObject *o) {
    ProgIter *it = PyObject_New(ProgIter, &ProgIterType);
    Py_INCREF(o);
    it->p = (Prog *)o;
    it->i = 0;
    return (PyObject *)it;
}
static PyObject *prog_repr(PyObject *o) {
    Prog *p = (Prog *)o;
    return PyUnicode_FromFormat("Prog(%ld, %ld, %ld)", p->inicio, p->paso, p->n);
}
static PyObject *prog_suma(PyObject *o, PyObject *noargs) {
    Prog *p = (Prog *)o;
    long s = 0;
    for (long i = 0; i < p->n; i++) s += p->inicio + i * p->paso;
    return PyLong_FromLong(s);
}
static PyObject *iter_next(PyObject *o) {
    ProgIter *it = (ProgIter *)o;
    if (it->i >= it->p->n) return NULL;
    return PyLong_FromLong(it->p->inicio + (it->i++) * it->p->paso);
}
static void iter_dealloc(PyObject *o) {
    Py_DECREF((PyObject *)((ProgIter *)o)->p);
    PyObject_Free(o);
}

static PySequenceMethods prog_seq = {
    .sq_length = prog_len,
    .sq_item = prog_item,
};
static PyMethodDef prog_metodos[] = {
    {"suma", prog_suma, METH_NOARGS, ""},
    {NULL},
};
static PyMemberDef prog_miembros[] = {
    {"paso", Py_T_LONG, offsetof(Prog, paso), Py_READONLY, ""},
    {NULL},
};
static PyTypeObject ProgType = {
    PyVarObject_HEAD_INIT(NULL, 0)
    .tp_name = "rapido.Prog",
    .tp_basicsize = sizeof(Prog),
    .tp_dealloc = prog_dealloc,
    .tp_repr = prog_repr,
    .tp_as_sequence = &prog_seq,
    .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_iter = prog_iter,
    .tp_methods = prog_metodos,
    .tp_members = prog_miembros,
    .tp_new = prog_new,
};
static PyTypeObject ProgIterType = {
    PyVarObject_HEAD_INIT(NULL, 0)
    .tp_name = "rapido.ProgIter",
    .tp_basicsize = sizeof(ProgIter),
    .tp_dealloc = iter_dealloc,
    .tp_flags = Py_TPFLAGS_DEFAULT,
    .tp_iternext = iter_next,
};

static PyMethodDef funciones[] = {
    {"suma_floats", suma_floats, METH_O, ""},
    {"maximo", (PyCFunction)(void (*)(void))maximo, METH_FASTCALL, ""},
    {"intercambia", intercambia, METH_O, ""},
    {"longitud_bytes", longitud_bytes, METH_O, ""},
    {NULL},
};

static struct PyModuleDef modulo = {PyModuleDef_HEAD_INIT, "rapido", NULL, -1, funciones};

PyMODINIT_FUNC PyInit_rapido(void) {
    if (PyType_Ready(&ProgType) < 0 || PyType_Ready(&ProgIterType) < 0) return NULL;
    PyObject *m = PyModule_Create(&modulo);
    Py_INCREF(&ProgType);
    PyModule_AddObject(m, "Prog", (PyObject *)&ProgType);
    return m;
}
