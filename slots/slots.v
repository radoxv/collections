// Module slots provides generational handles (`Handle`), ABA-protected slot maps
// (`SlotMap[T]`), O(1) dense/sparse entity maps (`SparseSet[T]`), and
// generation-checked packed dense stores (`DenseStore[T]`).
// The stores own their backing storage, not the resources referenced by T.
// Removal, replacement, clear, and destroy do not run element destructors.
// Under -gc none, use plain values (POD) or externally owned views whose
// backing outlives every stored or returned value that borrows it.
// Runtime dependencies: `memory`, `base.errors`, `sync.stdatomic` only.
module slots

import memory
import base.errors
import sync.stdatomic

// Local stable error codes for module slots (20100..20199).
pub const err_invalid_config = 20101
pub const err_uninitialized = 20102
pub const err_exhausted = 20103
pub const err_invalid_handle = 20104
pub const err_store_mismatch = 20105
pub const err_stale_handle = 20106
pub const err_out_of_bounds = 20107
pub const err_duplicate_id = 20108
pub const err_not_found = 20109
pub const err_overflow = 20110

const slot_free = u8(0)
const slot_occupied = u8(1)
const slot_retired = u8(2)
const max_u32_count = u64(max_u32) + 1

struct StoreIdCounter {
mut:
	next u64 = 1
}

const store_id_counter = StoreIdCounter{}

