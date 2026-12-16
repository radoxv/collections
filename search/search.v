// Module search provides static search structures over explicitly ordered
// sequences with portable local V layouts: `SortedView[T]`, `Eytzinger[T]`,
// block-layout `ImplicitBTree[T]`, collation-explicit `PrefixIndex`, and
// compressed monotone `EliasFano`.
// Runtime dependencies: `collections`, `collections.text`, `collections.bitset`,
// `memory`, `base.errors`, `math.bits`.
module search

import collections
import collections.bitset
import collections.text
import memory
import base.errors
import math.bits

// Local stable error codes for module search (21100..21199).
pub const err_invalid_config = 21101
pub const err_uninitialized = 21102
pub const err_not_sorted = 21103
pub const err_out_of_bounds = 21104
pub const err_invalid_utf8 = 21105
pub const err_overflow = 21106
pub const err_buffer_too_small = 21107

const search_gallop_ratio_threshold = 16

// IndexRange represents a half-open `[start, end)` index range.
pub struct IndexRange {
pub:
	start int
	end   int
}

// len returns the number of indices in the range (`end - start`, or `0` if empty).
pub fn (r IndexRange) len() int {
	if r.end <= r.start {
		return 0
	}
	return r.end - r.start
}

// is_empty reports whether the range contains zero indices (`start >= end`).
pub fn (r IndexRange) is_empty() bool {
	return r.start >= r.end
}

// Collation selects string comparison semantics for `PrefixIndex`.
// Zero value `.unset` fails closed with `err_invalid_config`.
pub enum Collation {
	unset
	byte_lex
	ascii_ci
}

fn alloc_buffer[T](count int) !memory.Buffer[T] {
	if buf := memory.buffer[T](count) {
		return buf
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'index allocation size overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'index buffer allocation failed')
	}
}

// =============================================================================
// SortedView[T]
// =============================================================================

// SortedView is a non-owning read-only view over a caller-owned slice `items`
// whose non-decreasing order is verified at construction. Zero heap allocations.
pub struct SortedView[T] {
mut:
	items       []T
	cmp         collections.CompareFn[T] = unsafe { nil }
	initialized bool
}

// new_sorted_view validates that `cmp` is non-nil and `items` is non-decreasing.
pub fn new_sorted_view[T](items []T, cmp collections.CompareFn[T]) !SortedView[T] {
	if cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'sorted_view comparator must not be nil')
	}
	for i := 0; i + 1 < items.len; i++ {
		if cmp(items[i], items[i + 1]) > 0 {
			return errors.new_literal(err_not_sorted, .invalid_input, 'sorted_view input is not sorted')
		}
	}
	return SortedView[T]{
		items:       items
		cmp:         cmp
		initialized: true
	}
}

fn (v SortedView[T]) is_initialized() bool {
	return v.initialized && v.cmp != unsafe { nil }
}

// len returns the number of elements in the view.
pub fn (v SortedView[T]) len() int {
	if !v.is_initialized() {
		return 0
	}
	return v.items.len
}

// is_empty reports whether the view is empty.
pub fn (v SortedView[T]) is_empty() bool {
	return v.len() == 0
}

// lower_bound returns the smallest index `i in [0, len]` with `items[i] >= key`.
pub fn (v SortedView[T]) lower_bound(key T) int {
	if !v.is_initialized() || v.items.len == 0 {
		return 0
	}
	mut lo := 0
	mut hi := v.items.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if v.cmp(v.items[mid], key) < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// upper_bound returns the smallest index `i in [0, len]` with `items[i] > key`.
pub fn (v SortedView[T]) upper_bound(key T) int {
	if !v.is_initialized() || v.items.len == 0 {
		return 0
	}
	mut lo := 0
	mut hi := v.items.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if v.cmp(v.items[mid], key) <= 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// equal_range returns `[lower_bound(key), upper_bound(key))`.
pub fn (v SortedView[T]) equal_range(key T) IndexRange {
	return IndexRange{
		start: v.lower_bound(key)
		end:   v.upper_bound(key)
	}
}

// find returns the smallest index `i` where `cmp(items[i], key) == 0`, or `none`.
pub fn (v SortedView[T]) find(key T) ?int {
	if !v.is_initialized() || v.items.len == 0 {
		return none
	}
	idx := v.lower_bound(key)
	if idx < v.items.len && v.cmp(v.items[idx], key) == 0 {
		return idx
	}
	return none
}

// contains reports whether `key` exists in the view.
pub fn (v SortedView[T]) contains(key T) bool {
	return v.find(key) != none
}

// at returns the element at `index`, failing with `err_uninitialized` or `err_out_of_bounds`.
pub fn (v SortedView[T]) at(index int) !T {
	if !v.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'sorted_view is uninitialized')
	}
	if index < 0 || index >= v.items.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'sorted_view index out of bounds')
	}
	return v.items[index]
}

