import graphlib
from graphlib import TopologicalSorter, CycleError

ts = TopologicalSorter({"d": {"b", "c"}, "b": {"a"}, "c": {"a"}})
print(list(ts.static_order()) == ["a", "b", "c", "d"] or list(ts.static_order()) == ["a", "c", "b", "d"])
ts2 = TopologicalSorter()
ts2.add("x", "y", "z")
ts2.prepare()
print(sorted(ts2.get_ready()))
ts2.done("y")
print(ts2.is_active(), ts2.get_ready())
ts2.done("z")
print(ts2.get_ready(), ts2.is_active())
ts2.done("x")
print(ts2.is_active())
try:
    c = TopologicalSorter({"a": {"b"}, "b": {"a"}})
    c.prepare()
except CycleError as e:
    print("CycleError", sorted(e.args[1])[:2])