fn next_store_id() !u64 {
	ptr := unsafe { &u64(&store_id_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == max_u64 {
			return errors.new_literal(err_overflow, .invalid_input, 'store id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

fn alloc_buffer[T](count int) !memory.Buffer[T] {
	if buf := memory.buffer[T](count) {
		return buf
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'allocation size overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'buffer allocation failed')
	}
}

// WrapPolicy controls slot generation behavior when reaching `max_generation`.
// Zero value `.unset` fails closed with `err_invalid_config`.
pub enum WrapPolicy {
	unset
	retire_slot
	wrap_nonzero
}

// Handle is an opaque generational handle bound to its originating store.
// Zero value `Handle{}` is always invalid (`is_valid() == false`).
pub struct Handle {
	store_id   u64
	index      u32
	generation u32
}

// is_valid reports whether h has a non-zero store_id and generation.
pub fn (h Handle) is_valid() bool {
	return h.store_id != 0 && h.generation != 0
}

// index returns the slot index encoded in h.
pub fn (h Handle) index() u32 {
	return h.index
}

// generation returns the generation encoded in h.
pub fn (h Handle) generation() u32 {
	return h.generation
}

// store_id returns the originating store ID encoded in h.
pub fn (h Handle) store_id() u64 {
	return h.store_id
}

// equals reports whether h and other have identical store_id, index, and generation.
pub fn (h Handle) equals(other Handle) bool {
	return h.store_id == other.store_id && h.index == other.index
		&& h.generation == other.generation
}

// SlotMapConfig configures `SlotMap[T]` and `DenseStore[T]`.
pub struct SlotMapConfig {
pub:
	capacity       int
	max_generation u32
	wrap_policy    WrapPolicy
	zero_on_remove bool
}

// SlotEntry[T] pairs a live `Handle` with its value during `SlotMap[T]` iteration.
pub struct SlotEntry[T] {
pub:
	handle Handle
	value  T
}

struct SlotMeta {
	generation u32
	state      u8
}

// SlotMap[T] is a fixed-capacity generational free-list store.
// Not thread-safe. Single owner (`destroy()` idempotent under `-gc none`).
pub struct SlotMap[T] {
mut:
	meta           memory.Buffer[SlotMeta]
	values         memory.Buffer[T]
	free_stack     memory.Buffer[u32]
	sid            u64
	cap_val        int
	count          int
	free_len       int
	retired_len    int
	max_gen        u32
	wrap_policy    WrapPolicy
	zero_on_remove bool
}

// SlotMapIter[T] is a non-owning iterator over live entries of `SlotMap[T]`.
// Invalidated on any mutation or `destroy()`. Has no `destroy()` method.
pub struct SlotMapIter[T] {
	meta_ptr   &SlotMeta = unsafe { nil }
	values_ptr &T        = unsafe { nil }
	store_id   u64
	cap_val    int
mut:
	cursor int
}

// new_slot_map constructs a fixed-capacity `SlotMap[T]`.
pub fn new_slot_map[T](cfg SlotMapConfig) !SlotMap[T] {
	if cfg.capacity < 1 || cfg.max_generation == 0 || cfg.wrap_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid slot map config')
	}
	if u64(cfg.capacity) > max_u32_count {
		return errors.new_literal(err_overflow, .invalid_input, 'slot map capacity exceeds u32 index range')
	}
	mut meta := alloc_buffer[SlotMeta](cfg.capacity)!
	mut ok := false
	defer {
		if !ok {
			meta.destroy()
		}
	}
	mut values := alloc_buffer[T](cfg.capacity)!
	defer {
		if !ok {
			values.destroy()
		}
	}
	mut free_stack := alloc_buffer[u32](cfg.capacity)!
	defer {
		if !ok {
			free_stack.destroy()
		}
	}
	for i in 0 .. cfg.capacity {
		meta.set(i, SlotMeta{
			generation: 1
			state:      slot_free
		})!
		free_stack.set(i, u32(cfg.capacity - 1 - i))!
	}
	sid := next_store_id()!
	ok = true
	return SlotMap[T]{
		meta:           meta
		values:         values
		free_stack:     free_stack
		sid:            sid
		cap_val:        cfg.capacity
		count:          0
		free_len:       cfg.capacity
		retired_len:    0
		max_gen:        cfg.max_generation
		wrap_policy:    cfg.wrap_policy
		zero_on_remove: cfg.zero_on_remove
	}
}

fn (s &SlotMap[T]) is_initialized() bool {
	return s.sid != 0 && s.cap_val > 0 && s.meta.is_valid() && s.values.is_valid()
		&& s.free_stack.is_valid()
}

fn (s &SlotMap[T]) validate_slot(h Handle) !(int, SlotMeta) {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized slot map')
	}
	if !h.is_valid() {
		return errors.new_literal(err_invalid_handle, .invalid_input, 'invalid handle')
	}
	if h.store_id != s.sid {
		return errors.new_literal(err_store_mismatch, .conflict, 'handle belongs to a different store')
	}
	if u64(h.index) >= u64(s.cap_val) {
		return errors.new_literal(err_invalid_handle, .invalid_input, 'handle index out of range')
	}
	idx := int(h.index)
	m := s.meta.at(idx)!
	if m.state != slot_occupied || m.generation != h.generation {
		return errors.new_literal(err_stale_handle, .conflict, 'stale handle')
	}
	return idx, m
}

// insert stores value in an available slot and returns its generational Handle.
pub fn (mut s SlotMap[T]) insert(value T) !Handle {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized slot map')
	}
	if s.free_len == 0 {
		return errors.new_literal(err_exhausted, .limit_exceeded, 'slot map exhausted')
	}
	slot_idx := int(s.free_stack.at(s.free_len - 1)!)
	m := s.meta.at(slot_idx)!
	s.values.set(slot_idx, value)!
	s.meta.set(slot_idx, SlotMeta{
		generation: m.generation
		state:      slot_occupied
	})!
	s.free_len--
	s.count++
	return Handle{
		store_id:   s.sid
		index:      u32(slot_idx)
		generation: m.generation
	}
}

fn (s &SlotMap[T]) live_index(h Handle) int {
	if !s.is_initialized() || !h.is_valid() || h.store_id != s.sid
		|| u64(h.index) >= u64(s.cap_val) {
		return -1
	}
	idx := int(h.index)
	if m := s.meta.at(idx) {
		if m.state == slot_occupied && m.generation == h.generation {
			return idx
		}
	} else {
		errors.destroy_error(err)
	}
	return -1
}

// get returns the value associated with h, or none if h is invalid/stale/foreign.
pub fn (s &SlotMap[T]) get(h Handle) ?T {
	idx := s.live_index(h)
	if idx < 0 {
		return none
	}
	if val := s.values.at(idx) {
		return val
	} else {
		errors.destroy_error(err)
		return none
	}
}

// get_checked returns the value associated with h or a specific handle error.
pub fn (s &SlotMap[T]) get_checked(h Handle) !T {
	idx, _ := s.validate_slot(h)!
	return s.values.at(idx)!
}

// validate checks handle validity without copying T.
pub fn (s &SlotMap[T]) validate(h Handle) ! {
	_, _ := s.validate_slot(h)!
}

// contains reports whether h refers to a live entry in s.
pub fn (s &SlotMap[T]) contains(h Handle) bool {
	return s.live_index(h) >= 0
}

// replace overwrites the live entry at h, failing atomically on invalid/stale/foreign handle.
pub fn (mut s SlotMap[T]) replace(h Handle, value T) ! {
	idx, _ := s.validate_slot(h)!
	s.values.set(idx, value)!
}

fn (mut s SlotMap[T]) release_slot(idx int, cur_gen u32) ! {
	if s.zero_on_remove {
		val_view := s.values.view(idx, idx + 1)!
		addr := val_view.address()!
		unsafe { vmemset(voidptr(addr), 0, int(sizeof(T))) }
	}
	if cur_gen >= s.max_gen {
		if s.wrap_policy == .retire_slot {
			s.meta.set(idx, SlotMeta{
				generation: cur_gen
				state:      slot_retired
			})!
			s.retired_len++
		} else {
			s.meta.set(idx, SlotMeta{
				generation: 1
				state:      slot_free
			})!
			s.free_stack.set(s.free_len, u32(idx))!
			s.free_len++
		}
	} else {
		s.meta.set(idx, SlotMeta{
			generation: cur_gen + 1
			state:      slot_free
		})!
		s.free_stack.set(s.free_len, u32(idx))!
		s.free_len++
	}
}

// remove deletes the live entry at h, returns its value, and advances/retires the slot.
pub fn (mut s SlotMap[T]) remove(h Handle) !T {
	idx, m := s.validate_slot(h)!
	val := s.values.at(idx)!
	s.release_slot(idx, m.generation)!
	s.count--
	return val
}

// iter returns a non-owning iterator over live entries of s.
pub fn (s &SlotMap[T]) iter() SlotMapIter[T] {
	if !s.is_initialized() {
		return SlotMapIter[T]{}
	}
	mut m_addr := u64(0)
	mut v_addr := u64(0)
	if mv := s.meta.as_view() {
		if addr := mv.address() {
			m_addr = addr
		} else {
			errors.destroy_error(err)
			return SlotMapIter[T]{}
		}
	} else {
		errors.destroy_error(err)
		return SlotMapIter[T]{}
	}
	if vv := s.values.as_view() {
		if addr := vv.address() {
			v_addr = addr
		} else {
			errors.destroy_error(err)
			return SlotMapIter[T]{}
		}
	} else {
		errors.destroy_error(err)
		return SlotMapIter[T]{}
	}
	return SlotMapIter[T]{
		meta_ptr:   unsafe { &SlotMeta(voidptr(m_addr)) }
		values_ptr: unsafe { &T(voidptr(v_addr)) }
		store_id:   s.sid
		cap_val:    s.cap_val
		cursor:     0
	}
}

// next yields the next live `SlotEntry[T]` or `none` when exhausted.
pub fn (mut it SlotMapIter[T]) next() ?SlotEntry[T] {
	if it.meta_ptr == unsafe { nil } || it.values_ptr == unsafe { nil } || it.store_id == 0 {
		return none
	}
	for it.cursor < it.cap_val {
		idx := it.cursor
		it.cursor++
		m := unsafe { it.meta_ptr[idx] }
		if m.state == slot_occupied {
			val := unsafe { it.values_ptr[idx] }
			return SlotEntry[T]{
				handle: Handle{
					store_id:   it.store_id
					index:      u32(idx)
					generation: m.generation
				}
				value:  val
			}
		}
	}
	return none
}

// len returns the number of live entries.
pub fn (s &SlotMap[T]) len() int {
	return if s.is_initialized() { s.count } else { 0 }
}

// cap returns the slot capacity.
pub fn (s &SlotMap[T]) cap() int {
	return if s.is_initialized() { s.cap_val } else { 0 }
}

// free_count returns the number of currently available free slots.
pub fn (s &SlotMap[T]) free_count() int {
	return if s.is_initialized() { s.free_len } else { 0 }
}

// retired_count returns the number of permanently retired slots.
pub fn (s &SlotMap[T]) retired_count() int {
	return if s.is_initialized() { s.retired_len } else { 0 }
}

// store_id returns the unique store identifier (0 if uninitialized/destroyed).
pub fn (s &SlotMap[T]) store_id() u64 {
	return if s.is_initialized() { s.sid } else { 0 }
}

// is_empty reports whether s has zero live entries.
pub fn (s &SlotMap[T]) is_empty() bool {
	return s.len() == 0
}

// clear removes all live entries, advancing each occupied slot's generation per `wrap_policy`.
pub fn (mut s SlotMap[T]) clear() {
	if !s.is_initialized() || s.count == 0 {
		return
	}
	for i in 0 .. s.cap_val {
		if m := s.meta.at(i) {
			if m.state == slot_occupied {
				if _ := s.release_slot(i, m.generation) {
				} else {
					errors.destroy_error(err)
					return
				}
			}
		} else {
			errors.destroy_error(err)
			return
		}
	}
	s.count = 0
}

// destroy releases all backing buffers idempotently.
pub fn (mut s SlotMap[T]) destroy() {
	s.meta.destroy()
	s.values.destroy()
	s.free_stack.destroy()
	s = SlotMap[T]{}
}

// SparseSetConfig configures `SparseSet[T]`.
pub struct SparseSetConfig {
pub:
	universe int
	capacity int
}

// SparseSet[T] provides O(1) lookup, O(1) swap-removal, and densely packed iteration
// keyed by bounded `u32` IDs in `[0, universe)`. Not thread-safe; single owner.
pub struct SparseSet[T] {
mut:
	sparse      memory.Buffer[u32]
	dense_id    memory.Buffer[u32]
	dense_val   memory.Buffer[T]
	count       int
	cap_val     int
	univ_val    int
	initialized bool
}

// new_sparse_set constructs a `SparseSet[T]` with `1 <= capacity <= universe`.
pub fn new_sparse_set[T](cfg SparseSetConfig) !SparseSet[T] {
	if cfg.universe < 1 || cfg.capacity < 1 || cfg.capacity > cfg.universe {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid sparse set config')
	}
	if u64(cfg.universe) > max_u32_count {
		return errors.new_literal(err_overflow, .invalid_input, 'sparse set universe exceeds u32 index range')
	}
	mut sparse := alloc_buffer[u32](cfg.universe)!
	mut ok := false
	defer {
		if !ok {
			sparse.destroy()
		}
	}
	mut dense_id := alloc_buffer[u32](cfg.capacity)!
	defer {
		if !ok {
			dense_id.destroy()
		}
	}
	mut dense_val := alloc_buffer[T](cfg.capacity)!
	defer {
		if !ok {
			dense_val.destroy()
		}
	}
	ok = true
	return SparseSet[T]{
		sparse:      sparse
		dense_id:    dense_id
		dense_val:   dense_val
		count:       0
		cap_val:     cfg.capacity
		univ_val:    cfg.universe
		initialized: true
	}
}

fn (s &SparseSet[T]) is_initialized() bool {
	return s.initialized && s.cap_val > 0 && s.univ_val > 0 && s.sparse.is_valid()
		&& s.dense_id.is_valid() && s.dense_val.is_valid()
}

// contains reports whether id is currently present in s.
pub fn (s &SparseSet[T]) contains(id u32) bool {
	if !s.is_initialized() || u64(id) >= u64(s.univ_val) {
		return false
	}
	if didx := s.sparse.at(int(id)) {
		if int(didx) >= s.count {
			return false
		}
		if stored_id := s.dense_id.at(int(didx)) {
			return stored_id == id
		} else {
			errors.destroy_error(err)
			return false
		}
	} else {
		errors.destroy_error(err)
		return false
	}
}

// insert adds a new unique id and value, failing on OOB, duplicate, or capacity exhaustion.
pub fn (mut s SparseSet[T]) insert(id u32, value T) ! {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized sparse set')
	}
	if u64(id) >= u64(s.univ_val) {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'sparse set id out of universe')
	}
	if s.contains(id) {
		return errors.new_literal(err_duplicate_id, .conflict, 'duplicate sparse set id')
	}
	if s.count >= s.cap_val {
		return errors.new_literal(err_exhausted, .limit_exceeded, 'sparse set exhausted')
	}
	didx := s.count
	s.dense_id.set(didx, id)!
	s.dense_val.set(didx, value)!
	s.sparse.set(int(id), u32(didx))!
	s.count++
}

