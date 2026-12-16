// Module queue provides strict separation between local bounded Ring[T]
// and concurrent bounded queues (Queue[T], SpscQueue[T], MpscQueue[T]).
// Runtime dependencies: memory, base.errors, base.context, base.resources,
// sync, sync.stdatomic, time.
module queue

import memory
import base.errors
import base.context as bctx
import base.resources
import sync
import sync.stdatomic
import time

pub const err_invalid_config = 20201
pub const err_uninitialized = 20202
pub const err_full = 20203
pub const err_closed = 20204
pub const err_canceled = 20205
pub const err_deadline_exceeded = 20206
pub const err_overflow = 20207
pub const err_budget_exceeded = 20208
pub const err_invalid_context = 20209
pub const err_context_callbacks_full = 20210

const queue_closed_bit = u64(1) << 63
const queue_pos_mask = queue_closed_bit - 1

// RingConfig configures a local single-owner bounded Ring[T].
pub struct RingConfig {
pub:
	capacity      int
	zero_on_clear bool
}

// Ring is a single-owner, non-thread-safe, fixed-capacity FIFO ring buffer.
// Supports arbitrary positive capacities (including non-power-of-two).
// Zero value Ring[T]{} is uninitialized and fails mutating operations with err_uninitialized.
pub struct Ring[T] {
mut:
	buf           memory.Buffer[T]
	head          int
	count         int
	capacity      int
	zero_on_clear bool
	initialized   bool
}

// RingIter is a non-owning FIFO iterator over Ring[T].
// Captures internal buffer view and metadata (never &Ring[T]); has no destroy() method.
// Invalidated on any mutation, clear(), or destroy() of the owning Ring[T].
pub struct RingIter[T] {
mut:
	view      memory.View[T]
	idx       int
	remaining int
	capacity  int
}

// new_ring constructs a Ring[T] with the given positive capacity and zero_on_clear: false.
pub fn new_ring[T](capacity int) !Ring[T] {
	return new_ring_with_config[T](RingConfig{
		capacity:      capacity
		zero_on_clear: false
	})
}

// new_ring_with_config constructs a Ring[T] from an explicit RingConfig.
pub fn new_ring_with_config[T](cfg RingConfig) !Ring[T] {
	if cfg.capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ring capacity must be positive')
	}
	buf := memory.buffer[T](cfg.capacity) or {
		code := errors.code_of(err)
		unsafe { err.free() }
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'ring capacity overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'ring allocation failed')
	}
	return Ring[T]{
		buf:           buf
		head:          0
		count:         0
		capacity:      cfg.capacity
		zero_on_clear: cfg.zero_on_clear
		initialized:   true
	}
}

// new_ring_with_budget constructs a Ring[T] reserving its backing buffer from budget.
pub fn new_ring_with_budget[T](cfg RingConfig, mut budget resources.Budget) !Ring[T] {
	if cfg.capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ring capacity must be positive')
	}
	buf := memory.buffer_with_budget[T](cfg.capacity, mut budget) or {
		code := errors.code_of(err)
		unsafe { err.free() }
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'ring capacity overflow')
		}
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'budget denied ring allocation')
	}
	return Ring[T]{
		buf:           buf
		head:          0
		count:         0
		capacity:      cfg.capacity
		zero_on_clear: cfg.zero_on_clear
		initialized:   true
	}
}

// push appends value to the back of r, failing atomically with err_full when full.
pub fn (mut r Ring[T]) push(value T) ! {
	if !r.initialized || !r.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized ring')
	}
	if r.count >= r.capacity {
		return errors.new_literal(err_full, .limit_exceeded, 'ring is full')
	}
	tail := if r.head >= r.capacity - r.count {
		r.head - (r.capacity - r.count)
	} else {
		r.head + r.count
	}
	r.buf.set(tail, value)!
	r.count++
}

// try_push appends value to the back of r without allocating on full (returns false when full).
pub fn (mut r Ring[T]) try_push(value T) !bool {
	if !r.initialized || !r.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized ring')
	}
	if r.count >= r.capacity {
		return false
	}
	tail := if r.head >= r.capacity - r.count {
		r.head - (r.capacity - r.count)
	} else {
		r.head + r.count
	}
	r.buf.set(tail, value)!
	r.count++
	return true
}

// pop removes and returns the oldest element, or none when empty or uninitialized.
pub fn (mut r Ring[T]) pop() ?T {
	if !r.initialized || !r.buf.is_valid() || r.count == 0 {
		return none
	}
	val := r.buf.at(r.head) or {
		unsafe { err.free() }
		return none
	}
	r.head = if r.head + 1 >= r.capacity { 0 } else { r.head + 1 }
	r.count--
	return val
}

// peek returns the oldest element without removing it, or none when empty or uninitialized.
pub fn (r &Ring[T]) peek() ?T {
	if !r.initialized || !r.buf.is_valid() || r.count == 0 {
		return none
	}
	return r.buf.at(r.head) or {
		unsafe { err.free() }
		return none
	}
}

