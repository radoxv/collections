// Module collections provides explicit-lifetime core containers (`FixedVec`,
// `SmallVec`, `Deque`, `FlatMap`) and shared total-order comparator utilities.
// External runtime dependencies: radoxv/base and radoxv/memory only.
module collections

import memory
import base.errors
import base.resources

// version is the current library release version matching v.mod.
pub const version = '0.3.1'

// small_vec_inline_cap is the maximum inline capacity supported by SmallVec[T].
pub const small_vec_inline_cap = 8

// radix_sort_insertion_cutoff is the element threshold at or below which LSD
// radix sort switches to stable insertion sort (0 scratch writes, 0 heap allocations).
pub const radix_sort_insertion_cutoff = 96

// Local stable error codes for root module collections (20000..20099).
pub const err_invalid_config = 20001
pub const err_uninitialized = 20002
pub const err_full = 20003
pub const err_out_of_bounds = 20004
pub const err_duplicate_key = 20005
pub const err_not_found = 20006
pub const err_overflow = 20007
pub const err_budget_exceeded = 20008
pub const err_buffer_too_small = 20009

// CompareFn defines a strict weak / total order over T.
// Returns < 0 if a < b, 0 if a == b, > 0 if a > b.
pub type CompareFn[T] = fn (T, T) int

// compare_int compares two ints in total ascending order (0 allocations).
pub fn compare_int(a int, b int) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

// compare_i64 compares two i64 values in total ascending order (0 allocations).
pub fn compare_i64(a i64, b i64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

// compare_u64 compares two u64 values in total ascending order (0 allocations).
pub fn compare_u64(a u64, b u64) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

// compare_u32 compares two u32 values in total ascending order (0 allocations).
pub fn compare_u32(a u32, b u32) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

// compare_string compares two strings lexicographically in total ascending order (0 allocations).
pub fn compare_string(a string, b string) int {
	if a < b {
		return -1
	}
	if a > b {
		return 1
	}
	return 0
}

fn translate_alloc_error(err IError) IError {
	code := errors.code_of(err)
	cat := errors.category_of(err)
	errors.destroy_error(err)
	if cat == .limit_exceeded || code == resources.err_limit_exceeded || code == memory.err_limit_exceeded {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'allocation budget exceeded')
	}
	if code == memory.err_overflow || code == resources.err_overflow {
		return errors.new_literal(err_overflow, .invalid_input, 'capacity arithmetic overflow')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'backing buffer allocation failed')
}

// FixedVec is a contiguous fixed-capacity vector backed by a single memory.Buffer[T].
// Single owner; call destroy() idempotently under -gc none.
pub struct FixedVec[T] {
mut:
	buf         memory.Buffer[T]
	count       int
	initialized bool
}

// new_fixed_vec constructs a FixedVec[T] with capacity > 0.
pub fn new_fixed_vec[T](capacity int) !FixedVec[T] {
	if capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fixed_vec capacity must be positive')
	}
	buf := memory.buffer[T](capacity) or { return translate_alloc_error(err) }
	return FixedVec[T]{
		buf:         buf
		count:       0
		initialized: true
	}
}

// new_fixed_vec_with_budget constructs a FixedVec[T] reserving its backing footprint from budget.
pub fn new_fixed_vec_with_budget[T](capacity int, mut budget resources.Budget) !FixedVec[T] {
	if capacity <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fixed_vec capacity must be positive')
	}
	buf := memory.buffer_with_budget[T](capacity, mut budget) or { return translate_alloc_error(err) }
	return FixedVec[T]{
		buf:         buf
		count:       0
		initialized: true
	}
}

// push appends value to v; fails atomically with err_full at capacity.
pub fn (mut v FixedVec[T]) push(value T) ! {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	if v.count >= v.buf.len() {
		return errors.new_literal(err_full, .limit_exceeded, 'fixed_vec is full')
	}
	v.buf.set(v.count, value)!
	v.count++
}

// try_push appends value to v, returning false with 0 allocations when full.
pub fn (mut v FixedVec[T]) try_push(value T) !bool {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	if v.count >= v.buf.len() {
		return false
	}
	v.buf.set(v.count, value)!
	v.count++
	return true
}

// pop removes and returns the last element, or none when empty/uninitialized.
pub fn (mut v FixedVec[T]) pop() ?T {
	if !v.initialized || !v.buf.is_valid() || v.count <= 0 {
		return none
	}
	v.count--
	val := v.buf.at(v.count) or {
		unsafe { err.free() }
		return none
	}
	return val
}

// peek returns the last element without removing it, or none when empty/uninitialized.
pub fn (v &FixedVec[T]) peek() ?T {
	if !v.initialized || !v.buf.is_valid() || v.count <= 0 {
		return none
	}
	val := v.buf.at(v.count - 1) or {
		unsafe { err.free() }
		return none
	}
	return val
}

// at returns the element at index in [0, len()).
pub fn (v &FixedVec[T]) at(index int) !T {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'fixed_vec index out of bounds')
	}
	return v.buf.at(index)!
}

// set replaces the element at index in [0, len()).
pub fn (mut v FixedVec[T]) set(index int, value T) ! {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'fixed_vec index out of bounds')
	}
	v.buf.set(index, value)!
}

