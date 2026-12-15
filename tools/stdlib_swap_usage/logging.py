import io
import logging
import logging.handlers
from logging import getLogger, StreamHandler, Formatter, Filter, LogRecord, DEBUG, INFO, WARNING

buf = io.StringIO()
h = StreamHandler(buf)
h.setFormatter(Formatter("%(levelname)s:%(name)s:%(message)s"))
log = getLogger("zy.test")
log.setLevel(DEBUG)
log.propagate = False
log.addHandler(h)
log.debug("d %s", 1)
log.info("i")
log.warning("w %d", 2)
log.error("e")
print(buf.getvalue(), end="")
h.setLevel(WARNING)
log.info("hidden")
log.critical("crit")
print(buf.getvalue().splitlines()[-1])
class OnlyA(Filter):
    def filter(self, record):
        return record.getMessage().startswith("a")
h.addFilter(OnlyA())
log.error("a-kept")
log.error("b-dropped")
print(buf.getvalue().splitlines()[-1], len(buf.getvalue().splitlines()))
print(logging.getLevelName(30), logging.getLevelName("INFO"), log.isEnabledFor(DEBUG), getLogger("zy.test.child").parent is log)
r = LogRecord("n", INFO, "p.py", 3, "msg %s", ("x",), None)
print(r.getMessage(), r.levelname, Formatter("%(message)s|%(levelno)d").format(r))
try:
    1 / 0
except ZeroDivisionError:
    log.exception("boom")
print(buf.getvalue().splitlines()[-1].startswith("Traceback") or "ZeroDivisionError" in buf.getvalue())
print(logging.handlers.MemoryHandler.__name__)