// iter returns a non-owning FIFO iterator over the current elements in r.
pub fn (r &Ring[T]) iter() RingIter[T] {
	if !r.initialized || !r.buf.is_valid() {
		return RingIter[T]{}
	}
	view := r.buf.as_view() or {
		unsafe { err.free() }
		return RingIter[T]{}
	}
	return RingIter[T]{
		view:      view
		idx:       r.head
		remaining: r.count
		capacity:  r.capacity
	}
}

// next yields the next element in FIFO order, or none when exhausted.
pub fn (mut it RingIter[T]) next() ?T {
	if it.remaining <= 0 || !it.view.is_valid() || it.capacity <= 0 {
		return none
	}
	val := it.view.at(it.idx) or {
		unsafe { err.free() }
		return none
	}
	it.idx = if it.idx + 1 >= it.capacity { 0 } else { it.idx + 1 }
	it.remaining--
	return val
}

// len returns the current number of elements in r (0 if uninitialized).
pub fn (r &Ring[T]) len() int {
	return if r.initialized { r.count } else { 0 }
}

// cap returns the fixed capacity of r (0 if uninitialized).
pub fn (r &Ring[T]) cap() int {
	return if r.initialized { r.capacity } else { 0 }
}

// is_empty reports whether r has zero elements (or is uninitialized).
pub fn (r &Ring[T]) is_empty() bool {
	return !r.initialized || r.count == 0
}

// is_full reports whether r is initialized and at capacity.
pub fn (r &Ring[T]) is_full() bool {
	return r.initialized && r.count >= r.capacity
}

// is_initialized reports whether r owns an initialized backing buffer.
pub fn (r &Ring[T]) is_initialized() bool {
	return r.initialized && r.buf.is_valid()
}

// clear removes all elements while retaining capacity (zeroizes backing bytes when zero_on_clear is true).
pub fn (mut r Ring[T]) clear() {
	if !r.initialized || !r.buf.is_valid() {
		return
	}
	if r.zero_on_clear {
		r.buf.zeroize() or { unsafe { err.free() } }
	}
	r.head = 0
	r.count = 0
}

// destroy releases r's backing buffer idempotently.
pub fn (mut r Ring[T]) destroy() {
	if r.initialized {
		r.buf.destroy()
	}
	r.head = 0
	r.count = 0
	r.capacity = 0
	r.zero_on_clear = false
	r.initialized = false
}

// QueueConfig configures a concurrent MPMC Queue[T].
pub struct QueueConfig {
pub:
	capacity    int
	zero_on_pop bool
}

struct QueueWaiter {
mut:
	sem    &sync.Semaphore = unsafe { nil }
	linked bool
	prev   &QueueWaiter = unsafe { nil }
	next   &QueueWaiter = unsafe { nil }
}

fn queue_cancel_wake_cb(_ int, user_data voidptr) {
	if user_data == unsafe { nil } {
		return
	}
	mut w := unsafe { &QueueWaiter(user_data) }
	if w.sem != unsafe { nil } {
		w.sem.post()
	}
}

fn append_push_waiter[T](mut st QueueState[T], w_in &QueueWaiter) {
	mut w := unsafe { &QueueWaiter(w_in) }
	w.prev = st.push_tail
	w.next = unsafe { nil }
	w.linked = true
	if st.push_tail != unsafe { nil } {
		st.push_tail.next = w
	} else {
		st.push_head = w
	}
	st.push_tail = w
}

fn append_pop_waiter[T](mut st QueueState[T], w_in &QueueWaiter) {
	mut w := unsafe { &QueueWaiter(w_in) }
	w.prev = st.pop_tail
	w.next = unsafe { nil }
	w.linked = true
	if st.pop_tail != unsafe { nil } {
		st.pop_tail.next = w
	} else {
		st.pop_head = w
	}
	st.pop_tail = w
}

fn unlink_push_waiter[T](mut st QueueState[T], w_in &QueueWaiter) {
	mut w := unsafe { &QueueWaiter(w_in) }
	if !w.linked {
		return
	}
	if w.prev != unsafe { nil } {
		w.prev.next = w.next
	} else {
		st.push_head = w.next
	}
	if w.next != unsafe { nil } {
		w.next.prev = w.prev
	} else {
		st.push_tail = w.prev
	}
	w.prev = unsafe { nil }
	w.next = unsafe { nil }
	w.linked = false
}

fn unlink_pop_waiter[T](mut st QueueState[T], w_in &QueueWaiter) {
	mut w := unsafe { &QueueWaiter(w_in) }
	if !w.linked {
		return
	}
	if w.prev != unsafe { nil } {
		w.prev.next = w.next
	} else {
		st.pop_head = w.next
	}
	if w.next != unsafe { nil } {
		w.next.prev = w.prev
	} else {
		st.pop_tail = w.prev
	}
	w.prev = unsafe { nil }
	w.next = unsafe { nil }
	w.linked = false
}