// swap_remove removes and returns the element at index, moving the last element into its slot.
pub fn (mut v FixedVec[T]) swap_remove(index int) !T {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'fixed_vec index out of bounds')
	}
	removed := v.buf.at(index)!
	last_idx := v.count - 1
	if index != last_idx {
		last_val := v.buf.at(last_idx)!
		v.buf.set(index, last_val)!
	}
	v.count--
	return removed
}

// as_view returns a non-owning read-only memory.View[T] over [0, len()).
pub fn (v &FixedVec[T]) as_view() !memory.View[T] {
	if !v.initialized || !v.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fixed_vec')
	}
	return v.buf.view(0, v.count)!
}

// len returns the current element count.
pub fn (v &FixedVec[T]) len() int {
	return if v.initialized && v.buf.is_valid() { v.count } else { 0 }
}

// cap returns the fixed capacity.
pub fn (v &FixedVec[T]) cap() int {
	return if v.initialized && v.buf.is_valid() { v.buf.len() } else { 0 }
}

// is_empty reports whether v has zero elements.
pub fn (v &FixedVec[T]) is_empty() bool {
	return v.len() == 0
}

// is_full reports whether v has reached its fixed capacity.
pub fn (v &FixedVec[T]) is_full() bool {
	return v.initialized && v.buf.is_valid() && v.count >= v.buf.len()
}

// is_initialized reports whether v owns a live backing buffer.
pub fn (v &FixedVec[T]) is_initialized() bool {
	return v.initialized && v.buf.is_valid()
}

// clear resets len() to 0 while retaining backing capacity.
pub fn (mut v FixedVec[T]) clear() {
	if v.initialized && v.buf.is_valid() {
		v.count = 0
	}
}

// destroy releases v's backing buffer idempotently.
pub fn (mut v FixedVec[T]) destroy() {
	v.buf.destroy()
	v.count = 0
	v.initialized = false
}

// SmallVecConfig configures an inline-first bounded SmallVec[T].
pub struct SmallVecConfig {
pub:
	inline_cap int
	max_cap    int
}

// SmallVec stores up to inline_cap (<= 8) elements inline in explicit scalar fields
// e0..e7 and spills to a single heap memory.Buffer[T] up to max_cap.
// Single owner; call destroy() idempotently under -gc none.
pub struct SmallVec[T] {
mut:
	e0          T
	e1          T
	e2          T
	e3          T
	e4          T
	e5          T
	e6          T
	e7          T
	buf         memory.Buffer[T]
	count       int
	inline_cap_ int
	max_cap_    int
	spilled     bool
	initialized bool
}

// new_small_vec constructs a SmallVec[T] with 1 <= inline_cap <= 8 and inline_cap <= max_cap.
pub fn new_small_vec[T](cfg SmallVecConfig) !SmallVec[T] {
	if cfg.inline_cap <= 0 || cfg.inline_cap > small_vec_inline_cap || cfg.max_cap < cfg.inline_cap {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid small_vec config')
	}
	return SmallVec[T]{
		inline_cap_: cfg.inline_cap
		max_cap_:    cfg.max_cap
		initialized: true
	}
}

fn (v &SmallVec[T]) inline_get(index int) T {
	return match index {
		0 { v.e0 }
		1 { v.e1 }
		2 { v.e2 }
		3 { v.e3 }
		4 { v.e4 }
		5 { v.e5 }
		6 { v.e6 }
		else { v.e7 }
	}
}

fn (mut v SmallVec[T]) inline_set(index int, value T) {
	match index {
		0 { v.e0 = value }
		1 { v.e1 = value }
		2 { v.e2 = value }
		3 { v.e3 = value }
		4 { v.e4 = value }
		5 { v.e5 = value }
		6 { v.e6 = value }
		else { v.e7 = value }
	}
}

// push appends value to v, spilling to heap if needed; fails atomically with err_full at max_cap.
pub fn (mut v SmallVec[T]) push(value T) ! {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized small_vec')
	}
	if v.count >= v.max_cap_ {
		return errors.new_literal(err_full, .limit_exceeded, 'small_vec reached max_cap')
	}
	if !v.spilled {
		if v.count < v.inline_cap_ {
			v.inline_set(v.count, value)
			v.count++
			return
		}
		mut new_cap := v.inline_cap_ * 2
		if new_cap < v.count + 1 {
			new_cap = v.count + 1
		}
		if new_cap > v.max_cap_ {
			new_cap = v.max_cap_
		}
		mut new_buf := memory.buffer[T](new_cap) or { return translate_alloc_error(err) }
		for i := 0; i < v.count; i++ {
			new_buf.set(i, v.inline_get(i)) or {
				new_buf.destroy()
				return err
			}
		}
		new_buf.set(v.count, value) or {
			new_buf.destroy()
			return err
		}
		v.buf = new_buf
		v.spilled = true
		v.count++
		return
	}
	if v.count >= v.buf.len() {
		mut new_cap := v.max_cap_
		if v.buf.len() <= max_int / 2 {
			doubled := v.buf.len() * 2
			if doubled < new_cap {
				new_cap = doubled
			}
		}
		if new_cap < v.count + 1 {
			new_cap = v.count + 1
		}
		mut new_buf := memory.buffer[T](new_cap) or { return translate_alloc_error(err) }
		for i := 0; i < v.count; i++ {
			val := v.buf.at(i) or {
				new_buf.destroy()
				return err
			}
			new_buf.set(i, val) or {
				new_buf.destroy()
				return err
			}
		}
		v.buf.destroy()
		v.buf = new_buf
	}
	v.buf.set(v.count, value)!
	v.count++
}

