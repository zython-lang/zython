"""importlib.metadata: the metadata of the packages `zy add` installed
(their `*.dist-info/METADATA` in `zy_packages/`)."""
import os


class PackageNotFoundError(ModuleNotFoundError):
    """No installed package of that name."""

    def __init__(self, name):
        super().__init__("No package metadata was found for " + name)
        self.name = name


def _normalize(name):
    out = []
    dash = False
    for ch in name:
        if ch in "-_.":
            if not dash:
                out.append("-")
            dash = True
            continue
        dash = False
        out.append(ch.lower())
    return "".join(out)


def _metadata_text(name):
    want = _normalize(name)
    for root in ("zy_packages",):
        if not os.path.isdir(root):
            continue
        for entry in os.listdir(root):
            if not entry.endswith(".dist-info"):
                continue
            dash = entry.find("-")
            if dash < 0 or _normalize(entry[:dash]) != want:
                continue
            path = os.path.join(root, entry, "METADATA")
            if os.path.exists(path):
                with open(path) as f:
                    return f.read()
    raise PackageNotFoundError(name)


def metadata(name):
    """The package's metadata fields (`Name`, `Version`, `Summary`...)."""
    fields = {}
    for line in _metadata_text(name).split("\n"):
        if line == "":
            break
        colon = line.find(": ")
        if colon > 0 and line[:colon] not in fields:
            fields[line[:colon]] = line[colon + 2:]
    return fields


def version(name):
    """The installed version of the package."""
    return metadata(name).get("Version", "")