fn search_slices_overlap(a voidptr, a_bytes u64, b voidptr, b_bytes u64) bool {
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

fn gallop_lower_bound_slice[T](items []T, start int, target T, cmp collections.CompareFn[T]) int {
	n := items.len
	if start >= n {
		return n
	}
	if cmp(items[start], target) >= 0 {
		return start
	}
	mut lo := start
	mut step := 1
	mut hi := n
	for {
		rem := n - lo
		if step >= rem {
			hi = n
			break
		}
		probe := lo + step
		if cmp(items[probe], target) < 0 {
			lo = probe
			next_rem := n - lo
			if step <= next_rem >> 1 {
				step <<= 1
			} else {
				step = next_rem
			}
		} else {
			hi = probe
			break
		}
	}
	mut l := lo + 1
	mut r := hi
	for l < r {
		mid := l + (r - l) / 2
		if cmp(items[mid], target) < 0 {
			l = mid + 1
		} else {
			r = mid
		}
	}
	return l
}

fn count_intersect_sorted[T](small []T, large []T, cmp collections.CompareFn[T]) int {
	s_len := small.len
	l_len := large.len
	if s_len == 0 || l_len == 0 {
		return 0
	}
	mut n := 0
	if l_len / s_len >= search_gallop_ratio_threshold {
		mut ib := 0
		for ia := 0; ia < s_len && ib < l_len; ia++ {
			target := small[ia]
			ib = gallop_lower_bound_slice[T](large, ib, target, cmp)
			if ib < l_len && cmp(large[ib], target) == 0 {
				n++
				ib++
			}
		}
		return n
	}
	mut ia := 0
	mut ib := 0
	for ia < s_len && ib < l_len {
		c := cmp(small[ia], large[ib])
		if c == 0 {
			n++
			ia++
			ib++
		} else if c < 0 {
			ia++
		} else {
			ib++
		}
	}
	return n
}

fn write_intersect_sorted[T](small []T, large []T, cmp collections.CompareFn[T], mut dst []T) int {
	s_len := small.len
	l_len := large.len
	if s_len == 0 || l_len == 0 {
		return 0
	}
	mut n := 0
	if l_len / s_len >= search_gallop_ratio_threshold {
		mut ib := 0
		for ia := 0; ia < s_len && ib < l_len; ia++ {
			target := small[ia]
			ib = gallop_lower_bound_slice[T](large, ib, target, cmp)
			if ib < l_len && cmp(large[ib], target) == 0 {
				dst[n] = target
				n++
				ib++
			}
		}
		return n
	}
	mut ia := 0
	mut ib := 0
	for ia < s_len && ib < l_len {
		c := cmp(small[ia], large[ib])
		if c == 0 {
			dst[n] = small[ia]
			n++
			ia++
			ib++
		} else if c < 0 {
			ia++
		} else {
			ib++
		}
	}
	return n
}

// intersect_into computes the sorted multiset intersection of `v` and `other`
// into `dst[0..n]` with zero heap allocations, switching adaptively between
// two-cursor linear merge and exponential+binary galloping when lengths are
// skewed. Preserves exact parity with linear two-cursor merge on duplicates.
// Fails atomically with `err_uninitialized` on zero views, `err_invalid_config`
// on differing comparators or overlapping `dst`, and `err_buffer_too_small`
// leaving all of `dst` untouched if `dst.len < n`.
pub fn (v SortedView[T]) intersect_into(other SortedView[T], mut dst []T) !int {
	if !v.is_initialized() || !other.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'sorted_view is uninitialized')
	}
	if voidptr(v.cmp) != voidptr(other.cmp) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'sorted_view comparator mismatch')
	}
	elem_sz := u64(sizeof(T))
	if dst.len > 0 {
		dst_bytes := memory.checked_mul_u64(u64(dst.len), elem_sz) or {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'intersection buffer size overflow')
		}
		if v.items.len > 0 {
			v_bytes := memory.checked_mul_u64(u64(v.items.len), elem_sz) or {
				errors.destroy_error(err)
				return errors.new_literal(err_overflow, .invalid_input, 'intersection input size overflow')
			}
			if search_slices_overlap(v.items.data, v_bytes, dst.data, dst_bytes) {
				return errors.new_literal(err_invalid_config, .invalid_input, 'intersection destination aliases input')
			}
		}
		if other.items.len > 0 {
			o_bytes := memory.checked_mul_u64(u64(other.items.len), elem_sz) or {
				errors.destroy_error(err)
				return errors.new_literal(err_overflow, .invalid_input, 'intersection input size overflow')
			}
			if search_slices_overlap(other.items.data, o_bytes, dst.data, dst_bytes) {
				return errors.new_literal(err_invalid_config, .invalid_input, 'intersection destination aliases input')
			}
		}
	}
	if v.items.len == 0 || other.items.len == 0 {
		return 0
	}
	small := if v.items.len <= other.items.len { v.items } else { other.items }
	large := if v.items.len <= other.items.len { other.items } else { v.items }
	if dst.len < small.len {
		needed := count_intersect_sorted[T](small, large, v.cmp)
		if dst.len < needed {
			return errors.new_literal(err_buffer_too_small, .invalid_input, 'intersection destination buffer too small')
		}
		if needed == 0 {
			return 0
		}
	}
	return write_intersect_sorted[T](small, large, v.cmp, mut dst)
}

