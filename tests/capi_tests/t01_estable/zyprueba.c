// Una extensión de CPython escrita contra la ABI estable (Py_LIMITED_API):
// la carga un programa Zython igual que CPython (`import zyprueba`).
#define Py_LIMITED_API 0x030c0000
#include <Python.h>

static PyObject *suma(PyObject *self, PyObject *args) {
    long a, b;
    if (!PyArg_ParseTuple(args, "ll", &a, &b)) return NULL;
    return PyLong_FromLong(a + b);
}

static PyObject *saluda(PyObject *self, PyObject *arg) {
    const char *nombre = PyUnicode_AsUTF8AndSize(arg, NULL);
    if (!nombre) return NULL;
    return PyUnicode_FromFormat("hola, %s", nombre);
}

static PyObject *media(PyObject *self, PyObject *arg) {
    if (!PyList_Check(arg)) {
        PyErr_SetString(PyExc_TypeError, "media() espera una lista");
        return NULL;
    }
    Py_ssize_t n = PyList_Size(arg);
    if (n == 0) {
        PyErr_SetString(PyExc_ValueError, "lista vacía");
        return NULL;
    }
    double s = 0;
    for (Py_ssize_t i = 0; i < n; i++) {
        double v = PyFloat_AsDouble(PyList_GetItem(arg, i));
        if (v == -1.0 && PyErr_Occurred()) return NULL;
        s += v;
    }
    return PyFloat_FromDouble(s / (double)n);
}

static PyObject *divmod_(PyObject *self, PyObject *args) {
    long a, b;
    if (!PyArg_ParseTuple(args, "ll:divmod_", &a, &b)) return NULL;
    if (b == 0) {
        PyErr_SetString(PyExc_ZeroDivisionError, "división entre cero");
        return NULL;
    }
    return Py_BuildValue("(ll)", a / b, a % b);
}

static PyObject *cuenta(PyObject *self, PyObject *arg) {
    // Cuántas veces aparece cada palabra de un texto: un dict.
    PyObject *d = PyDict_New();
    PyObject *partes = PyUnicode_Split(arg, NULL, -1);
    if (!partes) return NULL;
    Py_ssize_t n = PyList_Size(partes);
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *w = PyList_GetItem(partes, i);
        PyObject *c = PyDict_GetItem(d, w);
        long v = c ? PyLong_AsLong(c) : 0;
        PyObject *nv = PyLong_FromLong(v + 1);
        PyDict_SetItem(d, w, nv);
        Py_DECREF(nv);
    }
    Py_DECREF(partes);
    return d;
}

static PyObject *nada(PyObject *self, PyObject *noargs) {
    Py_RETURN_NONE;
}

static PyObject *opciones(PyObject *self, PyObject *args, PyObject *kw) {
    static char *nombres[] = {"x", "veces", "sep", NULL};
    const char *x;
    int veces = 2;
    const char *sep = "-";
    if (!PyArg_ParseTupleAndKeywords(args, kw, "s|is", nombres, &x, &veces, &sep)) return NULL;
    PyObject *l = PyList_New(0);
    for (int i = 0; i < veces; i++) {
        PyObject *s = PyUnicode_FromString(x);
        PyList_Append(l, s);
        Py_DECREF(s);
    }
    PyObject *sepo = PyUnicode_FromString(sep);
    PyObject *r = PyUnicode_Join(sepo, l);
    Py_DECREF(sepo);
    Py_DECREF(l);
    return r;
}

static PyMethodDef metodos[] = {
    {"suma", suma, METH_VARARGS, "a + b"},
    {"saluda", saluda, METH_O, "saludo"},
    {"media", media, METH_O, "media de una lista"},
    {"divmod_", divmod_, METH_VARARGS, "cociente y resto"},
    {"cuenta", cuenta, METH_O, "cuenta palabras"},
    {"nada", nada, METH_NOARGS, "None"},
    {"opciones", (PyCFunction)(void (*)(void))opciones, METH_VARARGS | METH_KEYWORDS, "argumentos por nombre"},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef modulo = {
    PyModuleDef_HEAD_INIT, "zyprueba", "Extensión de prueba", -1, metodos,
};

PyMODINIT_FUNC PyInit_zyprueba(void) {
    PyObject *m = PyModule_Create(&modulo);
    if (!m) return NULL;
    PyModule_AddIntConstant(m, "VERSION", 3);
    PyModule_AddStringConstant(m, "NOMBRE", "prueba");
    return m;
}
