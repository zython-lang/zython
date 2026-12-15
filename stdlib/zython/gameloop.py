"""zython.gameloop — fixed-timestep game loop and per-frame bump arena.

Designed so simulation and rendering hot paths can run at a fixed timestep
without triggering GC pauses, resetting per-frame scratch buffers in O(1).
"""

import time


class FrameStats:
    """Timing statistics returned by each `FixedLoop.step`."""

    def __init__(self, dt, steps, alpha, fps, frame_index):
        self.dt = dt
        self.steps = steps
        self.alpha = alpha
        self.fps = fps
        self.frame_index = frame_index


class FrameArena:
    """Pre-allocated O(1) bump-pointer scratch arena reset each frame.

    Allocates sub-ranges inside pre-reserved byte/int/float backing buffers so
    per-frame temporary geometry, particles, or command lists do zero heap
    allocations on the hot path.
    """

    def __init__(self, byte_capacity=65536, float_capacity=4096, int_capacity=4096):
        self.bytes_buf = bytearray(byte_capacity)
        self.byte_cap = byte_capacity
        self.byte_top = 0
        self.floats_buf = [0.0] * float_capacity
        self.float_cap = float_capacity
        self.float_top = 0
        self.ints_buf = [0] * int_capacity
        self.int_cap = int_capacity
        self.int_top = 0

    def reset(self):
        """Rewind all bump cursors to 0 in O(1)."""
        self.byte_top = 0
        self.float_top = 0
        self.int_top = 0

    def mark(self):
        """Save the current cursors for scoped restoration."""
        return (self.byte_top, self.float_top, self.int_top)

    def restore(self, saved):
        """Restore cursors captured by `mark()`."""
        self.byte_top = saved[0]
        self.float_top = saved[1]
        self.int_top = saved[2]

    def alloc_bytes(self, n, align=8):
        """Reserve `n` aligned bytes and return the starting offset into `bytes_buf`."""
        mask = align - 1
        start = (self.byte_top + mask) & (~mask)
        end = start + n
        if end > self.byte_cap:
            raise MemoryError("FrameArena byte capacity exceeded")
        self.byte_top = end
        return start

    def alloc_floats(self, n):
        """Reserve `n` float slots and return `(start, end)` in `floats_buf`."""
        start = self.float_top
        end = start + n
        if end > self.float_cap:
            raise MemoryError("FrameArena float capacity exceeded")
        self.float_top = end
        return (start, end)

    def alloc_ints(self, n):
        """Reserve `n` int slots and return `(start, end)` in `ints_buf`."""
        start = self.int_top
        end = start + n
        if end > self.int_cap:
            raise MemoryError("FrameArena int capacity exceeded")
        self.int_top = end
        return (start, end)

    def bytes_used(self):
        return self.byte_top


class FixedLoop:
    """Fixed-timestep accumulator game loop with interpolation alpha.

    Follows the classic semi-fixed accumulator pattern:
    - Clamps incoming frame delta to `max_frame_dt` to prevent spiral-of-death.
    - Runs 0..`max_steps` deterministic `update_fn(fixed_dt)` ticks.
    - Invokes `render_fn(alpha)` with interpolation factor `alpha in [0, 1)`.
    - Resets the optional `FrameArena` at the start of every frame.
    """

    def __init__(self, fixed_dt=1.0 / 60.0, max_frame_dt=0.25, max_steps=8, arena=None):
        self.fixed_dt = float(fixed_dt)
        self.max_frame_dt = float(max_frame_dt)
        self.max_steps = int(max_steps)
        self.arena = arena
        self.accumulator = 0.0
        self.last_time = -1.0
        self.frame_index = 0
        self.sim_time = 0.0
        self.running = False

    def reset(self, now=-1.0):
        self.accumulator = 0.0
        self.last_time = now
        self.frame_index = 0
        self.sim_time = 0.0

    def step(self, now, update_fn, render_fn=None):
        """Advance the loop to wall-clock timestamp `now` (seconds)."""
        if self.arena is not None:
            self.arena.reset()
        if self.last_time < 0.0:
            self.last_time = now
            dt = self.fixed_dt
        else:
            dt = now - self.last_time
            self.last_time = now
        if dt < 0.0:
            dt = 0.0
        if dt > self.max_frame_dt:
            dt = self.max_frame_dt
        self.accumulator += dt
        steps = 0
        while self.accumulator >= self.fixed_dt and steps < self.max_steps:
            update_fn(self.fixed_dt)
            self.accumulator -= self.fixed_dt
            self.sim_time += self.fixed_dt
            steps += 1
        if steps >= self.max_steps and self.accumulator > self.fixed_dt:
            self.accumulator = self.fixed_dt * 0.5
        alpha = self.accumulator / self.fixed_dt if self.fixed_dt > 0.0 else 0.0
        if render_fn is not None:
            render_fn(alpha)
        fps = (1.0 / dt) if dt > 1e-9 else 0.0
        self.frame_index += 1
        return FrameStats(dt, steps, alpha, fps, self.frame_index)

    def run(self, update_fn, render_fn=None, max_frames=0, sleep_slack=False):
        """Run the loop using `time.perf_counter()` until stopped or `max_frames` reached."""
        self.running = True
        self.reset(time.perf_counter())
        stats = None
        while self.running:
            now = time.perf_counter()
            stats = self.step(now, update_fn, render_fn)
            if max_frames > 0 and self.frame_index >= max_frames:
                break
            if sleep_slack:
                rem = self.fixed_dt - (time.perf_counter() - now)
                if rem > 0.001:
                    time.sleep(rem * 0.5)
        self.running = False
        return stats

    def stop(self):
        self.running = False