// =============================================================================
// Eytzinger[T]
// =============================================================================

// Eytzinger is an immutable 1-based breadth-first binary search tree layout
// storing parallel original indices so duplicate keys return the smallest
// matching original index. Single owner; call `destroy()` idempotently.
pub struct Eytzinger[T] {
mut:
	tree        memory.Buffer[T]
	orig_idx    memory.Buffer[int]
	orig_vals   memory.Buffer[T]
	cmp         collections.CompareFn[T] = unsafe { nil }
	count       int
	initialized bool
}

fn eytzinger_build[T](items []T, mut tree memory.Buffer[T], mut orig memory.Buffer[int], k i64, i int) int {
	mut cur_i := i
	if k <= i64(items.len) {
		cur_i = eytzinger_build[T](items, mut tree, mut orig, 2 * k, cur_i)
		ki := int(k)
		tree.set(ki, items[cur_i]) or {}
		orig.set(ki, cur_i) or {}
		cur_i++
		cur_i = eytzinger_build[T](items, mut tree, mut orig, 2 * k + 1, cur_i)
	}
	return cur_i
}

// new_eytzinger validates sortedness of `items` and builds a 1-based Eytzinger layout.
pub fn new_eytzinger[T](items []T, cmp collections.CompareFn[T]) !Eytzinger[T] {
	if cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'eytzinger comparator must not be nil')
	}
	for i := 0; i + 1 < items.len; i++ {
		if cmp(items[i], items[i + 1]) > 0 {
			return errors.new_literal(err_not_sorted, .invalid_input, 'eytzinger input is not sorted')
		}
	}
	n := items.len
	if n == 0 {
		return Eytzinger[T]{
			cmp:         cmp
			count:       0
			initialized: true
		}
	}
	if n >= max_int {
		return errors.new_literal(err_overflow, .invalid_input, 'eytzinger size overflow')
	}
	mut ok := false
	mut tree := alloc_buffer[T](n + 1)!
	defer {
		if !ok {
			tree.destroy()
		}
	}
	mut orig := alloc_buffer[int](n + 1)!
	defer {
		if !ok {
			orig.destroy()
		}
	}
	mut vals := alloc_buffer[T](n)!
	defer {
		if !ok {
			vals.destroy()
		}
	}
	for i in 0 .. n {
		vals.set(i, items[i])!
	}
	_ = eytzinger_build[T](items, mut tree, mut orig, 1, 0)
	ok = true
	return Eytzinger[T]{
		tree:        tree
		orig_idx:    orig
		orig_vals:   vals
		cmp:         cmp
		count:       n
		initialized: true
	}
}

fn (e &Eytzinger[T]) is_initialized() bool {
	if !e.initialized || e.cmp == unsafe { nil } {
		return false
	}
	if e.count == 0 {
		return true
	}
	return e.tree.is_valid() && e.orig_idx.is_valid() && e.orig_vals.is_valid()
}

// len returns the number of elements in the index.
pub fn (e &Eytzinger[T]) len() int {
	if !e.is_initialized() {
		return 0
	}
	return e.count
}

// is_empty reports whether the index contains zero elements.
pub fn (e &Eytzinger[T]) is_empty() bool {
	return e.len() == 0
}

fn (e &Eytzinger[T]) lower_bound_node(key T) int {
	if !e.is_initialized() || e.count == 0 {
		return 0
	}
	mut k := i64(1)
	mut best_k := 0
	n64 := i64(e.count)
	for k <= n64 {
		ki := int(k)
		val := e.tree.at(ki) or { break }
		if e.cmp(val, key) < 0 {
			k = 2 * k + 1
		} else {
			best_k = ki
			k = 2 * k
		}
	}
	return best_k
}

// lower_bound returns the smallest original index `i in [0, len]` where `items[i] >= key`.
pub fn (e &Eytzinger[T]) lower_bound(key T) int {
	if !e.is_initialized() || e.count == 0 {
		return 0
	}
	best_k := e.lower_bound_node(key)
	if best_k == 0 {
		return e.count
	}
	return e.orig_idx.at(best_k) or { e.count }
}

// find returns the smallest original index `i` where `cmp(items[i], key) == 0`, or `none`.
pub fn (e &Eytzinger[T]) find(key T) ?int {
	if !e.is_initialized() || e.count == 0 {
		return none
	}
	best_k := e.lower_bound_node(key)
	if best_k == 0 {
		return none
	}
	val := e.tree.at(best_k) or { return none }
	if e.cmp(val, key) == 0 {
		return e.orig_idx.at(best_k) or { return none }
	}
	return none
}

// contains reports whether `key` exists in the index.
pub fn (e &Eytzinger[T]) contains(key T) bool {
	return e.find(key) != none
}