// pop removes and returns the last element, or none when empty/uninitialized.
pub fn (mut v SmallVec[T]) pop() ?T {
	if !v.initialized || v.count <= 0 {
		return none
	}
	v.count--
	if v.spilled {
		val := v.buf.at(v.count) or {
			unsafe { err.free() }
			return none
		}
		return val
	}
	return v.inline_get(v.count)
}

// peek returns the last element without removing it, or none when empty/uninitialized.
pub fn (v &SmallVec[T]) peek() ?T {
	if !v.initialized || v.count <= 0 {
		return none
	}
	if v.spilled {
		val := v.buf.at(v.count - 1) or {
			unsafe { err.free() }
			return none
		}
		return val
	}
	return v.inline_get(v.count - 1)
}

// at returns the element at index in [0, len()).
pub fn (v &SmallVec[T]) at(index int) !T {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized small_vec')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'small_vec index out of bounds')
	}
	if v.spilled {
		return v.buf.at(index)!
	}
	return v.inline_get(index)
}

// set replaces the element at index in [0, len()).
pub fn (mut v SmallVec[T]) set(index int, value T) ! {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized small_vec')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'small_vec index out of bounds')
	}
	if v.spilled {
		v.buf.set(index, value)!
	} else {
		v.inline_set(index, value)
	}
}

// copy_into overwrites dst[0..len()] without appending or reallocating.
// Fails atomically with err_buffer_too_small leaving dst untouched if dst.len < len().
pub fn (v &SmallVec[T]) copy_into(mut dst []T) !int {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized small_vec')
	}
	if dst.len < v.count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination slice smaller than small_vec length')
	}
	if v.spilled {
		for i := 0; i < v.count; i++ {
			dst[i] = v.buf.at(i)!
		}
	} else {
		for i := 0; i < v.count; i++ {
			dst[i] = v.inline_get(i)
		}
	}
	return v.count
}

// len returns the current element count.
pub fn (v &SmallVec[T]) len() int {
	return if v.initialized { v.count } else { 0 }
}

// cap returns the current backing capacity (inline_cap while inline, or spilled buffer len).
pub fn (v &SmallVec[T]) cap() int {
	if !v.initialized {
		return 0
	}
	if v.spilled {
		return v.buf.len()
	}
	return v.inline_cap_
}

// inline_cap returns the configured inline capacity.
pub fn (v &SmallVec[T]) inline_cap() int {
	return if v.initialized { v.inline_cap_ } else { 0 }
}

// max_cap returns the configured maximum capacity ceiling.
pub fn (v &SmallVec[T]) max_cap() int {
	return if v.initialized { v.max_cap_ } else { 0 }
}

// is_spilled reports whether v has spilled to a heap backing buffer.
pub fn (v &SmallVec[T]) is_spilled() bool {
	return v.initialized && v.spilled
}

// is_empty reports whether v has zero elements.
pub fn (v &SmallVec[T]) is_empty() bool {
	return v.len() == 0
}

// clear resets len() to 0 while retaining any spilled backing buffer.
pub fn (mut v SmallVec[T]) clear() {
	if v.initialized {
		v.count = 0
	}
}

// destroy releases any spilled backing buffer idempotently.
pub fn (mut v SmallVec[T]) destroy() {
	v.buf.destroy()
	v.count = 0
	v.inline_cap_ = 0
	v.max_cap_ = 0
	v.spilled = false
	v.initialized = false
}

// DequeConfig configures a bounded circular buffer Deque[T].
pub struct DequeConfig {
pub:
	initial_cap int
	max_cap     int
}

// Deque is a double-ended circular buffer with explicit growth ceiling.
// Single owner; call destroy() idempotently under -gc none.
pub struct Deque[T] {
mut:
	buf         memory.Buffer[T]
	head        int
	count       int
	max_cap_    int
	initialized bool
}

// DequeIter is a non-owning front-to-back iterator over Deque[T].
// Captures internal backing pointer and metadata only (never &Deque[T]).
pub struct DequeIter[T] {
	ptr   &T = unsafe { nil }
	head  int
	count int
	cap_  int
mut:
	pos int
}

// next returns the next element from front to back, or none when exhausted.
pub fn (mut it DequeIter[T]) next() ?T {
	if it.ptr == unsafe { nil } || it.pos >= it.count || it.cap_ <= 0 {
		return none
	}
	rem := it.cap_ - it.head
	phys := if it.pos < rem { it.head + it.pos } else { it.pos - rem }
	val := unsafe { it.ptr[phys] }
	it.pos++
	return val
}

fn deque_phys_index(head int, index int, cap_ int) int {
	rem := cap_ - head
	return if index < rem { head + index } else { index - rem }
}