// set upserts id with value within `[0, universe)` and capacity.
pub fn (mut s SparseSet[T]) set(id u32, value T) ! {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized sparse set')
	}
	if u64(id) >= u64(s.univ_val) {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'sparse set id out of universe')
	}
	if s.contains(id) {
		didx := int(s.sparse.at(int(id))!)
		s.dense_val.set(didx, value)!
		return
	}
	if s.count >= s.cap_val {
		return errors.new_literal(err_exhausted, .limit_exceeded, 'sparse set exhausted')
	}
	didx := s.count
	s.dense_id.set(didx, id)!
	s.dense_val.set(didx, value)!
	s.sparse.set(int(id), u32(didx))!
	s.count++
}

// get returns the value associated with id, or none if absent or OOB.
pub fn (s &SparseSet[T]) get(id u32) ?T {
	if !s.contains(id) {
		return none
	}
	if didx := s.sparse.at(int(id)) {
		if val := s.dense_val.at(int(didx)) {
			return val
		} else {
			errors.destroy_error(err)
			return none
		}
	} else {
		errors.destroy_error(err)
		return none
	}
}

// remove swap-removes id, preserving the sparse/dense inverse bijection.
pub fn (mut s SparseSet[T]) remove(id u32) !T {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized sparse set')
	}
	if u64(id) >= u64(s.univ_val) {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'sparse set id out of universe')
	}
	if !s.contains(id) {
		return errors.new_literal(err_not_found, .not_found, 'sparse set id not found')
	}
	didx := int(s.sparse.at(int(id))!)
	val := s.dense_val.at(didx)!
	last := s.count - 1
	if didx < last {
		moved_id := s.dense_id.at(last)!
		moved_val := s.dense_val.at(last)!
		s.dense_id.set(didx, moved_id)!
		s.dense_val.set(didx, moved_val)!
		s.sparse.set(int(moved_id), u32(didx))!
	}
	s.count = last
	return val
}