// at_original returns the element at original sorted index `orig_idx`.
pub fn (e &Eytzinger[T]) at_original(orig_idx int) !T {
	if !e.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'eytzinger is uninitialized')
	}
	if orig_idx < 0 || orig_idx >= e.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'eytzinger index out of bounds')
	}
	return e.orig_vals.at(orig_idx)!
}

// destroy frees owned buffers idempotently.
pub fn (mut e Eytzinger[T]) destroy() {
	e.tree.destroy()
	e.orig_idx.destroy()
	e.orig_vals.destroy()
	e.cmp = unsafe { nil }
	e.count = 0
	e.initialized = false
}

// =============================================================================
// ImplicitBTree[T]
// =============================================================================

// ImplicitBTree is an immutable implicit B-tree block layout with explicit
// `block_len >= 2`. Single owner; call `destroy()` idempotently.
pub struct ImplicitBTree[T] {
mut:
	keys        memory.Buffer[T]
	orig_idx    memory.Buffer[int]
	orig_vals   memory.Buffer[T]
	cmp         collections.CompareFn[T] = unsafe { nil }
	block_len_  int
	count       int
	initialized bool
}

fn implicit_btree_build[T](items []T, block_len u64, mut keys memory.Buffer[T], mut orig memory.Buffer[int], k u64, i int) int {
	mut cur_i := i
	n64 := u64(items.len)
	if n64 == 0 || k > (n64 - 1) / block_len {
		return cur_i
	}
	base := k * block_len
	rem := n64 - base
	valid := if rem < block_len { int(rem) } else { int(block_len) }
	child_base := base + k + 1
	for j in 0 .. valid {
		cur_i = implicit_btree_build[T](items, block_len, mut keys, mut orig, child_base + u64(j),
			cur_i)
		slot := int(base) + j
		keys.set(slot, items[cur_i]) or {}
		orig.set(slot, cur_i) or {}
		cur_i++
	}
	if u64(valid) == block_len {
		cur_i = implicit_btree_build[T](items, block_len, mut keys, mut orig,
			child_base + block_len, cur_i)
	}
	return cur_i
}

// new_implicit_btree validates `block_len >= 2` and sortedness of `items`,
// building an implicit `(block_len + 1)`-ary B-tree layout.
pub fn new_implicit_btree[T](items []T, block_len int, cmp collections.CompareFn[T]) !ImplicitBTree[T] {
	if block_len < 2 || cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid implicit_btree config')
	}
	for i := 0; i + 1 < items.len; i++ {
		if cmp(items[i], items[i + 1]) > 0 {
			return errors.new_literal(err_not_sorted, .invalid_input, 'implicit_btree input is not sorted')
		}
	}
	n := items.len
	if n == 0 {
		return ImplicitBTree[T]{
			cmp:         cmp
			block_len_:  block_len
			count:       0
			initialized: true
		}
	}
	mut ok := false
	mut keys := alloc_buffer[T](n)!
	defer {
		if !ok {
			keys.destroy()
		}
	}
	mut orig := alloc_buffer[int](n)!
	defer {
		if !ok {
			orig.destroy()
		}
	}
	mut vals := alloc_buffer[T](n)!
	defer {
		if !ok {
			vals.destroy()
		}
	}
	for i in 0 .. n {
		vals.set(i, items[i])!
	}
	_ = implicit_btree_build[T](items, u64(block_len), mut keys, mut orig, u64(0), 0)
	ok = true
	return ImplicitBTree[T]{
		keys:        keys
		orig_idx:    orig
		orig_vals:   vals
		cmp:         cmp
		block_len_:  block_len
		count:       n
		initialized: true
	}
}

fn (t &ImplicitBTree[T]) is_initialized() bool {
	if !t.initialized || t.cmp == unsafe { nil } || t.block_len_ < 2 {
		return false
	}
	if t.count == 0 {
		return true
	}
	return t.keys.is_valid() && t.orig_idx.is_valid() && t.orig_vals.is_valid()
}

// block_len returns the configured B-tree node key capacity.
pub fn (t &ImplicitBTree[T]) block_len() int {
	if !t.is_initialized() {
		return 0
	}
	return t.block_len_
}

// len returns the number of elements in the index.
pub fn (t &ImplicitBTree[T]) len() int {
	if !t.is_initialized() {
		return 0
	}
	return t.count
}

// is_empty reports whether the index contains zero elements.
pub fn (t &ImplicitBTree[T]) is_empty() bool {
	return t.len() == 0
}