// new_deque constructs a Deque[T] with 1 <= initial_cap <= max_cap.
pub fn new_deque[T](cfg DequeConfig) !Deque[T] {
	if cfg.initial_cap <= 0 || cfg.max_cap < cfg.initial_cap {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid deque config')
	}
	buf := memory.buffer[T](cfg.initial_cap) or { return translate_alloc_error(err) }
	return Deque[T]{
		buf:         buf
		head:        0
		count:       0
		max_cap_:    cfg.max_cap
		initialized: true
	}
}

// reserve grows the backing buffer to at least min_cap (<= max_cap) without changing len().
pub fn (mut d Deque[T]) reserve(min_cap int) ! {
	if !d.initialized || !d.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized deque')
	}
	if min_cap < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'deque reserve capacity must be non-negative')
	}
	if min_cap > d.max_cap_ {
		return errors.new_literal(err_full, .limit_exceeded, 'deque reserve exceeds max_cap')
	}
	old_cap := d.buf.len()
	if min_cap <= old_cap {
		return
	}
	mut new_buf := memory.buffer[T](min_cap) or { return translate_alloc_error(err) }
	for i := 0; i < d.count; i++ {
		phys := deque_phys_index(d.head, i, old_cap)
		val := d.buf.at(phys) or {
			new_buf.destroy()
			return err
		}
		new_buf.set(i, val) or {
			new_buf.destroy()
			return err
		}
	}
	d.buf.destroy()
	d.buf = new_buf
	d.head = 0
}

fn (mut d Deque[T]) grow_one() ! {
	cur_cap := d.buf.len()
	if cur_cap >= d.max_cap_ {
		return errors.new_literal(err_full, .limit_exceeded, 'deque reached max_cap')
	}
	mut new_cap := d.max_cap_
	if cur_cap <= max_int / 2 {
		doubled := cur_cap * 2
		if doubled < new_cap {
			new_cap = doubled
		}
	}
	if new_cap < d.count + 1 {
		new_cap = d.count + 1
	}
	d.reserve(new_cap)!
}

// push_front prepends value to the front of d; fails atomically with err_full at max_cap.
pub fn (mut d Deque[T]) push_front(value T) ! {
	if !d.initialized || !d.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized deque')
	}
	if d.count >= d.buf.len() {
		d.grow_one()!
	}
	cur_cap := d.buf.len()
	new_head := if d.head == 0 { cur_cap - 1 } else { d.head - 1 }
	d.buf.set(new_head, value)!
	d.head = new_head
	d.count++
}

// push_back appends value to the back of d; fails atomically with err_full at max_cap.
pub fn (mut d Deque[T]) push_back(value T) ! {
	if !d.initialized || !d.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized deque')
	}
	if d.count >= d.buf.len() {
		d.grow_one()!
	}
	tail := deque_phys_index(d.head, d.count, d.buf.len())
	d.buf.set(tail, value)!
	d.count++
}

// pop_front removes and returns the front element, or none when empty/uninitialized.
pub fn (mut d Deque[T]) pop_front() ?T {
	if !d.initialized || !d.buf.is_valid() || d.count <= 0 {
		return none
	}
	val := d.buf.at(d.head) or {
		unsafe { err.free() }
		return none
	}
	cur_cap := d.buf.len()
	d.head = if d.head + 1 == cur_cap { 0 } else { d.head + 1 }
	d.count--
	return val
}

// pop_back removes and returns the back element, or none when empty/uninitialized.
pub fn (mut d Deque[T]) pop_back() ?T {
	if !d.initialized || !d.buf.is_valid() || d.count <= 0 {
		return none
	}
	tail := deque_phys_index(d.head, d.count - 1, d.buf.len())
	val := d.buf.at(tail) or {
		unsafe { err.free() }
		return none
	}
	d.count--
	return val
}

// peek_front returns the front element without removing it, or none when empty/uninitialized.
pub fn (d &Deque[T]) peek_front() ?T {
	if !d.initialized || !d.buf.is_valid() || d.count <= 0 {
		return none
	}
	val := d.buf.at(d.head) or {
		unsafe { err.free() }
		return none
	}
	return val
}

// peek_back returns the back element without removing it, or none when empty/uninitialized.
pub fn (d &Deque[T]) peek_back() ?T {
	if !d.initialized || !d.buf.is_valid() || d.count <= 0 {
		return none
	}
	tail := deque_phys_index(d.head, d.count - 1, d.buf.len())
	val := d.buf.at(tail) or {
		unsafe { err.free() }
		return none
	}
	return val
}

// at returns the element at logical index 0..len()-1 from the front.
pub fn (d &Deque[T]) at(index int) !T {
	if !d.initialized || !d.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized deque')
	}
	if index < 0 || index >= d.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'deque index out of bounds')
	}
	phys := deque_phys_index(d.head, index, d.buf.len())
	return d.buf.at(phys)!
}

// set replaces the element at logical index 0..len()-1 from the front.
pub fn (mut d Deque[T]) set(index int, value T) ! {
	if !d.initialized || !d.buf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized deque')
	}
	if index < 0 || index >= d.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'deque index out of bounds')
	}
	phys := deque_phys_index(d.head, index, d.buf.len())
	d.buf.set(phys, value)!
}

