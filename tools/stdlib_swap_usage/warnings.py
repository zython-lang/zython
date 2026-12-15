import warnings

with warnings.catch_warnings(record=True) as w:
    warnings.simplefilter("always")
    warnings.warn("careful", UserWarning)
    warnings.warn("old", DeprecationWarning)
print(len(w), [x.category.__name__ for x in w], str(w[0].message))
with warnings.catch_warnings():
    warnings.simplefilter("error")
    try:
        warnings.warn("boom")
    except UserWarning as ex:
        print("raised", ex)
print(warnings.formatwarning("m", UserWarning, "f.py", 3, "").strip())