// lower_bound returns the smallest original index `i in [0, len]` where `items[i] >= key`.
pub fn (t &ImplicitBTree[T]) lower_bound(key T) int {
	if !t.is_initialized() || t.count == 0 {
		return 0
	}
	mut best_orig := t.count
	mut k := u64(0)
	b64 := u64(t.block_len_)
	n64 := u64(t.count)
	max_k := (n64 - 1) / b64
	for k <= max_k {
		base := k * b64
		rem := n64 - base
		valid := if rem < b64 { int(rem) } else { t.block_len_ }
		base_i := int(base)
		mut lo := 0
		mut hi := valid
		for lo < hi {
			mid := lo + (hi - lo) / 2
			v := t.keys.at(base_i + mid) or { break }
			if t.cmp(v, key) < 0 {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo < valid {
			best_orig = t.orig_idx.at(base_i + lo) or { t.count }
		}
		k = base + k + 1 + u64(lo)
	}
	return best_orig
}

// find returns the smallest original index `i` where `cmp(items[i], key) == 0`, or `none`.
pub fn (t &ImplicitBTree[T]) find(key T) ?int {
	if !t.is_initialized() || t.count == 0 {
		return none
	}
	idx := t.lower_bound(key)
	if idx < t.count {
		val := t.orig_vals.at(idx) or { return none }
		if t.cmp(val, key) == 0 {
			return idx
		}
	}
	return none
}

// contains reports whether `key` exists in the index.
pub fn (t &ImplicitBTree[T]) contains(key T) bool {
	return t.find(key) != none
}

// destroy frees owned buffers idempotently.
pub fn (mut t ImplicitBTree[T]) destroy() {
	t.keys.destroy()
	t.orig_idx.destroy()
	t.orig_vals.destroy()
	t.cmp = unsafe { nil }
	t.block_len_ = 0
	t.count = 0
	t.initialized = false
}

// =============================================================================
// PrefixIndex
// =============================================================================

fn ascii_fold(b u8) u8 {
	if b >= `A` && b <= `Z` {
		return b + 32
	}
	return b
}

fn compare_bytes_collation(ap &u8, alen int, bp &u8, blen int, coll Collation) int {
	min_len := if alen < blen { alen } else { blen }
	if coll == .ascii_ci {
		for i in 0 .. min_len {
			ca := ascii_fold(unsafe { ap[i] })
			cb := ascii_fold(unsafe { bp[i] })
			if ca < cb {
				return -1
			}
			if ca > cb {
				return 1
			}
		}
	} else {
		for i in 0 .. min_len {
			ca := unsafe { ap[i] }
			cb := unsafe { bp[i] }
			if ca < cb {
				return -1
			}
			if ca > cb {
				return 1
			}
		}
	}
	if alen < blen {
		return -1
	}
	if alen > blen {
		return 1
	}
	return 0
}

fn has_prefix_bytes(ep &u8, elen int, qp &u8, qlen int, coll Collation) bool {
	if elen < qlen {
		return false
	}
	if coll == .ascii_ci {
		for i in 0 .. qlen {
			if ascii_fold(unsafe { ep[i] }) != ascii_fold(unsafe { qp[i] }) {
				return false
			}
		}
		return true
	}
	for i in 0 .. qlen {
		if unsafe { ep[i] } != unsafe { qp[i] } {
			return false
		}
	}
	return true
}

// PrefixIndex is an immutable owned sorted UTF-8 string prefix index with
// explicit `Collation`. Single owner; call `destroy()` idempotently.
pub struct PrefixIndex {
mut:
	arena       memory.Buffer[u8]
	arena_ptr   &u8 = unsafe { nil }
	offsets     memory.Buffer[int]
	lengths     memory.Buffer[int]
	coll        Collation = .unset
	count       int
	initialized bool
}

// new_prefix_index validates `collation != .unset`, UTF-8 validity of every
// item, and non-decreasing order under `collation`, cloning strings into a
// single owned byte arena.
pub fn new_prefix_index(items []string, collation Collation) !PrefixIndex {
	if collation == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'prefix_index collation must not be unset')
	}
	mut total_bytes := u64(0)
	for item in items {
		if item.len > 0 && !text.is_valid_utf8(unsafe { item.str.vbytes(item.len) }) {
			return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 in prefix_index input')
		}
		total_bytes = memory.checked_add_u64(total_bytes, u64(item.len)) or {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'prefix_index total bytes overflow')
		}
		if total_bytes > u64(max_int) {
			return errors.new_literal(err_overflow, .invalid_input, 'prefix_index total bytes overflow')
		}
	}
	for i := 0; i + 1 < items.len; i++ {
		if compare_bytes_collation(items[i].str, items[i].len, items[i + 1].str, items[i + 1].len,
			collation) > 0 {
			return errors.new_literal(err_not_sorted, .invalid_input, 'prefix_index input is not sorted')
		}
	}
	if items.len == 0 {
		return PrefixIndex{
			coll:        collation
			count:       0
			initialized: true
		}
	}
	mut ok := false
	mut offsets := alloc_buffer[int](items.len)!
	defer {
		if !ok {
			offsets.destroy()
		}
	}
	mut lengths := alloc_buffer[int](items.len)!
	defer {
		if !ok {
			lengths.destroy()
		}
	}
	mut phys_bytes_u64 := u64(0)
	if sum := memory.checked_add_u64(u64(total_bytes), u64(items.len)) {
		phys_bytes_u64 = sum
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'prefix_index total bytes overflow')
	}
	if phys_bytes_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'prefix_index total bytes overflow')
	}
	mut arena := alloc_buffer[u8](int(phys_bytes_u64))!
	defer {
		if !ok {
			arena.destroy()
		}
	}
	arena_v := arena.as_view()!
	addr := arena_v.address()!
	arena_ptr := unsafe { &u8(voidptr(addr)) }
	mut off := 0
	for i, item in items {
		offsets.set(i, off)!
		lengths.set(i, item.len)!
		if item.len > 0 {
			unsafe { C.memcpy(arena_ptr + off, item.str, item.len) }
		}
		unsafe {
			arena_ptr[off + item.len] = 0
		}
		off += item.len + 1
	}
	ok = true
	return PrefixIndex{
		arena:       arena
		arena_ptr:   arena_ptr
		offsets:     offsets
		lengths:     lengths
		coll:        collation
		count:       items.len
		initialized: true
	}
}