// iter returns a non-owning front-to-back iterator over d.
pub fn (d &Deque[T]) iter() DequeIter[T] {
	if !d.initialized || !d.buf.is_valid() || d.count <= 0 {
		return DequeIter[T]{}
	}
	v := d.buf.as_view() or {
		unsafe { err.free() }
		return DequeIter[T]{}
	}
	return DequeIter[T]{
		ptr:   unsafe { &T(v.raw_ptr()) }
		head:  d.head
		count: d.count
		cap_:  d.buf.len()
		pos:   0
	}
}

// len returns the current element count.
pub fn (d &Deque[T]) len() int {
	return if d.initialized && d.buf.is_valid() { d.count } else { 0 }
}

// cap returns the current backing capacity.
pub fn (d &Deque[T]) cap() int {
	return if d.initialized && d.buf.is_valid() { d.buf.len() } else { 0 }
}

// max_cap returns the configured maximum capacity ceiling.
pub fn (d &Deque[T]) max_cap() int {
	return if d.initialized && d.buf.is_valid() { d.max_cap_ } else { 0 }
}

// is_empty reports whether d has zero elements.
pub fn (d &Deque[T]) is_empty() bool {
	return d.len() == 0
}

// clear resets len() to 0 while retaining backing capacity.
pub fn (mut d Deque[T]) clear() {
	if d.initialized && d.buf.is_valid() {
		d.head = 0
		d.count = 0
	}
}

// destroy releases d's backing buffer idempotently.
pub fn (mut d Deque[T]) destroy() {
	d.buf.destroy()
	d.head = 0
	d.count = 0
	d.max_cap_ = 0
	d.initialized = false
}

// FlatMapConfig configures a sorted dense FlatMap[K, V].
pub struct FlatMapConfig {
pub:
	initial_cap int
	max_cap     int
}

// FlatMapEntry represents a key-value pair in ascending key order.
pub struct FlatMapEntry[K, V] {
pub:
	key   K
	value V
}

// FlatMap is a sorted dense key-value map using parallel contiguous buffers and binary search.
// Single owner; call destroy() idempotently under -gc none.
pub struct FlatMap[K, V] {
mut:
	keys        memory.Buffer[K]
	values      memory.Buffer[V]
	cmp         CompareFn[K] = unsafe { nil }
	count       int
	max_cap_    int
	initialized bool
}

// new_flat_map constructs a FlatMap[K, V] with 1 <= initial_cap <= max_cap and non-nil cmp.
pub fn new_flat_map[K, V](cfg FlatMapConfig, cmp CompareFn[K]) !FlatMap[K, V] {
	if cfg.initial_cap <= 0 || cfg.max_cap < cfg.initial_cap || cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid flat_map config')
	}
	mut keys := memory.buffer[K](cfg.initial_cap) or { return translate_alloc_error(err) }
	values := memory.buffer[V](cfg.initial_cap) or {
		keys.destroy()
		return translate_alloc_error(err)
	}
	return FlatMap[K, V]{
		keys:        keys
		values:      values
		cmp:         cmp
		count:       0
		max_cap_:    cfg.max_cap
		initialized: true
	}
}

fn (m &FlatMap[K, V]) is_initialized() bool {
	return m.initialized && m.keys.is_valid() && m.values.is_valid() && m.cmp != unsafe { nil }
}

fn (m &FlatMap[K, V]) lower_bound_idx(key K) (int, bool) {
	mut lo := 0
	mut hi := m.count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		k := m.keys.at(mid) or {
			unsafe { err.free() }
			return lo, false
		}
		if m.cmp(k, key) < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < m.count {
		k := m.keys.at(lo) or {
			unsafe { err.free() }
			return lo, false
		}
		if m.cmp(k, key) == 0 {
			return lo, true
		}
	}
	return lo, false
}

fn (mut m FlatMap[K, V]) ensure_capacity_for_insert() ! {
	cur_cap := m.keys.len()
	if m.count < cur_cap {
		return
	}
	if cur_cap >= m.max_cap_ {
		return errors.new_literal(err_full, .limit_exceeded, 'flat_map reached max_cap')
	}
	mut new_cap := m.max_cap_
	if cur_cap <= max_int / 2 {
		doubled := cur_cap * 2
		if doubled < new_cap {
			new_cap = doubled
		}
	}
	if new_cap < m.count + 1 {
		new_cap = m.count + 1
	}
	mut new_keys := memory.buffer[K](new_cap) or { return translate_alloc_error(err) }
	mut new_values := memory.buffer[V](new_cap) or {
		new_keys.destroy()
		return translate_alloc_error(err)
	}
	for i := 0; i < m.count; i++ {
		k := m.keys.at(i) or {
			new_keys.destroy()
			new_values.destroy()
			return err
		}
		v := m.values.at(i) or {
			new_keys.destroy()
			new_values.destroy()
			return err
		}
		new_keys.set(i, k) or {
			new_keys.destroy()
			new_values.destroy()
			return err
		}
		new_values.set(i, v) or {
			new_keys.destroy()
			new_values.destroy()
			return err
		}
	}
	m.keys.destroy()
	m.values.destroy()
	m.keys = new_keys
	m.values = new_values
}