// dense_values returns a borrowed view of packed live values valid until next mutation/destroy.
pub fn (s &SparseSet[T]) dense_values() !memory.View[T] {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized sparse set')
	}
	return s.dense_val.view(0, s.count)
}

// dense_ids returns a borrowed view of packed live IDs valid until next mutation/destroy.
pub fn (s &SparseSet[T]) dense_ids() !memory.View[u32] {
	if !s.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized sparse set')
	}
	return s.dense_id.view(0, s.count)
}

// len returns the number of live entries.
pub fn (s &SparseSet[T]) len() int {
	return if s.is_initialized() { s.count } else { 0 }
}

// cap returns the maximum number of live entries.
pub fn (s &SparseSet[T]) cap() int {
	return if s.is_initialized() { s.cap_val } else { 0 }
}

// universe returns the exclusive upper bound on valid IDs.
pub fn (s &SparseSet[T]) universe() int {
	return if s.is_initialized() { s.univ_val } else { 0 }
}

// is_empty reports whether s contains zero entries.
pub fn (s &SparseSet[T]) is_empty() bool {
	return s.len() == 0
}

// clear removes all entries while retaining capacity.
pub fn (mut s SparseSet[T]) clear() {
	if s.is_initialized() {
		s.count = 0
	}
}

