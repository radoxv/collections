# Module `collections.queue` (Layer 1 — P0)

`import collections.queue`

Strict separation per Design Standard 0.2 Section 05 between local bounded
`Ring[T]` and concurrent bounded queues (`Queue[T]`, `SpscQueue[T]`,
`MpscQueue[T]`). Runtime dependencies: `memory`, `base.errors`, `base.context`,
`base.resources`, `sync`, `sync.stdatomic`, `time`.

## Error Codes (`20200..20299`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20201` | `.invalid_input` | Non-positive capacity, invalid cache-line padding, or overflow |
| `err_uninitialized` | `20202` | `.invalid_input` | Operation called on zero-value or destroyed ring/queue |
| `err_full` | `20203` | `.limit_exceeded` | Local `Ring.push` failed because ring is at capacity |
| `err_closed` | `20204` | `.closed` | Push on closed concurrent queue, or pop on closed AND drained queue |
| `err_canceled` | `20205` | `.canceled` | Blocking `Queue.push`/`pop` interrupted by `base.context.Context` cancellation |
| `err_deadline_exceeded` | `20206` | `.timeout` | Blocking `Queue.push`/`pop` expired `base.context.Context` monotonic deadline |
| `err_overflow` | `20207` | `.invalid_input` | Backing buffer size overflow or lock-free queue sequence exhaustion |
| `err_budget_exceeded` | `20208` | `.limit_exceeded` | Optional `resources.Budget` denied allocation |
| `err_invalid_context` | `20209` | `.invalid_input` | Blocking `Queue.push`/`pop` called with uninitialized `base.context.Context{}` |
| `err_context_callbacks_full` | `20210` | `.limit_exceeded` | `ctx.on_cancel` rejected registration because context callback capacity is full |

## Public Types & API

### Local Bounded `Ring[T]`
Single-owner, non-thread-safe, fixed-capacity FIFO ring buffer. Supports
arbitrary positive capacities (including non-power-of-two). **No silent
overwrite**, **no `close()`**, **no context**, **zero backing-store allocations
on the hot success path after construction** (full `push` boxes a
`StructuredError`; check `is_full()` or use `try_push` for zero-allocation full
handling).
- `pub struct RingConfig { pub: capacity int; zero_on_clear bool }` (`capacity >= 1`)
- `pub fn new_ring[T](capacity int) !Ring[T]` — constructs ring with `zero_on_clear: false`.
- `pub fn new_ring_with_config[T](cfg RingConfig) !Ring[T]`
- `pub fn new_ring_with_budget[T](cfg RingConfig, mut budget resources.Budget) !Ring[T]`
- `pub fn (mut r Ring[T]) push(value T) !` — O(1); fails atomically with `err_full` when full.
- `pub fn (mut r Ring[T]) try_push(value T) !bool` — O(1); returns `false` when full (0 allocations), `err_uninitialized` on zero value.
- `pub fn (mut r Ring[T]) pop() ?T` — O(1); removes oldest element or returns `none` when empty/uninitialized.
- `pub fn (r &Ring[T]) peek() ?T` — O(1); inspects oldest element without consuming, or `none`.
- `pub fn (r &Ring[T]) iter() RingIter[T]` — native `next() ?T` FIFO iterator (invalidated on mutation/destroy).
- `pub fn (r &Ring[T]) len() int`, `cap() int`, `is_empty() bool`, `is_full() bool`, `is_initialized() bool`
- `pub fn (mut r Ring[T]) clear()`, `pub fn (mut r Ring[T]) destroy()`

### Concurrent Bounded `Queue[T]`
Multi-producer / multi-consumer thread-safe bounded FIFO queue backed by
ref-counted shared heap state (`&sync.Mutex` + per-waiter semaphores).
Integrates cooperatively with `base.context.Context` (no hidden background
threads). Target: 0 races under `make tsan` and 0 leaks under `make lsan`.
- `pub struct QueueConfig { pub: capacity int; zero_on_pop bool }` (`capacity >= 1`)
- `pub fn new_queue[T](cfg QueueConfig) !Queue[T]`
- `pub fn (q &Queue[T]) clone_handle() !Queue[T]` — increments shared `ref_count` (source handle must remain live during call) so another thread can own an independent handle and call `destroy()`.
- `pub fn (mut q Queue[T]) try_push(value T) !bool` — non-waiting; `true` if enqueued, `false` if temporarily full, `err_closed` if closed, `err_uninitialized` on zero value.
- `pub fn (mut q Queue[T]) try_pop() !(T, bool)` — non-waiting; `(val, true)` if popped, `(T{}, false)` if temporarily empty while open, `err_closed` if closed AND drained, `err_uninitialized` on zero value.
- `pub fn (mut q Queue[T]) push(mut ctx bctx.Context, value T) !` — waits until space opens, queue closes (`err_closed`), or `ctx` cancels (`err_canceled`) / deadline expires (`err_deadline_exceeded`). Rejects uninitialized `ctx` (`err_invalid_context`) or full callback table (`err_context_callbacks_full`). Registers/unregisters `ctx.on_cancel` outside the queue mutex. State unchanged on error.
- `pub fn (mut q Queue[T]) pop(mut ctx bctx.Context) !T` — waits until item arrives, queue closes and drains (`err_closed`), or `ctx` cancels (`err_canceled`) / deadline expires (`err_deadline_exceeded`). Same context validation and lock-free registration protocol as `push`.
- `pub fn (mut q Queue[T]) close()` — monotonic, idempotent; wakes all blocked waiters immediately; existing items remain drainable in FIFO order.
- `pub fn (q &Queue[T]) len() int`, `cap() int`, `is_closed() bool`
- `pub fn (mut q Queue[T]) destroy()` — idempotent; decrements `ref_count` and frees state when last handle is destroyed.