fn unlink_head_push_waiter[T](mut st QueueState[T]) &QueueWaiter {
	mut w := st.push_head
	unlink_push_waiter(mut st, w)
	return w
}

fn unlink_head_pop_waiter[T](mut st QueueState[T]) &QueueWaiter {
	mut w := st.pop_head
	unlink_pop_waiter(mut st, w)
	return w
}

fn wake_one_push_waiter[T](mut st QueueState[T]) {
	if st.push_head != unsafe { nil } {
		mut pw := unlink_head_push_waiter(mut st)
		pw.sem.post()
	}
}

fn wake_one_pop_waiter[T](mut st QueueState[T]) {
	if st.pop_head != unsafe { nil } {
		mut pw := unlink_head_pop_waiter(mut st)
		pw.sem.post()
	}
}

struct QueueState[T] {
mut:
	mtx         &sync.Mutex = unsafe { nil }
	ref_count   u64
	buf         &T = unsafe { nil }
	capacity    int
	head        int
	count       int
	closed      bool
	zero_on_pop bool
	push_head   &QueueWaiter = unsafe { nil }
	push_tail   &QueueWaiter = unsafe { nil }
	pop_head    &QueueWaiter = unsafe { nil }
	pop_tail    &QueueWaiter = unsafe { nil }
}

// Queue is a thread-safe, bounded MPMC FIFO queue with cooperative Context cancellation/deadlines.
// Ref-counted handle: use clone_handle() before cross-thread handoff and destroy() on every handle.
pub struct Queue[T] {
mut:
	state &QueueState[T] = unsafe { nil }
}

// new_queue constructs a concurrent Queue[T] from an explicit QueueConfig.
pub fn new_queue[T](cfg QueueConfig) !Queue[T] {
	if cfg.capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'queue capacity must be positive')
	}
	bytes := memory.checked_mul_u64(u64(cfg.capacity), u64(sizeof(T))) or {
		unsafe { err.free() }
		return errors.new_literal(err_overflow, .invalid_input, 'queue capacity overflow')
	}
	if bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'queue capacity overflow')
	}
	alloc_bytes := if bytes == 0 { 1 } else { int(bytes) }
	raw := unsafe { vcalloc(alloc_bytes) }
	if raw == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'queue allocation failed')
	}
	st := &QueueState[T]{
		mtx:         sync.new_mutex()
		ref_count:   1
		buf:         unsafe { &T(raw) }
		capacity:    cfg.capacity
		head:        0
		count:       0
		closed:      false
		zero_on_pop: cfg.zero_on_pop
	}
	return Queue[T]{
		state: st
	}
}

// clone_handle increments the shared reference count and returns an independent handle.
// Source handle must remain live during the call.
pub fn (q &Queue[T]) clone_handle() !Queue[T] {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized queue')
	}
	mut st := unsafe { &QueueState[T](q.state) }
	st.mtx.lock()
	st.ref_count++
	st.mtx.unlock()
	return Queue[T]{
		state: st
	}
}

fn map_ctx_error(code int) IError {
	if code == bctx.err_canceled {
		return errors.new_literal(err_canceled, .canceled, 'queue operation canceled')
	}
	if code == bctx.err_deadline_exceeded {
		return errors.new_literal(err_deadline_exceeded, .timeout, 'queue operation deadline exceeded')
	}
	return errors.new_literal(err_invalid_context, .invalid_input, 'invalid context')
}

// try_push attempts to enqueue value without waiting.
// Returns true if enqueued, false if full, or err_closed / err_uninitialized.
pub fn (mut q Queue[T]) try_push(value T) !bool {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized queue')
	}
	mut st := q.state
	st.mtx.lock()
	if st.closed {
		st.mtx.unlock()
		return errors.new_literal(err_closed, .closed, 'queue is closed')
	}
	if st.count >= st.capacity {
		st.mtx.unlock()
		return false
	}
	tail := if st.head >= st.capacity - st.count {
		st.head - (st.capacity - st.count)
	} else {
		st.head + st.count
	}
	unsafe {
		st.buf[tail] = value
	}
	st.count++
	if st.pop_head != unsafe { nil } {
		mut w := unlink_head_pop_waiter(mut st)
		w.sem.post()
	}
	st.mtx.unlock()
	return true
}