// destroy releases all backing buffers idempotently.
pub fn (mut s SparseSet[T]) destroy() {
	s.sparse.destroy()
	s.dense_id.destroy()
	s.dense_val.destroy()
	s = SparseSet[T]{}
}

struct DenseSlotMeta {
	generation u32
	dense_idx  u32
	state      u8
}

// DenseStore[T] combines generational `Handle` indirection with contiguous
// densely packed `T` storage and O(1) swap-removal. Not thread-safe; single owner.
pub struct DenseStore[T] {
mut:
	slots          memory.Buffer[DenseSlotMeta]
	dense_vals     memory.Buffer[T]
	dense_slots    memory.Buffer[u32]
	free_stack     memory.Buffer[u32]
	sid            u64
	cap_val        int
	count          int
	free_len       int
	retired_len    int
	max_gen        u32
	wrap_policy    WrapPolicy
	zero_on_remove bool
}

// new_dense_store constructs a fixed-capacity `DenseStore[T]`.
pub fn new_dense_store[T](cfg SlotMapConfig) !DenseStore[T] {
	if cfg.capacity < 1 || cfg.max_generation == 0 || cfg.wrap_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid dense store config')
	}
	if u64(cfg.capacity) > max_u32_count {
		return errors.new_literal(err_overflow, .invalid_input, 'dense store capacity exceeds u32 index range')
	}
	mut slots := alloc_buffer[DenseSlotMeta](cfg.capacity)!
	mut ok := false
	defer {
		if !ok {
			slots.destroy()
		}
	}
	mut dense_vals := alloc_buffer[T](cfg.capacity)!
	defer {
		if !ok {
			dense_vals.destroy()
		}
	}
	mut dense_slots := alloc_buffer[u32](cfg.capacity)!
	defer {
		if !ok {
			dense_slots.destroy()
		}
	}
	mut free_stack := alloc_buffer[u32](cfg.capacity)!
	defer {
		if !ok {
			free_stack.destroy()
		}
	}
	for i in 0 .. cfg.capacity {
		slots.set(i, DenseSlotMeta{
			generation: 1
			dense_idx:  0
			state:      slot_free
		})!
		free_stack.set(i, u32(cfg.capacity - 1 - i))!
	}
	sid := next_store_id()!
	ok = true
	return DenseStore[T]{
		slots:          slots
		dense_vals:     dense_vals
		dense_slots:    dense_slots
		free_stack:     free_stack
		sid:            sid
		cap_val:        cfg.capacity
		count:          0
		free_len:       cfg.capacity
		retired_len:    0
		max_gen:        cfg.max_generation
		wrap_policy:    cfg.wrap_policy
		zero_on_remove: cfg.zero_on_remove
	}
}