fn (p &PrefixIndex) is_initialized() bool {
	if !p.initialized || p.coll == .unset {
		return false
	}
	if p.count == 0 {
		return true
	}
	return p.offsets.is_valid() && p.lengths.is_valid()
}

fn (p &PrefixIndex) entry_ptr_len(index int) (&u8, int) {
	elen := p.lengths.at(index) or { 0 }
	if elen == 0 || p.arena_ptr == unsafe { nil } {
		return unsafe { nil }, 0
	}
	eoff := p.offsets.at(index) or { 0 }
	return unsafe { p.arena_ptr + eoff }, elen
}

// prefix validates UTF-8 of `q` and returns the half-open `[start, end)` range
// of entries having prefix `q` under the configured `Collation`.
pub fn (p &PrefixIndex) prefix(q string) !IndexRange {
	if !p.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'prefix_index is uninitialized')
	}
	if q != '' && !text.is_valid_utf8(unsafe { q.str.vbytes(q.len) }) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 in prefix query')
	}
	if p.count == 0 || q == '' {
		return IndexRange{
			start: 0
			end:   p.count
		}
	}
	mut lo := 0
	mut hi := p.count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		ep, elen := p.entry_ptr_len(mid)
		if compare_bytes_collation(ep, elen, q.str, q.len, p.coll) < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	start := lo
	mut u_lo := start
	mut u_hi := p.count
	for u_lo < u_hi {
		mid := u_lo + (u_hi - u_lo) / 2
		ep, elen := p.entry_ptr_len(mid)
		if has_prefix_bytes(ep, elen, q.str, q.len, p.coll) {
			u_lo = mid + 1
		} else {
			u_hi = mid
		}
	}
	return IndexRange{
		start: start
		end:   u_lo
	}
}

// at returns a borrowed `string` view at `index` (never free; valid until `destroy()`).
pub fn (p &PrefixIndex) at(index int) !string {
	if !p.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'prefix_index is uninitialized')
	}
	if index < 0 || index >= p.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'prefix_index index out of bounds')
	}
	elen := p.lengths.at(index)!
	if elen == 0 || p.arena_ptr == unsafe { nil } {
		return ''
	}
	eoff := p.offsets.at(index)!
	return unsafe { tos(p.arena_ptr + eoff, elen) }
}

// len returns the number of indexed strings.
pub fn (p &PrefixIndex) len() int {
	if !p.is_initialized() {
		return 0
	}
	return p.count
}

// collation returns the configured `Collation`.
pub fn (p &PrefixIndex) collation() Collation {
	if !p.is_initialized() {
		return .unset
	}
	return p.coll
}

// is_empty reports whether the index contains zero strings.
pub fn (p &PrefixIndex) is_empty() bool {
	return p.len() == 0
}

// destroy frees owned buffers idempotently.
pub fn (mut p PrefixIndex) destroy() {
	p.arena.destroy()
	p.arena_ptr = unsafe { nil }
	p.offsets.destroy()
	p.lengths.destroy()
	p.coll = .unset
	p.count = 0
	p.initialized = false
}

// =============================================================================
// EliasFano (Compressed Monotone Non-Decreasing u64 Index)
// =============================================================================

// EliasFanoMatch pairs the smallest matching index with its decoded u64 value.
pub struct EliasFanoMatch {
pub:
	index int
	value u64
}

// EliasFano stores a monotone non-decreasing sequence of u64 values in
// compressed bit-packed Elias-Fano form (upper bits indexed by
// `collections.bitset.SelectIndex` + bit-packed lower bits).
// Supports empty sequences, duplicates, all-zero lists, and inclusive max_u64.
// Single owner; call `destroy()` idempotently under -gc none.
pub struct EliasFano {
mut:
	low_words      &u64 = unsafe { nil }
	low_word_count int
	low_bits_      int
	low_mask       u64
	high_sel       bitset.SelectIndex
	high_len       int
	max_hi         int
	min_val        u64
	max_val        u64
	count          int
	initialized    bool
}

const elias_fano_linear_bucket_cutoff = 8