// try_pop attempts to dequeue the oldest element without waiting.
// Returns (val, true) if popped, (T{}, false) if empty while open, or err_closed when closed and drained.
pub fn (mut q Queue[T]) try_pop() !(T, bool) {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized queue')
	}
	mut st := q.state
	st.mtx.lock()
	if st.count == 0 {
		is_closed := st.closed
		st.mtx.unlock()
		if is_closed {
			return errors.new_literal(err_closed, .closed, 'queue is closed and drained')
		}
		return T{}, false
	}
	val := unsafe { st.buf[st.head] }
	if st.zero_on_pop {
		unsafe {
			st.buf[st.head] = T{}
		}
	}
	st.head = if st.head + 1 >= st.capacity { 0 } else { st.head + 1 }
	st.count--
	if st.push_head != unsafe { nil } {
		mut w := unlink_head_push_waiter(mut st)
		w.sem.post()
	}
	st.mtx.unlock()
	return val, true
}

// push enqueues value, waiting cooperatively until space is available, queue closes,
// or ctx cancels / exceeds its deadline. State is unchanged on error.
pub fn (mut q Queue[T]) push(mut ctx bctx.Context, value T) ! {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized queue')
	}
	if !ctx.is_initialized() {
		return errors.new_literal(err_invalid_context, .invalid_input, 'uninitialized context')
	}
	ctx.check() or {
		code := errors.code_of(err)
		unsafe { err.free() }
		return map_ctx_error(code)
	}
	mut st := q.state
	st.mtx.lock()
	if st.closed {
		st.mtx.unlock()
		return errors.new_literal(err_closed, .closed, 'queue is closed')
	}
	if st.count < st.capacity {
		tail := if st.head >= st.capacity - st.count {
			st.head - (st.capacity - st.count)
		} else {
			st.head + st.count
		}
		unsafe {
			st.buf[tail] = value
		}
		st.count++
		if st.pop_head != unsafe { nil } {
			mut pw := unlink_head_pop_waiter(mut st)
			pw.sem.post()
		}
		st.mtx.unlock()
		return
	}
	st.mtx.unlock()

	mut sem := sync.new_semaphore()
	mut w := &QueueWaiter{
		sem: sem
	}
	mut reg := ctx.on_cancel(queue_cancel_wake_cb, voidptr(w)) or {
		code := errors.code_of(err)
		unsafe { err.free() }
		sem.destroy()
		unsafe {
			free(sem)
			free(w)
		}
		if code == bctx.err_limit_exceeded {
			return errors.new_literal(err_context_callbacks_full, .limit_exceeded, 'context callback capacity exceeded')
		}
		return map_ctx_error(code)
	}

	mut succeeded := false
	mut err_code_out := 0
	for {
		ctx_code := ctx.cause_code()
		if ctx_code != 0 {
			st.mtx.lock()
			if w.linked {
				unlink_push_waiter(mut st, w)
			} else if !st.closed && st.count < st.capacity {
				wake_one_push_waiter(mut st)
			}
			st.mtx.unlock()
			err_code_out = ctx_code
			break
		}
		st.mtx.lock()
		if st.closed {
			if w.linked {
				unlink_push_waiter(mut st, w)
			}
			st.mtx.unlock()
			err_code_out = err_closed
			break
		}
		if st.count < st.capacity {
			tail := if st.head >= st.capacity - st.count {
				st.head - (st.capacity - st.count)
			} else {
				st.head + st.count
			}
			unsafe {
				st.buf[tail] = value
			}
			st.count++
			if st.pop_head != unsafe { nil } {
				mut pw := unlink_head_pop_waiter(mut st)
				pw.sem.post()
			}
			if w.linked {
				unlink_push_waiter(mut st, w)
			}
			st.mtx.unlock()
			succeeded = true
			break
		}
		if !w.linked {
			append_push_waiter(mut st, w)
		}
		st.mtx.unlock()

		if rem := ctx.remaining() {
			if rem <= 0 {
				continue
			}
			slice := if rem > 20 * time.millisecond { 20 * time.millisecond } else { rem }
			w.sem.timed_wait(i64(slice))
		} else {
			w.sem.wait()
		}
	}

	reg.close()
	sem.destroy()
	unsafe {
		free(sem)
		free(w)
	}
	if !succeeded {
		if err_code_out == err_closed {
			return errors.new_literal(err_closed, .closed, 'queue is closed')
		}
		return map_ctx_error(err_code_out)
	}
}