### Lock-Free Bounded `SpscQueue[T]`
Single-producer / single-consumer bounded FIFO ring using `sync.stdatomic`
acquire/release publication and cache-line-separated head/tail indices.
**Close linearization:** `close()` atomically sets bit 63 (`closed_bit`) on
`enqueue_pos` (safe from either producer or consumer), fixing `close_frontier`.
No `try_push` started after `close()` returns can succeed (`err_closed`); every
push admitted before `close()` remains drainable (`try_pop()` returns `(T{}, false)`
if an overlapping producer has not yet published, and `err_closed` strictly
when closed AND `dequeue_pos == close_frontier`).
**Precondition:** at most one thread calls `try_push` and at most one thread
calls `try_pop` concurrently. Ref-counted handles (`clone_handle()` / `destroy()`).
- `pub struct SpscConfig { pub: capacity int; cache_line_bytes int }` (`capacity >= 1`, `cache_line_bytes` power of two `>= 64`)
- `pub fn new_spsc[T](cfg SpscConfig) !SpscQueue[T]`
- `pub fn (q &SpscQueue[T]) clone_handle() !SpscQueue[T]`
- `pub fn (mut q SpscQueue[T]) try_push(value T) !bool` — `true` accepted, `false` full, `err_closed` if closed.
- `pub fn (mut q SpscQueue[T]) try_pop() !(T, bool)` — `(val, true)` popped, `(T{}, false)` empty or in-flight publication hole, `err_closed` when closed and drained (`dequeue_pos == close_frontier`).
- `pub fn (mut q SpscQueue[T]) close()`, `is_closed() bool`, `len() int`, `cap() int`, `destroy()`

### Atomic-Publication Bounded `MpscQueue[T]`
Multi-producer / single-consumer bounded ring using 2-phase Vyukov per-slot
atomic sequence publication (`2*pos` = free for ticket `pos`, `2*pos + 1` =
published for ticket `pos`, consumer releases to `2*(pos + cap)` — collision-free
for all `capacity >= 1`, including `capacity == 1`) and linearizable
`closed_bit` / `close_frontier` in `enqueue_pos`. Per-producer FIFO order
preserved.
**Close linearization:** `close()` atomically sets bit 63 on `enqueue_pos`,
fixing `close_frontier`. Any push admitted before `close()` (`ticket < close_frontier`)
completes publication and remains drainable; non-waiting `try_pop()` returns
`(T{}, false)` on an in-flight publication hole (`dequeue_pos < close_frontier`)
and returns `err_closed` strictly when closed AND `dequeue_pos == close_frontier`.
**Precondition:** at most one thread calls `try_pop` concurrently; multiple
threads may call `try_push` concurrently. Ref-counted handles (`clone_handle()` /
`destroy()`).
- `pub struct MpscConfig { pub: capacity int }` (`capacity >= 1`)
- `pub fn new_mpsc[T](cfg MpscConfig) !MpscQueue[T]`
- `pub fn (q &MpscQueue[T]) clone_handle() !MpscQueue[T]`
- `pub fn (mut q MpscQueue[T]) try_push(value T) !bool` — `true` accepted, `false` full, `err_closed` if closed.
- `pub fn (mut q MpscQueue[T]) try_pop() !(T, bool)` — `(val, true)` popped, `(T{}, false)` empty or in-flight publication hole, `err_closed` when closed and drained (`dequeue_pos == close_frontier`).
- `pub fn (mut q MpscQueue[T]) close()`, `is_closed() bool`, `len() int`, `cap() int`, `destroy()`
