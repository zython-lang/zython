"""A counter and a task list in the browser, written in Python.

    zy build app.py --target web
    python3 -m http.server -d zy-out/web 8000

The page's buttons call web_event(code) with the code that listen() registered;
the state lives in Python and the page is rewritten from here.
"""
import web

ADD = 1
SUB = 2
NEW_TASK = 3
CLEAR_DONE = 4
TOGGLE_BASE = 100     # 100 + i: toggle task i


class State:
    def __init__(self):
        self.count = 0
        self.tasks: list[str] = []
        self.done: list[bool] = []


state = State()


def render():
    web.set_text("count", str(state.count))
    rows = []
    for i in range(len(state.tasks)):
        mark = "done" if state.done[i] else ""
        rows.append("<li class='" + mark + "' id='t" + str(i) + "'>" + state.tasks[i] + "</li>")
    web.set_html("list", "".join(rows))
    for i in range(len(state.tasks)):
        web.listen("t" + str(i), "click", TOGGLE_BASE + i)
    pending = 0
    for d in state.done:
        if not d:
            pending += 1
    web.set_text("summary", str(pending) + " pending of " + str(len(state.tasks)))


def web_event(code: int) -> None:
    "export: web_event"
    if code == ADD:
        state.count += 1
    elif code == SUB:
        state.count -= 1
    elif code == NEW_TASK:
        n = len(state.tasks) + 1
        state.tasks.append("Task " + str(n) + " (counter at " + str(state.count) + ")")
        state.done.append(False)
    elif code == CLEAR_DONE:
        keep: list[str] = []
        keep_done: list[bool] = []
        for i in range(len(state.tasks)):
            if not state.done[i]:
                keep.append(state.tasks[i])
                keep_done.append(False)
        state.tasks = keep
        state.done = keep_done
    elif code >= TOGGLE_BASE:
        i = code - TOGGLE_BASE
        if i < len(state.done):
            state.done[i] = not state.done[i]
    render()


def main():
    web.listen("add", "click", ADD)
    web.listen("sub", "click", SUB)
    web.listen("new", "click", NEW_TASK)
    web.listen("clear", "click", CLEAR_DONE)
    render()
    web.log("tasks: ready")


main()