// pop dequeues the oldest element, waiting cooperatively until an item is available,
// queue closes and drains, or ctx cancels / exceeds its deadline.
pub fn (mut q Queue[T]) pop(mut ctx bctx.Context) !T {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized queue')
	}
	if !ctx.is_initialized() {
		return errors.new_literal(err_invalid_context, .invalid_input, 'uninitialized context')
	}
	ctx.check() or {
		code := errors.code_of(err)
		unsafe { err.free() }
		return map_ctx_error(code)
	}
	mut st := q.state
	st.mtx.lock()
	if st.count > 0 {
		val := unsafe { st.buf[st.head] }
		if st.zero_on_pop {
			unsafe {
				st.buf[st.head] = T{}
			}
		}
		st.head = if st.head + 1 >= st.capacity { 0 } else { st.head + 1 }
		st.count--
		if st.push_head != unsafe { nil } {
			mut pw := unlink_head_push_waiter(mut st)
			pw.sem.post()
		}
		st.mtx.unlock()
		return val
	}
	if st.closed {
		st.mtx.unlock()
		return errors.new_literal(err_closed, .closed, 'queue is closed and drained')
	}
	st.mtx.unlock()

	mut sem := sync.new_semaphore()
	mut w := &QueueWaiter{
		sem: sem
	}
	mut reg := ctx.on_cancel(queue_cancel_wake_cb, voidptr(w)) or {
		code := errors.code_of(err)
		unsafe { err.free() }
		sem.destroy()
		unsafe {
			free(sem)
			free(w)
		}
		if code == bctx.err_limit_exceeded {
			return errors.new_literal(err_context_callbacks_full, .limit_exceeded, 'context callback capacity exceeded')
		}
		return map_ctx_error(code)
	}

	mut val := T{}
	mut succeeded := false
	mut err_code_out := 0
	for {
		ctx_code := ctx.cause_code()
		if ctx_code != 0 {
			st.mtx.lock()
			if w.linked {
				unlink_pop_waiter(mut st, w)
			} else if st.count > 0 || st.closed {
				wake_one_pop_waiter(mut st)
			}
			st.mtx.unlock()
			err_code_out = ctx_code
			break
		}
		st.mtx.lock()
		if st.count > 0 {
			val = unsafe { st.buf[st.head] }
			if st.zero_on_pop {
				unsafe {
					st.buf[st.head] = T{}
				}
			}
			st.head = if st.head + 1 >= st.capacity { 0 } else { st.head + 1 }
			st.count--
			if st.push_head != unsafe { nil } {
				mut pw := unlink_head_push_waiter(mut st)
				pw.sem.post()
			}
			if w.linked {
				unlink_pop_waiter(mut st, w)
			}
			st.mtx.unlock()
			succeeded = true
			break
		}
		if st.closed {
			if w.linked {
				unlink_pop_waiter(mut st, w)
			}
			st.mtx.unlock()
			err_code_out = err_closed
			break
		}
		if !w.linked {
			append_pop_waiter(mut st, w)
		}
		st.mtx.unlock()

		if rem := ctx.remaining() {
			if rem <= 0 {
				continue
			}
			slice := if rem > 20 * time.millisecond { 20 * time.millisecond } else { rem }
			w.sem.timed_wait(i64(slice))
		} else {
			w.sem.wait()
		}
	}

	reg.close()
	sem.destroy()
	unsafe {
		free(sem)
		free(w)
	}
	if !succeeded {
		if err_code_out == err_closed {
			return errors.new_literal(err_closed, .closed, 'queue is closed and drained')
		}
		return map_ctx_error(err_code_out)
	}
	return val
}

// close marks q as closed idempotently and wakes all blocked push and pop waiters.
// Existing elements remain drainable in FIFO order.
pub fn (mut q Queue[T]) close() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	st.mtx.lock()
	st.closed = true
	for st.push_head != unsafe { nil } {
		mut w := unlink_head_push_waiter(mut st)
		w.sem.post()
	}
	for st.pop_head != unsafe { nil } {
		mut w := unlink_head_pop_waiter(mut st)
		w.sem.post()
	}
	st.mtx.unlock()
}

// len returns the current number of queued elements (0 if uninitialized).
pub fn (q &Queue[T]) len() int {
	if q.state == unsafe { nil } {
		return 0
	}
	mut st := unsafe { &QueueState[T](q.state) }
	st.mtx.lock()
	n := st.count
	st.mtx.unlock()
	return n
}

// cap returns the fixed capacity of q (0 if uninitialized).
pub fn (q &Queue[T]) cap() int {
	if q.state == unsafe { nil } {
		return 0
	}
	return q.state.capacity
}

// is_closed reports whether q has been closed (false if uninitialized).
pub fn (q &Queue[T]) is_closed() bool {
	if q.state == unsafe { nil } {
		return false
	}
	mut st := unsafe { &QueueState[T](q.state) }
	st.mtx.lock()
	c := st.closed
	st.mtx.unlock()
	return c
}

// destroy drops this handle's reference idempotently and frees state when ref_count reaches 0.
pub fn (mut q Queue[T]) destroy() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	q.state = unsafe { nil }
	st.mtx.lock()
	if st.ref_count > 0 {
		st.ref_count--
	}
	should_free := st.ref_count == 0
	st.mtx.unlock()
	if should_free {
		st.mtx.destroy()
		unsafe {
			free(st.mtx)
			if st.buf != nil {
				free(st.buf)
			}
			free(st)
		}
	}
}

struct AtomicQueueSlot[T] {
mut:
	seq u64
	val T
}

// SpscConfig configures a lock-free single-producer / single-consumer bounded queue.
pub struct SpscConfig {
pub:
	capacity         int
	cache_line_bytes int
}