fn (d &DenseStore[T]) is_initialized() bool {
	return d.sid != 0 && d.cap_val > 0 && d.slots.is_valid() && d.dense_vals.is_valid()
		&& d.dense_slots.is_valid() && d.free_stack.is_valid()
}

fn (d &DenseStore[T]) validate_slot(h Handle) !(int, DenseSlotMeta) {
	if !d.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized dense store')
	}
	if !h.is_valid() {
		return errors.new_literal(err_invalid_handle, .invalid_input, 'invalid handle')
	}
	if h.store_id != d.sid {
		return errors.new_literal(err_store_mismatch, .conflict, 'handle belongs to a different store')
	}
	if u64(h.index) >= u64(d.cap_val) {
		return errors.new_literal(err_invalid_handle, .invalid_input, 'handle index out of range')
	}
	idx := int(h.index)
	sm := d.slots.at(idx)!
	if sm.state != slot_occupied || sm.generation != h.generation {
		return errors.new_literal(err_stale_handle, .conflict, 'stale handle')
	}
	return idx, sm
}

// insert stores value and returns its generational Handle.
pub fn (mut d DenseStore[T]) insert(value T) !Handle {
	if !d.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized dense store')
	}
	if d.free_len == 0 {
		return errors.new_literal(err_exhausted, .limit_exceeded, 'dense store exhausted')
	}
	slot_idx := int(d.free_stack.at(d.free_len - 1)!)
	sm := d.slots.at(slot_idx)!
	didx := d.count
	d.dense_vals.set(didx, value)!
	d.dense_slots.set(didx, u32(slot_idx))!
	d.slots.set(slot_idx, DenseSlotMeta{
		generation: sm.generation
		dense_idx:  u32(didx)
		state:      slot_occupied
	})!
	d.free_len--
	d.count++
	return Handle{
		store_id:   d.sid
		index:      u32(slot_idx)
		generation: sm.generation
	}
}

