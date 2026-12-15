"""A text adventure engine: rooms and exits, items with inheritance and
properties, an inventory with weight limits, a command parser with aliases,
NPCs with dialogue state, save/load through pickle, and a scripted walkthrough.
"""
import pickle
from abc import ABC, abstractmethod
from enum import Enum, auto


class Direction(Enum):
    NORTH = auto()
    SOUTH = auto()
    EAST = auto()
    WEST = auto()
    UP = auto()
    DOWN = auto()

    @property
    def opposite(self):
        return {Direction.NORTH: Direction.SOUTH, Direction.SOUTH: Direction.NORTH,
                Direction.EAST: Direction.WEST, Direction.WEST: Direction.EAST,
                Direction.UP: Direction.DOWN, Direction.DOWN: Direction.UP}[self]

    @classmethod
    def parse(cls, word):
        aliases = {"n": "north", "s": "south", "e": "east", "w": "west", "u": "up", "d": "down"}
        word = aliases.get(word, word)
        try:
            return cls[word.upper()]
        except KeyError:
            return None


class GameError(Exception):
    pass


class Thing(ABC):
    def __init__(self, name, description, weight=1):
        self.name = name
        self.description = description
        self.weight = weight

    @abstractmethod
    def use(self, game):
        ...

    def __repr__(self):
        return f"{type(self).__name__}({self.name!r})"

    def __eq__(self, other):
        return isinstance(other, Thing) and self.name == other.name

    def __hash__(self):
        return hash(self.name)


class Key(Thing):
    def __init__(self, name, opens):
        super().__init__(name, f"A key marked '{opens}'.")
        self.opens = opens

    def use(self, game):
        room = game.room
        for d, exit in room.exits.items():
            if exit.locked and exit.lock == self.opens:
                exit.locked = False
                return f"You unlock the way {d.name.lower()}."
        raise GameError("There is nothing here this key opens.")


class Lamp(Thing):
    def __init__(self):
        super().__init__("lamp", "A brass lamp.", weight=2)
        self.lit = False
        self.oil = 3

    @property
    def description(self):
        return "A brass lamp, " + ("burning." if self.lit else "dark.")

    @description.setter
    def description(self, value):
        pass

    def use(self, game):
        if self.oil == 0:
            raise GameError("The lamp is out of oil.")
        self.lit = not self.lit
        return "The lamp is now " + ("lit." if self.lit else "off.")

    def tick(self):
        if self.lit:
            self.oil -= 1
            if self.oil == 0:
                self.lit = False
                return "Your lamp sputters and goes out."
        return None


class Treasure(Thing):
    def __init__(self, name, value, weight):
        super().__init__(name, f"Something worth {value} gold.", weight)
        self.value = value

    def use(self, game):
        return f"You admire the {self.name}."


class Exit:
    def __init__(self, room, lock=None):
        self.room = room
        self.lock = lock
        self.locked = lock is not None


class Room:
    def __init__(self, name, description, dark=False):
        self.name = name
        self.description = description
        self.dark = dark
        self.exits = {}
        self.items = []
        self.npc = None

    def connect(self, direction, other, lock=None):
        self.exits[direction] = Exit(other, lock)
        other.exits[direction.opposite] = Exit(self, lock)


class Npc:
    def __init__(self, name, lines, wants=None, gift=None):
        self.name = name
        self.lines = lines
        self.state = 0
        self.wants = wants
        self.gift = gift

    def talk(self):
        line = self.lines[min(self.state, len(self.lines) - 1)]
        self.state += 1
        return f'{self.name} says: "{line}"'


