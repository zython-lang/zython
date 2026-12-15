import annotationlib


def f(a: int, b: "str" = "x") -> list:
    return [a, b]


print(annotationlib.Format.VALUE.name, annotationlib.Format.FORWARDREF.value)
ann = annotationlib.get_annotations(f)
print(sorted(ann), ann["a"] is int)
print(annotationlib.get_annotations(f, format=annotationlib.Format.STRING))