fn (d &DenseStore[T]) live_dense_index(h Handle) int {
	if !d.is_initialized() || !h.is_valid() || h.store_id != d.sid
		|| u64(h.index) >= u64(d.cap_val) {
		return -1
	}
	if sm := d.slots.at(int(h.index)) {
		if sm.state == slot_occupied && sm.generation == h.generation {
			return int(sm.dense_idx)
		}
	} else {
		errors.destroy_error(err)
	}
	return -1
}

// get returns the value associated with h, or none if h is invalid/stale/foreign.
pub fn (d &DenseStore[T]) get(h Handle) ?T {
	didx := d.live_dense_index(h)
	if didx < 0 {
		return none
	}
	if val := d.dense_vals.at(didx) {
		return val
	} else {
		errors.destroy_error(err)
		return none
	}
}

// get_checked returns the value associated with h or a specific handle error.
pub fn (d &DenseStore[T]) get_checked(h Handle) !T {
	_, sm := d.validate_slot(h)!
	return d.dense_vals.at(int(sm.dense_idx))!
}

// contains reports whether h refers to a live entry in d.
pub fn (d &DenseStore[T]) contains(h Handle) bool {
	return d.live_dense_index(h) >= 0
}

// replace overwrites the live entry at h, failing atomically on invalid/stale/foreign handle.
pub fn (mut d DenseStore[T]) replace(h Handle, value T) ! {
	_, sm := d.validate_slot(h)!
	d.dense_vals.set(int(sm.dense_idx), value)!
}

fn (mut d DenseStore[T]) release_slot_meta(slot_idx int, cur_gen u32) ! {
	if cur_gen >= d.max_gen {
		if d.wrap_policy == .retire_slot {
			d.slots.set(slot_idx, DenseSlotMeta{
				generation: cur_gen
				dense_idx:  0
				state:      slot_retired
			})!
			d.retired_len++
		} else {
			d.slots.set(slot_idx, DenseSlotMeta{
				generation: 1
				dense_idx:  0
				state:      slot_free
			})!
			d.free_stack.set(d.free_len, u32(slot_idx))!
			d.free_len++
		}
	} else {
		d.slots.set(slot_idx, DenseSlotMeta{
			generation: cur_gen + 1
			dense_idx:  0
			state:      slot_free
		})!
		d.free_stack.set(d.free_len, u32(slot_idx))!
		d.free_len++
	}
}

// swap_remove_at removes the entry at dense_idx, updates any moved entry's mapping,
// invalidates the removed handle per `wrap_policy`, and returns `(removed_handle, removed_value)`.
pub fn (mut d DenseStore[T]) swap_remove_at(dense_idx int) !(Handle, T) {
	if !d.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized dense store')
	}
	if dense_idx < 0 || dense_idx >= d.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'dense index out of bounds')
	}
	slot_idx := int(d.dense_slots.at(dense_idx)!)
	sm := d.slots.at(slot_idx)!
	removed_handle := Handle{
		store_id:   d.sid
		index:      u32(slot_idx)
		generation: sm.generation
	}
	removed_val := d.dense_vals.at(dense_idx)!
	last := d.count - 1
	if dense_idx < last {
		moved_slot := int(d.dense_slots.at(last)!)
		moved_val := d.dense_vals.at(last)!
		moved_sm := d.slots.at(moved_slot)!
		d.dense_vals.set(dense_idx, moved_val)!
		d.dense_slots.set(dense_idx, u32(moved_slot))!
		d.slots.set(moved_slot, DenseSlotMeta{
			generation: moved_sm.generation
			dense_idx:  u32(dense_idx)
			state:      slot_occupied
		})!
	}
	if d.zero_on_remove {
		val_view := d.dense_vals.view(last, last + 1)!
		addr := val_view.address()!
		unsafe { vmemset(voidptr(addr), 0, int(sizeof(T))) }
	}
	d.count = last
	d.release_slot_meta(slot_idx, sm.generation)!
	return removed_handle, removed_val
}