fn translate_bitset_err(err IError) IError {
	code := errors.code_of(err)
	errors.destroy_error(err)
	if code == bitset.err_overflow {
		return errors.new_literal(err_overflow, .invalid_input, 'elias_fano high-bits size overflow')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'elias_fano high-bits allocation failed')
}

// new_elias_fano validates non-decreasing order of `items` and builds a
// compressed Elias-Fano index. Empty input is valid. Rejects unsorted input
// with `err_not_sorted` and size overflow with `err_overflow`.
pub fn new_elias_fano(items []u64) !EliasFano {
	n := items.len
	for i := 0; i + 1 < n; i++ {
		if items[i] > items[i + 1] {
			return errors.new_literal(err_not_sorted, .invalid_input, 'elias_fano input is not monotone non-decreasing')
		}
	}
	if n == 0 {
		return EliasFano{
			initialized: true
		}
	}
	min_val := items[0]
	u_max := items[n - 1]
	n_u64 := u64(n)
	q := u_max / n_u64
	// q in [0, max_u64] guarantees l in [0, 63] strictly, avoiding any shift >= 64
	// and avoiding any u_max + 1 overflow when u_max == max_u64.
	l := if q == 0 { 0 } else { 63 - bits.leading_zeros_64(q) }
	low_mask := if l == 0 { u64(0) } else { (u64(1) << u64(l)) - 1 }
	max_hi_u64 := u_max >> u64(l)
	high_len_u64 := memory.checked_add_u64(n_u64, max_hi_u64) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'elias_fano high-bits length overflow')
	}
	if max_hi_u64 > u64(max_int) || high_len_u64 > u64(max_int) || high_len_u64 == 0 {
		return errors.new_literal(err_overflow, .invalid_input, 'elias_fano high-bits length overflow')
	}
	high_len := int(high_len_u64)
	max_hi := int(max_hi_u64)

	mut low_word_count := 0
	mut low_words := unsafe { &u64(nil) }
	if l > 0 {
		total_low_bits := memory.checked_mul_u64(n_u64, u64(l)) or {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'elias_fano low-bits size overflow')
		}
		padded_bits := memory.checked_add_u64(total_low_bits, u64(63)) or {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'elias_fano low-bits size overflow')
		}
		wc_u64 := padded_bits >> 6
		low_bytes := memory.checked_mul_u64(wc_u64, u64(sizeof(u64))) or {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'elias_fano low-bits byte overflow')
		}
		if wc_u64 > u64(max_int) || low_bytes > u64(max_int) {
			return errors.new_literal(err_overflow, .invalid_input, 'elias_fano low-bits byte overflow')
		}
		low_word_count = int(wc_u64)
		low_words = unsafe { &u64(vcalloc(int(low_bytes))) }
		if low_words == unsafe { nil } {
			return errors.new_literal(err_overflow, .invalid_input, 'elias_fano low-bits allocation failed')
		}
	}
	mut ok := false
	defer {
		if !ok && low_words != unsafe { nil } {
			unsafe { free(low_words) }
		}
	}

	mut bs_box := unsafe { &bitset.BitSet(vcalloc(int(sizeof(bitset.BitSet)))) }
	if bs_box == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'elias_fano high-bits box allocation failed')
	}
	defer {
		bs_box.destroy()
		unsafe { free(bs_box) }
	}
	unsafe {
		*bs_box = bitset.new_bit_set(high_len) or { return translate_bitset_err(err) }
	}
	for i := 0; i < n; i++ {
		val := items[i]
		hi := int(val >> u64(l))
		pos := i + hi
		bs_box.set(pos) or { return translate_bitset_err(err) }
		if l > 0 {
			lo_val := val & low_mask
			bit_pos := u64(i) * u64(l)
			w := int(bit_pos >> 6)
			off := u64(bit_pos & 63)
			unsafe {
				low_words[w] |= lo_val << off
				if off + u64(l) > 64 {
					low_words[w + 1] |= lo_val >> (u64(64) - off)
				}
			}
		}
	}
	high_sel := bitset.new_select_index(bs_box) or { return translate_bitset_err(err) }
	ok = true
	return EliasFano{
		low_words:      low_words
		low_word_count: low_word_count
		low_bits_:      l
		low_mask:       low_mask
		high_sel:       high_sel
		high_len:       high_len
		max_hi:         max_hi
		min_val:        min_val
		max_val:        u_max
		count:          n
		initialized:    true
	}
}

fn (ef &EliasFano) is_initialized() bool {
	if !ef.initialized {
		return false
	}
	if ef.count == 0 {
		return true
	}
	if !ef.high_sel.is_valid() {
		return false
	}
	if ef.low_bits_ > 0 && ef.low_words == unsafe { nil } {
		return false
	}
	return true
}

fn (ef &EliasFano) read_low(index int) u64 {
	if ef.low_bits_ == 0 {
		return 0
	}
	bit_pos := u64(index) * u64(ef.low_bits_)
	w := int(bit_pos >> 6)
	off := u64(bit_pos & 63)
	mut v := unsafe { ef.low_words[w] } >> off
	if off + u64(ef.low_bits_) > 64 {
		v |= unsafe { ef.low_words[w + 1] } << (u64(64) - off)
	}
	return v & ef.low_mask
}