class Game:
    MAX_WEIGHT = 6

    def __init__(self):
        hall = Room("Hall", "A dusty hall with a staircase.")
        cellar = Room("Cellar", "Damp stone walls.", dark=True)
        study = Room("Study", "Books everywhere.")
        vault = Room("Vault", "A small vault.")
        attic = Room("Attic", "Low beams and cobwebs.")
        hall.connect(Direction.DOWN, cellar)
        hall.connect(Direction.EAST, study)
        study.connect(Direction.NORTH, vault, lock="vault")
        hall.connect(Direction.UP, attic)
        hall.items.append(Lamp())
        cellar.items += [Key("iron key", "vault"), Treasure("coin purse", 15, 1)]
        vault.items += [Treasure("golden idol", 100, 4), Treasure("ruby", 50, 1)]
        attic.items.append(Treasure("old chest", 30, 5))
        study.npc = Npc("Librarian", ["Shh!", "The vault key is somewhere dark.", "Bring me a ruby."],
                        wants="ruby", gift=Treasure("map", 5, 0))
        self.room = hall
        self.inventory = []
        self.moves = 0
        self.score = 0

    @property
    def weight(self):
        return sum(t.weight for t in self.inventory)

    def visible(self):
        lamp = next((t for t in self.inventory if isinstance(t, Lamp)), None)
        return not self.room.dark or (lamp is not None and lamp.lit)

    def look(self):
        if not self.visible():
            return "It is pitch dark."
        lines = [f"{self.room.name}: {self.room.description}"]
        if self.room.items:
            lines.append("You see: " + ", ".join(t.name for t in self.room.items))
        if self.room.npc:
            lines.append(f"{self.room.npc.name} is here.")
        exits = sorted(d.name.lower() + (" (locked)" if e.locked else "") for d, e in self.room.exits.items())
        lines.append("Exits: " + ", ".join(exits))
        return "\n".join(lines)

    def find(self, name, where):
        for t in where:
            if t.name == name or t.name.split()[-1] == name:
                return t
        raise GameError(f"There is no {name} here.")

    def command(self, line):
        words = line.lower().split()
        if not words:
            raise GameError("Say something.")
        verb, rest = words[0], " ".join(words[1:])
        verb = {"l": "look", "i": "inventory", "get": "take", "x": "examine"}.get(verb, verb)
        if Direction.parse(verb):
            rest, verb = verb, "go"
        self.moves += 1
        handler = getattr(self, "do_" + verb, None)
        if handler is None:
            raise GameError(f"I don't know how to '{verb}'.")
        result = handler(rest)
        for t in self.inventory:
            if isinstance(t, Lamp):
                note = t.tick()
                if note:
                    result += "\n" + note
        return result

    def do_look(self, _):
        return self.look()

    def do_go(self, word):
        d = Direction.parse(word)
        if d is None or d not in self.room.exits:
            raise GameError("You can't go that way.")
        exit = self.room.exits[d]
        if exit.locked:
            raise GameError("It's locked.")
        self.room = exit.room
        return self.look()

    def do_take(self, name):
        if not self.visible():
            raise GameError("You fumble in the dark.")
        thing = self.find(name, self.room.items)
        if self.weight + thing.weight > self.MAX_WEIGHT:
            raise GameError(f"The {thing.name} is too heavy to carry with everything else.")
        self.room.items.remove(thing)
        self.inventory.append(thing)
        if isinstance(thing, Treasure):
            self.score += thing.value
        return f"Taken: {thing.name}."

    def do_drop(self, name):
        thing = self.find(name, self.inventory)
        self.inventory.remove(thing)
        self.room.items.append(thing)
        if isinstance(thing, Treasure):
            self.score -= thing.value
        return f"Dropped: {thing.name}."

    def do_use(self, name):
        return self.find(name, self.inventory).use(self)

    def do_examine(self, name):
        return self.find(name, self.inventory + self.room.items).description

    def do_inventory(self, _):
        if not self.inventory:
            return "You carry nothing."
        return "You carry: " + ", ".join(f"{t.name} ({t.weight})" for t in self.inventory) + f" [{self.weight}/{self.MAX_WEIGHT}]"

    def do_talk(self, _):
        if not self.room.npc:
            raise GameError("Nobody is here.")
        return self.room.npc.talk()

    def do_give(self, name):
        npc = self.room.npc
        if not npc:
            raise GameError("Nobody to give it to.")
        thing = self.find(name, self.inventory)
        if thing.name != npc.wants:
            raise GameError(f"{npc.name} doesn't want the {thing.name}.")
        self.inventory.remove(thing)
        self.score += 20
        gift, npc.gift = npc.gift, None
        if gift:
            self.inventory.append(gift)
            return f"{npc.name} takes the {thing.name} and gives you a {gift.name}."
        return f"{npc.name} takes the {thing.name}."

    def do_score(self, _):
        return f"Score: {self.score} in {self.moves} moves."


SCRIPT = ["look", "take lamp", "d", "take key", "use lamp", "take key", "take purse", "x key", "up", "east",
          "talk", "talk", "n", "use key", "n", "take idol", "take ruby", "drop purse", "take ruby", "i",
          "s", "give ruby", "talk", "dance", "west", "u", "take chest", "use map", "score"]


def main():
    game = Game()
    saved = None
    for k, cmd in enumerate(SCRIPT):
        if k == 12:
            saved = pickle.dumps((game.score, game.moves, [t.name for t in game.inventory]))
        try:
            out = game.command(cmd)
        except GameError as e:
            out = f"[{e}]"
        print(f"> {cmd}")
        print("  " + out.replace("\n", "\n  "))
    score, moves, names = pickle.loads(saved)
    print(f"save point: score {score}, moves {moves}, inventory {names}")
    print(sorted({t for t in game.inventory}, key=lambda t: t.name))


if __name__ == "__main__":
    main()