struct SpscState[T] {
mut:
	pos_buf     memory.AlignedBuffer[u8]
	enqueue_ptr &u64 = unsafe { nil }
	dequeue_ptr &u64 = unsafe { nil }
	ref_count   u64
	capacity    int
	slots       &AtomicQueueSlot[T] = unsafe { nil }
}

// SpscQueue is a lock-free bounded FIFO ring for at most one producer thread and one consumer thread.
// Uses 2-phase per-slot atomic sequence publication and linearizable close_frontier.
pub struct SpscQueue[T] {
mut:
	state &SpscState[T] = unsafe { nil }
}

// new_spsc constructs an SpscQueue[T] from an explicit SpscConfig.
pub fn new_spsc[T](cfg SpscConfig) !SpscQueue[T] {
	if cfg.capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'spsc capacity must be positive')
	}
	if cfg.cache_line_bytes < 64 || !memory.is_power_of_two(u64(cfg.cache_line_bytes))
		|| u64(cfg.cache_line_bytes) > memory.max_alignment {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cache_line_bytes must be a power of two >= 64')
	}
	bytes := memory.checked_mul_u64(u64(cfg.capacity), u64(sizeof(AtomicQueueSlot[T]))) or {
		unsafe { err.free() }
		return errors.new_literal(err_overflow, .invalid_input, 'spsc capacity overflow')
	}
	if bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'spsc capacity overflow')
	}
	mut pos_buf := memory.aligned[u8](2 * cfg.cache_line_bytes, u64(cfg.cache_line_bytes)) or {
		unsafe { err.free() }
		return errors.new_literal(err_invalid_config, .invalid_input, 'spsc position buffer allocation failed')
	}
	pos_addr := pos_buf.address() or {
		unsafe { err.free() }
		pos_buf.destroy()
		return errors.new_literal(err_invalid_config, .invalid_input, 'spsc position buffer invalid')
	}
	alloc_bytes := if bytes == 0 { 1 } else { int(bytes) }
	raw := unsafe { vcalloc(alloc_bytes) }
	if raw == unsafe { nil } {
		pos_buf.destroy()
		return errors.new_literal(err_invalid_config, .invalid_input, 'spsc allocation failed')
	}
	mut slots := unsafe { &AtomicQueueSlot[T](raw) }
	for i := 0; i < cfg.capacity; i++ {
		stdatomic.store_u64(unsafe { &slots[i].seq }, u64(i) * 2)
	}
	enqueue_ptr := unsafe { &u64(voidptr(pos_addr)) }
	dequeue_ptr := unsafe { &u64(voidptr(pos_addr + u64(cfg.cache_line_bytes))) }
	stdatomic.store_u64(enqueue_ptr, 0)
	stdatomic.store_u64(dequeue_ptr, 0)
	st := &SpscState[T]{
		pos_buf:     pos_buf
		enqueue_ptr: enqueue_ptr
		dequeue_ptr: dequeue_ptr
		ref_count:   1
		capacity:    cfg.capacity
		slots:       slots
	}
	return SpscQueue[T]{
		state: st
	}
}

// clone_handle increments the shared reference count and returns an independent handle.
pub fn (q &SpscQueue[T]) clone_handle() !SpscQueue[T] {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized spsc queue')
	}
	mut st := unsafe { &SpscState[T](q.state) }
	stdatomic.fetch_add_u64(&st.ref_count, 1)
	return SpscQueue[T]{
		state: st
	}
}

// try_push attempts to enqueue value from the single producer thread.
pub fn (mut q SpscQueue[T]) try_push(value T) !bool {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized spsc queue')
	}
	mut st := q.state
	pos_raw := stdatomic.load_u64(st.enqueue_ptr)
	if (pos_raw & queue_closed_bit) != 0 {
		return errors.new_literal(err_closed, .closed, 'spsc queue is closed')
	}
	pos := pos_raw & queue_pos_mask
	if pos > queue_pos_mask - u64(st.capacity) {
		return errors.new_literal(err_overflow, .invalid_input, 'queue sequence exhausted')
	}
	idx := int(pos % u64(st.capacity))
	seq := stdatomic.load_u64(unsafe { &st.slots[idx].seq })
	expected := pos * 2
	if seq != expected {
		return false
	}
	if !stdatomic.compare_and_swap_u64(st.enqueue_ptr, pos_raw, pos + 1) {
		return errors.new_literal(err_closed, .closed, 'spsc queue is closed')
	}
	unsafe {
		st.slots[idx].val = value
	}
	stdatomic.store_u64(unsafe { &st.slots[idx].seq }, expected + 1)
	return true
}

