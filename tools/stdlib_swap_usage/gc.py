import gc

print(gc.isenabled())
gc.disable()
print(gc.isenabled())
gc.enable()
print(isinstance(gc.collect(), int), len(gc.get_threshold()))
print(isinstance(gc.get_count(), tuple))