// insert adds (key, value); rejects existing key with err_duplicate_key and full map with err_full.
pub fn (mut m FlatMap[K, V]) insert(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized flat_map')
	}
	idx, found := m.lower_bound_idx(key)
	if found {
		return errors.new_literal(err_duplicate_key, .conflict, 'flat_map duplicate key')
	}
	m.ensure_capacity_for_insert()!
	for i := m.count; i > idx; i-- {
		k := m.keys.at(i - 1)!
		v := m.values.at(i - 1)!
		m.keys.set(i, k)!
		m.values.set(i, v)!
	}
	m.keys.set(idx, key)!
	m.values.set(idx, value)!
	m.count++
}

// set upserts (key, value), updating an existing key or inserting in sorted order.
pub fn (mut m FlatMap[K, V]) set(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized flat_map')
	}
	idx, found := m.lower_bound_idx(key)
	if found {
		m.values.set(idx, value)!
		return
	}
	m.ensure_capacity_for_insert()!
	for i := m.count; i > idx; i-- {
		k := m.keys.at(i - 1)!
		v := m.values.at(i - 1)!
		m.keys.set(i, k)!
		m.values.set(i, v)!
	}
	m.keys.set(idx, key)!
	m.values.set(idx, value)!
	m.count++
}

// replace updates an existing key and returns its prior value, or fails with err_not_found.
pub fn (mut m FlatMap[K, V]) replace(key K, value V) !V {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized flat_map')
	}
	idx, found := m.lower_bound_idx(key)
	if !found {
		return errors.new_literal(err_not_found, .not_found, 'flat_map key not found')
	}
	old := m.values.at(idx)!
	m.values.set(idx, value)!
	return old
}

// get returns the value associated with key, or none if absent or uninitialized.
pub fn (m &FlatMap[K, V]) get(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	idx, found := m.lower_bound_idx(key)
	if !found {
		return none
	}
	val := m.values.at(idx) or {
		unsafe { err.free() }
		return none
	}
	return val
}

// contains reports whether key is present in m.
pub fn (m &FlatMap[K, V]) contains(key K) bool {
	if !m.is_initialized() {
		return false
	}
	_, found := m.lower_bound_idx(key)
	return found
}

// remove deletes key and returns its value, or none if absent or uninitialized.
pub fn (mut m FlatMap[K, V]) remove(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	idx, found := m.lower_bound_idx(key)
	if !found {
		return none
	}
	removed := m.values.at(idx) or {
		unsafe { err.free() }
		return none
	}
	for i := idx; i < m.count - 1; i++ {
		k_next := m.keys.at(i + 1) or {
			unsafe { err.free() }
			return none
		}
		v_next := m.values.at(i + 1) or {
			unsafe { err.free() }
			return none
		}
		m.keys.set(i, k_next) or {
			unsafe { err.free() }
			return none
		}
		m.values.set(i, v_next) or {
			unsafe { err.free() }
			return none
		}
	}
	m.count--
	return removed
}

// entry_at returns the key-value entry at sorted index in [0, len()).
pub fn (m &FlatMap[K, V]) entry_at(index int) !FlatMapEntry[K, V] {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized flat_map')
	}
	if index < 0 || index >= m.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'flat_map index out of bounds')
	}
	return FlatMapEntry[K, V]{
		key:   m.keys.at(index)!
		value: m.values.at(index)!
	}
}

// len returns the current entry count.
pub fn (m &FlatMap[K, V]) len() int {
	return if m.is_initialized() { m.count } else { 0 }
}

// cap returns the current backing capacity.
pub fn (m &FlatMap[K, V]) cap() int {
	return if m.is_initialized() { m.keys.len() } else { 0 }
}

// max_cap returns the configured maximum capacity ceiling.
pub fn (m &FlatMap[K, V]) max_cap() int {
	return if m.is_initialized() { m.max_cap_ } else { 0 }
}

// is_empty reports whether m has zero entries.
pub fn (m &FlatMap[K, V]) is_empty() bool {
	return m.len() == 0
}

// clear resets len() to 0 while retaining backing capacity.
pub fn (mut m FlatMap[K, V]) clear() {
	if m.is_initialized() {
		m.count = 0
	}
}

// destroy releases m's backing buffers idempotently.
pub fn (mut m FlatMap[K, V]) destroy() {
	m.keys.destroy()
	m.values.destroy()
	m.cmp = unsafe { nil }
	m.count = 0
	m.max_cap_ = 0
	m.initialized = false
}

// ============================================================================
// Stable 8-bit LSD Radix Sort (Zero Heap Allocations)
// ============================================================================

// RadixEntryU32 pairs a u32 sort key with a caller-supplied ordinal/index to
// support stable indirect sorting and explicit stability verification.
pub struct RadixEntryU32 {
pub:
	key   u32
	index int
}

// RadixEntryU64 pairs a u64 sort key with a caller-supplied ordinal/index to
// support stable indirect sorting and explicit stability verification.
pub struct RadixEntryU64 {
pub:
	key   u64
	index int
}

fn slices_overlap_bytes(a voidptr, a_bytes u64, b voidptr, b_bytes u64) bool {
	if a_bytes == 0 || b_bytes == 0 || a == unsafe { nil } || b == unsafe { nil } {
		return false
	}
	sa := u64(a)
	sb := u64(b)
	if sa <= sb {
		return sb - sa < a_bytes
	}
	return sa - sb < b_bytes
}

