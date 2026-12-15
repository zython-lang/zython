import typing
from typing import List, Dict, Optional, Union, Tuple, Callable, TypeVar, Generic, NamedTuple, TypedDict, Protocol, Literal, Any, cast, get_type_hints, NewType, Final, ClassVar

T = TypeVar("T")
class Box(Generic[T]):
    def __init__(self, v: T):
        self.v = v
print(Box(3).v, Box[int].__origin__.__name__, T.__name__)
class Pt(NamedTuple):
    x: int
    y: int = 0
print(Pt(1), Pt(1)._asdict(), Pt._fields)
class TD(TypedDict):
    a: int
    b: str
print(TD(a=1, b="s"), TD.__annotations__)
def f(a: int, b: str = "x") -> Optional[List[int]]:
    return None
print(get_type_hints(f))
print(Optional[int], Union[int, str], List[int], Dict[str, int], Tuple[int, ...], Callable[[int], str])
print(Literal["a", 1], cast(int, "x"), typing.get_origin(List[int]), typing.get_args(Dict[str, int]))
UserId = NewType("UserId", int)
print(UserId(5), UserId.__name__)
class Proto(Protocol):
    def m(self) -> int: ...
print(typing.runtime_checkable(Proto) is Proto, typing.TYPE_CHECKING, typing.Any)
print(typing.Union[int, None] == Optional[int], typing.overload.__name__, Final, ClassVar[int])
