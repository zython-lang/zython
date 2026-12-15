# collections.abc: built-in types as virtual subclasses of the ABCs.
from collections.abc import Mapping, MutableMapping, Sequence, MutableSequence, Iterable, Sized, Container, Hashable, Set, Callable, Iterator
print(isinstance({}, Mapping), isinstance({}, MutableMapping), isinstance([], Sequence), isinstance((1,), Sequence), isinstance("s", Sequence))
print(isinstance([], MutableSequence), isinstance((1,), MutableSequence), isinstance(3, Iterable), isinstance("x", Iterable), isinstance({1}, Set))
print(isinstance([], Hashable), isinstance(1, Hashable), isinstance(len, Callable), isinstance(iter([1]), Iterator), isinstance({}, Sized), isinstance(5, Container))