fn check_radix_buffers(data_ptr voidptr, data_len int, scratch_ptr voidptr, scratch_len int, elem_size u64) ! {
	if scratch_len < data_len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'radix sort scratch buffer too small')
	}
	if data_len <= 0 {
		return
	}
	a_bytes := memory.checked_mul_u64(u64(data_len), elem_size) or {
		return translate_alloc_error(err)
	}
	b_bytes := memory.checked_mul_u64(u64(scratch_len), elem_size) or {
		return translate_alloc_error(err)
	}
	if slices_overlap_bytes(data_ptr, a_bytes, scratch_ptr, b_bytes) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'radix sort data and scratch buffers must not overlap')
	}
}

fn insertion_sort_u32(mut data []u32) {
	for i := 1; i < data.len; i++ {
		key := data[i]
		mut j := i - 1
		for j >= 0 && data[j] > key {
			data[j + 1] = data[j]
			j--
		}
		data[j + 1] = key
	}
}

fn insertion_sort_u64(mut data []u64) {
	for i := 1; i < data.len; i++ {
		key := data[i]
		mut j := i - 1
		for j >= 0 && data[j] > key {
			data[j + 1] = data[j]
			j--
		}
		data[j + 1] = key
	}
}

fn insertion_sort_entries_u32(mut data []RadixEntryU32) {
	for i := 1; i < data.len; i++ {
		cur := data[i]
		mut j := i - 1
		for j >= 0 && data[j].key > cur.key {
			data[j + 1] = data[j]
			j--
		}
		data[j + 1] = cur
	}
}

fn insertion_sort_entries_u64(mut data []RadixEntryU64) {
	for i := 1; i < data.len; i++ {
		cur := data[i]
		mut j := i - 1
		for j >= 0 && data[j].key > cur.key {
			data[j + 1] = data[j]
			j--
		}
		data[j + 1] = cur
	}
}

// radix_sort_u32_into stably sorts data in ascending order using an 8-bit LSD
// radix sort and caller-supplied scratch (0 heap allocations).
// Skips constant byte passes and restores data if the executed pass count is odd.
// Fails atomically with err_buffer_too_small if scratch.len < data.len, or
// err_invalid_config if data and scratch overlap.
pub fn radix_sort_u32_into(mut data []u32, mut scratch []u32) ! {
	n := data.len
	check_radix_buffers(data.data, n, scratch.data, scratch.len, u64(sizeof(u32)))!
	if n <= 1 {
		return
	}
	if n <= radix_sort_insertion_cutoff {
		insertion_sort_u32(mut data)
		return
	}
	mut hist := [1024]int{}
	for i := 0; i < n; i++ {
		v := data[i]
		hist[int(v & u32(0xff))]++
		hist[256 + int((v >> 8) & u32(0xff))]++
		hist[512 + int((v >> 16) & u32(0xff))]++
		hist[768 + int((v >> 24) & u32(0xff))]++
	}
	first := data[0]
	mut passes_done := 0
	for p in 0 .. 4 {
		base := p * 256
		shift := u32(p * 8)
		first_digit := int((first >> shift) & u32(0xff))
		if hist[base + first_digit] == n {
			continue
		}
		mut sum := 0
		for b in 0 .. 256 {
			c := hist[base + b]
			hist[base + b] = sum
			sum += c
		}
		if (passes_done & 1) == 0 {
			for i := 0; i < n; i++ {
				v := data[i]
				d := base + int((v >> shift) & u32(0xff))
				pos := hist[d]
				scratch[pos] = v
				hist[d] = pos + 1
			}
		} else {
			for i := 0; i < n; i++ {
				v := scratch[i]
				d := base + int((v >> shift) & u32(0xff))
				pos := hist[d]
				data[pos] = v
				hist[d] = pos + 1
			}
		}
		passes_done++
	}
	if (passes_done & 1) == 1 {
		for i := 0; i < n; i++ {
			data[i] = scratch[i]
		}
	}
}

// radix_sort_u64_into stably sorts data in ascending order using an 8-bit LSD
// radix sort and caller-supplied scratch (0 heap allocations).
// Skips constant byte passes and restores data if the executed pass count is odd.
// Fails atomically with err_buffer_too_small if scratch.len < data.len, or
// err_invalid_config if data and scratch overlap.
pub fn radix_sort_u64_into(mut data []u64, mut scratch []u64) ! {
	n := data.len
	check_radix_buffers(data.data, n, scratch.data, scratch.len, u64(sizeof(u64)))!
	if n <= 1 {
		return
	}
	if n <= radix_sort_insertion_cutoff {
		insertion_sort_u64(mut data)
		return
	}
	mut hist := [2048]int{}
	for i := 0; i < n; i++ {
		v := data[i]
		hist[int(v & u64(0xff))]++
		hist[256 + int((v >> 8) & u64(0xff))]++
		hist[512 + int((v >> 16) & u64(0xff))]++
		hist[768 + int((v >> 24) & u64(0xff))]++
		hist[1024 + int((v >> 32) & u64(0xff))]++
		hist[1280 + int((v >> 40) & u64(0xff))]++
		hist[1536 + int((v >> 48) & u64(0xff))]++
		hist[1792 + int((v >> 56) & u64(0xff))]++
	}
	first := data[0]
	mut passes_done := 0
	for p in 0 .. 8 {
		base := p * 256
		shift := u64(p * 8)
		first_digit := int((first >> shift) & u64(0xff))
		if hist[base + first_digit] == n {
			continue
		}
		mut sum := 0
		for b in 0 .. 256 {
			c := hist[base + b]
			hist[base + b] = sum
			sum += c
		}
		if (passes_done & 1) == 0 {
			for i := 0; i < n; i++ {
				v := data[i]
				d := base + int((v >> shift) & u64(0xff))
				pos := hist[d]
				scratch[pos] = v
				hist[d] = pos + 1
			}
		} else {
			for i := 0; i < n; i++ {
				v := scratch[i]
				d := base + int((v >> shift) & u64(0xff))
				pos := hist[d]
				data[pos] = v
				hist[d] = pos + 1
			}
		}
		passes_done++
	}
	if (passes_done & 1) == 1 {
		for i := 0; i < n; i++ {
			data[i] = scratch[i]
		}
	}
}

