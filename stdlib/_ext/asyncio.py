"""asyncio: what is written in Python (the rest is native, over fibers)."""

import asyncio


class TaskGroup:
    """Tasks that end together (`async with asyncio.TaskGroup() as tg`):
    leaving the block waits for every task made with `tg.create_task`; the
    first that fails cancels the rest, and the errors are raised together in
    an ExceptionGroup, as CPython's asyncio.TaskGroup."""

    def __init__(self):
        self._tasks = []
        self._entered = False
        self._exiting = False
        self._aborting = False

    def __repr__(self):
        info = [""]
        if self._tasks:
            info.append(f"tasks={len(self._tasks)}")
        if self._aborting:
            info.append("cancelling")
        elif self._entered:
            info.append("entered")
        return f"<TaskGroup{' '.join(info)}>"

    async def __aenter__(self):
        if self._entered:
            raise RuntimeError(f"TaskGroup {self!r} has already been entered")
        self._entered = True
        return self

    def create_task(self, coro, *, name=None, context=None):
        if not self._entered:
            raise RuntimeError(f"TaskGroup {self!r} has not been entered")
        if self._exiting and not self._tasks:
            raise RuntimeError(f"TaskGroup {self!r} is finished")
        if self._aborting:
            raise RuntimeError(f"TaskGroup {self!r} is shutting down")
        task = asyncio.create_task(coro)
        if name is not None:
            task.set_name(name)
        self._tasks.append(task)
        return task

    async def __aexit__(self, et, exc, tb):
        self._exiting = True
        errors = []
        if exc is not None and not isinstance(exc, asyncio.CancelledError):
            errors.append(exc)
            self._aborting = True
        i = 0
        while i < len(self._tasks):
            task = self._tasks[i]
            i += 1
            if self._aborting and not task.done():
                task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
            except Exception as e:
                errors.append(e)
                self._aborting = True
        self._tasks = []
        if errors:
            raise BaseExceptionGroup("unhandled errors in a TaskGroup", errors)
        return False