// try_pop attempts to dequeue the oldest value from the single consumer thread.
pub fn (mut q SpscQueue[T]) try_pop() !(T, bool) {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized spsc queue')
	}
	mut st := q.state
	pos := stdatomic.load_u64(st.dequeue_ptr)
	idx := int(pos % u64(st.capacity))
	seq := stdatomic.load_u64(unsafe { &st.slots[idx].seq })
	expected := pos * 2 + 1
	if seq == expected {
		val := unsafe { st.slots[idx].val }
		stdatomic.store_u64(st.dequeue_ptr, pos + 1)
		stdatomic.store_u64(unsafe { &st.slots[idx].seq }, (pos + u64(st.capacity)) * 2)
		return val, true
	}
	enq_raw := stdatomic.load_u64(st.enqueue_ptr)
	if (enq_raw & queue_closed_bit) != 0 {
		close_frontier := enq_raw & queue_pos_mask
		if pos == close_frontier {
			return errors.new_literal(err_closed, .closed, 'spsc queue is closed and drained')
		}
	}
	return T{}, false
}

// close atomically sets closed_bit on enqueue_pos, establishing a linearizable close_frontier.
pub fn (mut q SpscQueue[T]) close() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	for {
		cur := stdatomic.load_u64(st.enqueue_ptr)
		if (cur & queue_closed_bit) != 0 {
			return
		}
		if stdatomic.compare_and_swap_u64(st.enqueue_ptr, cur, cur | queue_closed_bit) {
			return
		}
	}
}

// is_closed reports whether q has been closed.
pub fn (q &SpscQueue[T]) is_closed() bool {
	if q.state == unsafe { nil } {
		return false
	}
	mut st := unsafe { &SpscState[T](q.state) }
	return (stdatomic.load_u64(st.enqueue_ptr) & queue_closed_bit) != 0
}

// len returns an approximate count of queued items (0 if uninitialized).
pub fn (q &SpscQueue[T]) len() int {
	if q.state == unsafe { nil } {
		return 0
	}
	mut st := unsafe { &SpscState[T](q.state) }
	enq := stdatomic.load_u64(st.enqueue_ptr) & queue_pos_mask
	deq := stdatomic.load_u64(st.dequeue_ptr)
	if enq <= deq {
		return 0
	}
	diff := enq - deq
	if diff > u64(st.capacity) {
		return st.capacity
	}
	return int(diff)
}

// cap returns the fixed capacity of q (0 if uninitialized).
pub fn (q &SpscQueue[T]) cap() int {
	if q.state == unsafe { nil } {
		return 0
	}
	return q.state.capacity
}

// destroy drops this handle's reference idempotently and frees state when ref_count reaches 0.
pub fn (mut q SpscQueue[T]) destroy() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	q.state = unsafe { nil }
	prev := stdatomic.fetch_sub_u64(&st.ref_count, 1)
	if prev == 1 {
		st.pos_buf.destroy()
		unsafe {
			if st.slots != nil {
				free(st.slots)
			}
			free(st)
		}
	}
}

// MpscConfig configures a multi-producer / single-consumer bounded queue.
pub struct MpscConfig {
pub:
	capacity int
}

struct MpscState[T] {
mut:
	pad_a0      u64
	pad_a1      u64
	pad_a2      u64
	pad_a3      u64
	pad_a4      u64
	pad_a5      u64
	pad_a6      u64
	pad_a7      u64
	enqueue_pos u64
	pad_b0      u64
	pad_b1      u64
	pad_b2      u64
	pad_b3      u64
	pad_b4      u64
	pad_b5      u64
	pad_b6      u64
	pad_b7      u64
	dequeue_pos u64
	pad_c0      u64
	pad_c1      u64
	pad_c2      u64
	pad_c3      u64
	pad_c4      u64
	pad_c5      u64
	pad_c6      u64
	pad_c7      u64
	ref_count   u64
	capacity    int
	slots       &AtomicQueueSlot[T] = unsafe { nil }
}

// MpscQueue is a bounded multi-producer / single-consumer FIFO ring using 2-phase
// per-slot atomic sequence publication and linearizable close_frontier.
pub struct MpscQueue[T] {
mut:
	state &MpscState[T] = unsafe { nil }
}

// new_mpsc constructs an MpscQueue[T] from an explicit MpscConfig.
pub fn new_mpsc[T](cfg MpscConfig) !MpscQueue[T] {
	if cfg.capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'mpsc capacity must be positive')
	}
	bytes := memory.checked_mul_u64(u64(cfg.capacity), u64(sizeof(AtomicQueueSlot[T]))) or {
		unsafe { err.free() }
		return errors.new_literal(err_overflow, .invalid_input, 'mpsc capacity overflow')
	}
	if bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'mpsc capacity overflow')
	}
	alloc_bytes := if bytes == 0 { 1 } else { int(bytes) }
	raw := unsafe { vcalloc(alloc_bytes) }
	if raw == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'mpsc allocation failed')
	}
	mut slots := unsafe { &AtomicQueueSlot[T](raw) }
	for i := 0; i < cfg.capacity; i++ {
		stdatomic.store_u64(unsafe { &slots[i].seq }, u64(i) * 2)
	}
	st := &MpscState[T]{
		enqueue_pos: 0
		dequeue_pos: 0
		ref_count:   1
		capacity:    cfg.capacity
		slots:       slots
	}
	return MpscQueue[T]{
		state: st
	}
}