// radix_sort_entries_u32_into stably sorts key+index pairs by ascending key
// using an 8-bit LSD radix sort (0 heap allocations). Preserves relative order
// of equal keys across all combinations of skipped constant digits.
pub fn radix_sort_entries_u32_into(mut data []RadixEntryU32, mut scratch []RadixEntryU32) ! {
	n := data.len
	check_radix_buffers(data.data, n, scratch.data, scratch.len, u64(sizeof(RadixEntryU32)))!
	if n <= 1 {
		return
	}
	if n <= radix_sort_insertion_cutoff {
		insertion_sort_entries_u32(mut data)
		return
	}
	mut hist := [1024]int{}
	for i := 0; i < n; i++ {
		v := data[i].key
		hist[int(v & u32(0xff))]++
		hist[256 + int((v >> 8) & u32(0xff))]++
		hist[512 + int((v >> 16) & u32(0xff))]++
		hist[768 + int((v >> 24) & u32(0xff))]++
	}
	first := data[0].key
	mut passes_done := 0
	for p in 0 .. 4 {
		base := p * 256
		shift := u32(p * 8)
		first_digit := int((first >> shift) & u32(0xff))
		if hist[base + first_digit] == n {
			continue
		}
		mut sum := 0
		for b in 0 .. 256 {
			c := hist[base + b]
			hist[base + b] = sum
			sum += c
		}
		if (passes_done & 1) == 0 {
			for i := 0; i < n; i++ {
				e := data[i]
				d := base + int((e.key >> shift) & u32(0xff))
				pos := hist[d]
				scratch[pos] = e
				hist[d] = pos + 1
			}
		} else {
			for i := 0; i < n; i++ {
				e := scratch[i]
				d := base + int((e.key >> shift) & u32(0xff))
				pos := hist[d]
				data[pos] = e
				hist[d] = pos + 1
			}
		}
		passes_done++
	}
	if (passes_done & 1) == 1 {
		for i := 0; i < n; i++ {
			data[i] = scratch[i]
		}
	}
}

// radix_sort_entries_u64_into stably sorts key+index pairs by ascending key
// using an 8-bit LSD radix sort (0 heap allocations). Preserves relative order
// of equal keys across all combinations of skipped constant digits.
pub fn radix_sort_entries_u64_into(mut data []RadixEntryU64, mut scratch []RadixEntryU64) ! {
	n := data.len
	check_radix_buffers(data.data, n, scratch.data, scratch.len, u64(sizeof(RadixEntryU64)))!
	if n <= 1 {
		return
	}
	if n <= radix_sort_insertion_cutoff {
		insertion_sort_entries_u64(mut data)
		return
	}
	mut hist := [2048]int{}
	for i := 0; i < n; i++ {
		v := data[i].key
		hist[int(v & u64(0xff))]++
		hist[256 + int((v >> 8) & u64(0xff))]++
		hist[512 + int((v >> 16) & u64(0xff))]++
		hist[768 + int((v >> 24) & u64(0xff))]++
		hist[1024 + int((v >> 32) & u64(0xff))]++
		hist[1280 + int((v >> 40) & u64(0xff))]++
		hist[1536 + int((v >> 48) & u64(0xff))]++
		hist[1792 + int((v >> 56) & u64(0xff))]++
	}
	first := data[0].key
	mut passes_done := 0
	for p in 0 .. 8 {
		base := p * 256
		shift := u64(p * 8)
		first_digit := int((first >> shift) & u64(0xff))
		if hist[base + first_digit] == n {
			continue
		}
		mut sum := 0
		for b in 0 .. 256 {
			c := hist[base + b]
			hist[base + b] = sum
			sum += c
		}
		if (passes_done & 1) == 0 {
			for i := 0; i < n; i++ {
				e := data[i]
				d := base + int((e.key >> shift) & u64(0xff))
				pos := hist[d]
				scratch[pos] = e
				hist[d] = pos + 1
			}
		} else {
			for i := 0; i < n; i++ {
				e := scratch[i]
				d := base + int((e.key >> shift) & u64(0xff))
				pos := hist[d]
				data[pos] = e
				hist[d] = pos + 1
			}
		}
		passes_done++
	}
	if (passes_done & 1) == 1 {
		for i := 0; i < n; i++ {
			data[i] = scratch[i]
		}
	}
}
