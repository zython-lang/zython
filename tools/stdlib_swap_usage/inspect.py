import inspect

print(inspect.CO_OPTIMIZED, inspect.CO_VARARGS, inspect.CO_GENERATOR, inspect.CO_COROUTINE, inspect.CO_ASYNC_GENERATOR)
print(inspect.CO_NESTED | inspect.CO_NOFREE)
print(repr(inspect.cleandoc("  first\n    second\n      third\n\n")), repr(inspect.cleandoc("\n\n\tx\n\t y")))