// len returns the number of indexed u64 elements.
pub fn (ef &EliasFano) len() int {
	return if ef.is_initialized() { ef.count } else { 0 }
}

// is_empty reports whether the index contains zero elements.
pub fn (ef &EliasFano) is_empty() bool {
	return ef.len() == 0
}

// low_bits returns the bit width `l in [0, 63]` of the bit-packed lower stream.
pub fn (ef &EliasFano) low_bits() int {
	return if ef.is_initialized() { ef.low_bits_ } else { 0 }
}

// byte_len returns the total backing heap footprint in bytes (lower stream +
// high-bits words and prefix popcount table).
pub fn (ef &EliasFano) byte_len() int {
	if !ef.is_initialized() || ef.count == 0 {
		return 0
	}
	low_bytes := ef.low_word_count * int(sizeof(u64))
	high_words := (ef.high_len - 1) / 64 + 1
	high_bytes := high_words * int(sizeof(u64)) + (high_words + 1) * int(sizeof(int))
	return low_bytes + high_bytes
}

// bits_per_element returns total backing bits per indexed element (0.0 if empty).
pub fn (ef &EliasFano) bits_per_element() f64 {
	if !ef.is_initialized() || ef.count == 0 {
		return 0.0
	}
	return f64(ef.byte_len()) * 8.0 / f64(ef.count)
}

// at decodes and returns the element at `index in [0, len())` in O(log W).
// Fails with `err_uninitialized` or `err_out_of_bounds`.
pub fn (ef &EliasFano) at(index int) !u64 {
	if !ef.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'elias_fano is uninitialized')
	}
	if index < 0 || index >= ef.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'elias_fano index out of bounds')
	}
	pos := ef.high_sel.select(index) or {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'elias_fano select failed')
	}
	hi := u64(pos - index)
	lo := ef.read_low(index)
	return (hi << u64(ef.low_bits_)) | lo
}

// lower_bound returns the smallest index `i in [0, len]` with `items[i] >= x`
// (exact parity with `SortedView[u64].lower_bound(x)`). Returns 0 on empty/zero value.
pub fn (ef &EliasFano) lower_bound(x u64) int {
	if !ef.is_initialized() || ef.count == 0 {
		return 0
	}
	if x <= ef.min_val {
		return 0
	}
	if x > ef.max_val {
		return ef.count
	}
	x_hi := int(x >> u64(ef.low_bits_))
	x_lo := x & ef.low_mask
	start_pos := if x_hi == 0 {
		0
	} else {
		(ef.high_sel.select_zero(x_hi - 1) or { return ef.count }) + 1
	}
	end_pos := if x_hi < ef.max_hi {
		ef.high_sel.select_zero(x_hi) or { ef.high_len }
	} else {
		ef.high_len
	}
	idx := start_pos - x_hi
	bucket_len := end_pos - start_pos
	if bucket_len <= 0 || ef.low_bits_ == 0 {
		return idx
	}
	if bucket_len <= elias_fano_linear_bucket_cutoff {
		for j := 0; j < bucket_len; j++ {
			if ef.read_low(idx + j) >= x_lo {
				return idx + j
			}
		}
		return idx + bucket_len
	}
	mut lo := 0
	mut hi := bucket_len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if ef.read_low(idx + mid) < x_lo {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return idx + lo
}

// rank returns the count of indexed elements strictly less than `x`
// (half-open `[0, x)` convention, equal to `lower_bound(x)`).
pub fn (ef &EliasFano) rank(x u64) int {
	return ef.lower_bound(x)
}

// next_geq returns the smallest index and value with `value >= x`, or `none`
// if `ef` is uninitialized, empty, or `x > max_value`.
pub fn (ef &EliasFano) next_geq(x u64) ?EliasFanoMatch {
	if !ef.is_initialized() || ef.count == 0 || x > ef.max_val {
		return none
	}
	idx := ef.lower_bound(x)
	if idx >= ef.count {
		return none
	}
	val := ef.at(idx) or {
		errors.destroy_error(err)
		return none
	}
	return EliasFanoMatch{
		index: idx
		value: val
	}
}

// contains reports whether `x` appears in the indexed sequence.
pub fn (ef &EliasFano) contains(x u64) bool {
	if m := ef.next_geq(x) {
		return m.value == x
	}
	return false
}

// destroy frees owned buffers idempotently.
pub fn (mut ef EliasFano) destroy() {
	if ef.low_words != unsafe { nil } {
		unsafe { free(ef.low_words) }
		ef.low_words = unsafe { nil }
	}
	ef.high_sel.destroy()
	ef.low_word_count = 0
	ef.low_bits_ = 0
	ef.low_mask = 0
	ef.high_len = 0
	ef.max_hi = 0
	ef.min_val = 0
	ef.max_val = 0
	ef.count = 0
	ef.initialized = false
}
