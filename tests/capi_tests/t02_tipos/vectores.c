// Un tipo definido por la extensión (PyType_FromSpec, ABI estable):
// campos, métodos, repr, suma, comparación y una propiedad.
#define Py_LIMITED_API 0x030c0000
#include <Python.h>
#include <math.h>
#include <stdio.h>
#include <stddef.h>

typedef struct {
    PyObject_HEAD
    double x, y;
} Vector;

static PyObject *VectorType;

static PyObject *vector_new(PyTypeObject *t, PyObject *args, PyObject *kw) {
    double x = 0, y = 0;
    static char *nombres[] = {"x", "y", NULL};
    if (!PyArg_ParseTupleAndKeywords(args, kw, "|dd", nombres, &x, &y)) return NULL;
    allocfunc alloc = (allocfunc)PyType_GetSlot(t, Py_tp_alloc);
    Vector *v = (Vector *)alloc(t, 0);
    if (!v) return NULL;
    v->x = x;
    v->y = y;
    return (PyObject *)v;
}

static void vector_dealloc(PyObject *self) {
    PyTypeObject *t = Py_TYPE(self);
    freefunc f = (freefunc)PyType_GetSlot(t, Py_tp_free);
    f(self);
}

static PyObject *nuevo(double x, double y) {
    PyObject *args = Py_BuildValue("(dd)", x, y);
    PyObject *v = PyObject_CallObject(VectorType, args);
    Py_DECREF(args);
    return v;
}

static PyObject *vector_norma(PyObject *self, PyObject *noargs) {
    Vector *v = (Vector *)self;
    return PyFloat_FromDouble(sqrt(v->x * v->x + v->y * v->y));
}

static PyObject *vector_escala(PyObject *self, PyObject *arg) {
    double k = PyFloat_AsDouble(arg);
    if (k == -1.0 && PyErr_Occurred()) return NULL;
    Vector *v = (Vector *)self;
    return nuevo(v->x * k, v->y * k);
}

static PyObject *vector_repr(PyObject *self) {
    Vector *v = (Vector *)self;
    char buf[128];
    snprintf(buf, sizeof buf, "Vector(%g, %g)", v->x, v->y);
    return PyUnicode_FromString(buf);
}

static PyObject *vector_add(PyObject *a, PyObject *b) {
    if (!PyObject_TypeCheck(a, (PyTypeObject *)VectorType) || !PyObject_TypeCheck(b, (PyTypeObject *)VectorType)) {
        Py_RETURN_NOTIMPLEMENTED;
    }
    Vector *u = (Vector *)a, *v = (Vector *)b;
    return nuevo(u->x + v->x, u->y + v->y);
}

static PyObject *vector_cmp(PyObject *a, PyObject *b, int op) {
    if (!PyObject_TypeCheck(b, (PyTypeObject *)VectorType)) Py_RETURN_NOTIMPLEMENTED;
    Vector *u = (Vector *)a, *v = (Vector *)b;
    int igual = u->x == v->x && u->y == v->y;
    if (op == Py_EQ) return PyBool_FromLong(igual);
    if (op == Py_NE) return PyBool_FromLong(!igual);
    Py_RETURN_NOTIMPLEMENTED;
}

static PyObject *vector_get_angulo(PyObject *self, void *closure) {
    Vector *v = (Vector *)self;
    return PyFloat_FromDouble(atan2(v->y, v->x));
}

static PyMemberDef miembros[] = {
    {"x", Py_T_DOUBLE, offsetof(Vector, x), 0, "x"},
    {"y", Py_T_DOUBLE, offsetof(Vector, y), 0, "y"},
    {NULL},
};

static PyMethodDef metodos_vector[] = {
    {"norma", vector_norma, METH_NOARGS, "longitud"},
    {"escala", vector_escala, METH_O, "producto por un número"},
    {NULL},
};

static PyGetSetDef propiedades[] = {
    {"angulo", vector_get_angulo, NULL, "ángulo", NULL},
    {NULL},
};

static PyType_Slot ranuras[] = {
    {Py_tp_new, vector_new},
    {Py_tp_dealloc, vector_dealloc},
    {Py_tp_repr, vector_repr},
    {Py_tp_members, miembros},
    {Py_tp_methods, metodos_vector},
    {Py_tp_getset, propiedades},
    {Py_nb_add, vector_add},
    {Py_tp_richcompare, vector_cmp},
    {0, NULL},
};

static PyType_Spec especificacion = {
    "vectores.Vector", sizeof(Vector), 0, Py_TPFLAGS_DEFAULT, ranuras,
};

static PyObject *suma_normas(PyObject *self, PyObject *lista) {
    Py_ssize_t n = PyList_Size(lista);
    double s = 0;
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *v = PyList_GetItem(lista, i);
        if (!PyObject_TypeCheck(v, (PyTypeObject *)VectorType)) {
            PyErr_SetString(PyExc_TypeError, "se esperaba una lista de Vector");
            return NULL;
        }
        Vector *w = (Vector *)v;
        s += sqrt(w->x * w->x + w->y * w->y);
    }
    return PyFloat_FromDouble(s);
}

static PyMethodDef funciones[] = {
    {"suma_normas", suma_normas, METH_O, ""},
    {NULL},
};

static int exec_modulo(PyObject *m) {
    VectorType = PyType_FromSpec(&especificacion);
    if (!VectorType) return -1;
    return PyModule_AddObjectRef(m, "Vector", VectorType);
}

static PyModuleDef_Slot ranuras_modulo[] = {
    {Py_mod_exec, exec_modulo},
    {0, NULL},
};

static struct PyModuleDef modulo = {
    PyModuleDef_HEAD_INIT, "vectores", NULL, 0, funciones, ranuras_modulo,
};

PyMODINIT_FUNC PyInit_vectores(void) {
    return PyModuleDef_Init(&modulo);
}