// clone_handle increments the shared reference count and returns an independent handle.
pub fn (q &MpscQueue[T]) clone_handle() !MpscQueue[T] {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized mpsc queue')
	}
	mut st := unsafe { &MpscState[T](q.state) }
	stdatomic.fetch_add_u64(&st.ref_count, 1)
	return MpscQueue[T]{
		state: st
	}
}

// try_push attempts to enqueue value concurrently from any producer thread.
pub fn (mut q MpscQueue[T]) try_push(value T) !bool {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized mpsc queue')
	}
	mut st := q.state
	for {
		pos_raw := stdatomic.load_u64(&st.enqueue_pos)
		if (pos_raw & queue_closed_bit) != 0 {
			return errors.new_literal(err_closed, .closed, 'mpsc queue is closed')
		}
		pos := pos_raw & queue_pos_mask
		if pos > queue_pos_mask - u64(st.capacity) {
			return errors.new_literal(err_overflow, .invalid_input, 'queue sequence exhausted')
		}
		idx := int(pos % u64(st.capacity))
		seq := stdatomic.load_u64(unsafe { &st.slots[idx].seq })
		expected := pos * 2
		if seq == expected {
			if stdatomic.compare_and_swap_u64(&st.enqueue_pos, pos_raw, pos + 1) {
				unsafe {
					st.slots[idx].val = value
				}
				stdatomic.store_u64(unsafe { &st.slots[idx].seq }, expected + 1)
				return true
			}
		} else if seq < expected {
			return false
		}
	}
	return false
}

// try_pop attempts to dequeue the oldest value from the single consumer thread.
pub fn (mut q MpscQueue[T]) try_pop() !(T, bool) {
	if q.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized mpsc queue')
	}
	mut st := q.state
	pos := stdatomic.load_u64(&st.dequeue_pos)
	idx := int(pos % u64(st.capacity))
	seq := stdatomic.load_u64(unsafe { &st.slots[idx].seq })
	expected := pos * 2 + 1
	if seq == expected {
		val := unsafe { st.slots[idx].val }
		stdatomic.store_u64(&st.dequeue_pos, pos + 1)
		stdatomic.store_u64(unsafe { &st.slots[idx].seq }, (pos + u64(st.capacity)) * 2)
		return val, true
	}
	enq_raw := stdatomic.load_u64(&st.enqueue_pos)
	if (enq_raw & queue_closed_bit) != 0 {
		close_frontier := enq_raw & queue_pos_mask
		if pos == close_frontier {
			return errors.new_literal(err_closed, .closed, 'mpsc queue is closed and drained')
		}
	}
	return T{}, false
}

// close atomically sets closed_bit on enqueue_pos, establishing a linearizable close_frontier.
pub fn (mut q MpscQueue[T]) close() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	for {
		cur := stdatomic.load_u64(&st.enqueue_pos)
		if (cur & queue_closed_bit) != 0 {
			return
		}
		if stdatomic.compare_and_swap_u64(&st.enqueue_pos, cur, cur | queue_closed_bit) {
			return
		}
	}
}

// is_closed reports whether q has been closed.
pub fn (q &MpscQueue[T]) is_closed() bool {
	if q.state == unsafe { nil } {
		return false
	}
	mut st := unsafe { &MpscState[T](q.state) }
	return (stdatomic.load_u64(&st.enqueue_pos) & queue_closed_bit) != 0
}

// len returns an approximate count of queued items (0 if uninitialized).
pub fn (q &MpscQueue[T]) len() int {
	if q.state == unsafe { nil } {
		return 0
	}
	mut st := unsafe { &MpscState[T](q.state) }
	enq := stdatomic.load_u64(&st.enqueue_pos) & queue_pos_mask
	deq := stdatomic.load_u64(&st.dequeue_pos)
	if enq <= deq {
		return 0
	}
	diff := enq - deq
	if diff > u64(st.capacity) {
		return st.capacity
	}
	return int(diff)
}

// cap returns the fixed capacity of q (0 if uninitialized).
pub fn (q &MpscQueue[T]) cap() int {
	if q.state == unsafe { nil } {
		return 0
	}
	return q.state.capacity
}

// destroy drops this handle's reference idempotently and frees state when ref_count reaches 0.
pub fn (mut q MpscQueue[T]) destroy() {
	if q.state == unsafe { nil } {
		return
	}
	mut st := q.state
	q.state = unsafe { nil }
	prev := stdatomic.fetch_sub_u64(&st.ref_count, 1)
	if prev == 1 {
		unsafe {
			if st.slots != nil {
				free(st.slots)
			}
			free(st)
		}
	}
}