// remove deletes the live entry at h via O(1) swap-remove and returns its value.
pub fn (mut d DenseStore[T]) remove(h Handle) !T {
	_, sm := d.validate_slot(h)!
	_, val := d.swap_remove_at(int(sm.dense_idx))!
	return val
}

// dense_view returns a contiguous borrowed view over all live values in `[0, len)`.
pub fn (d &DenseStore[T]) dense_view() !memory.View[T] {
	if !d.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized dense store')
	}
	return d.dense_vals.view(0, d.count)
}

// handle_at returns the Handle corresponding to dense_idx in `[0, len)`.
pub fn (d &DenseStore[T]) handle_at(dense_idx int) !Handle {
	if !d.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized dense store')
	}
	if dense_idx < 0 || dense_idx >= d.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'dense index out of bounds')
	}
	slot_idx := int(d.dense_slots.at(dense_idx)!)
	sm := d.slots.at(slot_idx)!
	return Handle{
		store_id:   d.sid
		index:      u32(slot_idx)
		generation: sm.generation
	}
}

// len returns the number of live entries.
pub fn (d &DenseStore[T]) len() int {
	return if d.is_initialized() { d.count } else { 0 }
}

// cap returns the slot capacity.
pub fn (d &DenseStore[T]) cap() int {
	return if d.is_initialized() { d.cap_val } else { 0 }
}

// free_count returns the number of currently available free slots.
pub fn (d &DenseStore[T]) free_count() int {
	return if d.is_initialized() { d.free_len } else { 0 }
}

// retired_count returns the number of permanently retired slots.
pub fn (d &DenseStore[T]) retired_count() int {
	return if d.is_initialized() { d.retired_len } else { 0 }
}

// store_id returns the unique store identifier (0 if uninitialized/destroyed).
pub fn (d &DenseStore[T]) store_id() u64 {
	return if d.is_initialized() { d.sid } else { 0 }
}

// clear removes all live entries, advancing each occupied slot's generation per `wrap_policy`.
pub fn (mut d DenseStore[T]) clear() {
	if !d.is_initialized() || d.count == 0 {
		return
	}
	for i in 0 .. d.count {
		mut slot_idx := -1
		if raw_slot := d.dense_slots.at(i) {
			slot_idx = int(raw_slot)
		} else {
			errors.destroy_error(err)
			return
		}
		mut cur_gen := u32(0)
		if sm := d.slots.at(slot_idx) {
			cur_gen = sm.generation
		} else {
			errors.destroy_error(err)
			return
		}
		if d.zero_on_remove {
			if val_view := d.dense_vals.view(i, i + 1) {
				if addr := val_view.address() {
					unsafe { vmemset(voidptr(addr), 0, int(sizeof(T))) }
				} else {
					errors.destroy_error(err)
					return
				}
			} else {
				errors.destroy_error(err)
				return
			}
		}
		if _ := d.release_slot_meta(slot_idx, cur_gen) {
		} else {
			errors.destroy_error(err)
			return
		}
	}
	d.count = 0
}

// destroy releases all backing buffers idempotently.
pub fn (mut d DenseStore[T]) destroy() {
	d.slots.destroy()
	d.dense_vals.destroy()
	d.dense_slots.destroy()
	d.free_stack.destroy()
	d = DenseStore[T]{}
}
