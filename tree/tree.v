// Module tree provides in-memory ordered trees and heaps: `BTree[K, V]`,
// path-compressed `RadixTree[V]`, augmented `IntervalTree[T]`, and binary `Heap[T]`.
// Runtime dependencies: `collections`, `memory`, `base.errors` only.
module tree

import collections
import memory
import base.errors

// Local stable error codes for module tree (20500..20599).
pub const err_invalid_config = 20501
pub const err_uninitialized = 20502
pub const err_full = 20503
pub const err_duplicate_key = 20504
pub const err_not_found = 20505
pub const err_invalid_range = 20506
pub const err_iterator_invalidated = 20507
pub const err_empty = 20508
pub const err_overflow = 20509
pub const err_buffer_too_small = 20510
pub const err_out_of_bounds = 20511

const max_btree_order = 100_000_000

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

fn alloc_zeroed[T](count int, msg string) !&T {
	if count <= 0 {
		return errors.new_literal(err_overflow, .invalid_input, msg)
	}
	mut bytes_u64 := u64(0)
	if prod := memory.checked_mul_u64(u64(count), u64(sizeof(T))) {
		bytes_u64 = prod
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'allocation size overflow')
	}
	if bytes_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'allocation size overflow')
	}
	bytes := int(bytes_u64)
	raw := unsafe { &T(vcalloc(bytes)) }
	if raw == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, msg)
	}
	return raw
}

// ============================================================================
// 1. BTree[K, V] & Owning BTreeRangeIter[K, V]
// ============================================================================

pub struct BTreeConfig {
pub:
	order       int
	max_entries int
}

pub struct TreeEntry[K, V] {
pub:
	key   K
	value V
}

struct BTreeNodeSlot[K, V] {
mut:
	ptr &BTreeNode[K, V] = unsafe { nil }
}

struct BTreeNode[K, V] {
mut:
	n        int
	leaf     bool
	keys     &K                   = unsafe { nil }
	vals     &V                   = unsafe { nil }
	children &BTreeNodeSlot[K, V] = unsafe { nil }
}

pub struct BTree[K, V] {
mut:
	root        &BTreeNode[K, V]         = unsafe { nil }
	ver         &u64                     = unsafe { nil }
	cmp         collections.CompareFn[K] = unsafe { nil }
	order       int
	max_entries int
	count       int
	initialized bool
}

struct BTreeIterFrame[K, V] {
mut:
	node &BTreeNode[K, V] = unsafe { nil }
	idx  int
}

pub struct BTreeRangeIter[K, V] {
mut:
	ver_ptr      &u64 = unsafe { nil }
	expected_ver u64
	cmp          collections.CompareFn[K] = unsafe { nil }
	hi           K
	stack        &BTreeIterFrame[K, V] = unsafe { nil }
	stack_len    int
	stack_cap    int
	initialized  bool
}

fn new_btree_node[K, V](order int, leaf bool) !&BTreeNode[K, V] {
	max_keys := 2 * order - 1
	max_children := 2 * order
	keys_bytes := u64(max_keys) * u64(sizeof(K))
	vals_bytes := u64(max_keys) * u64(sizeof(V))
	children_bytes := u64(max_children) * u64(sizeof(BTreeNodeSlot[K, V]))
	if keys_bytes > u64(max_int) || vals_bytes > u64(max_int)
		|| (!leaf && children_bytes > u64(max_int)) {
		return errors.new_literal(err_overflow, .invalid_input, 'btree node allocation size overflow')
	}
	node := unsafe { &BTreeNode[K, V](vcalloc(int(sizeof(BTreeNode[K, V])))) }
	if node == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'btree node allocation failed')
	}
	keys := unsafe { &K(vcalloc(int(keys_bytes))) }
	if keys == unsafe { nil } {
		unsafe { free(node) }
		return errors.new_literal(err_overflow, .invalid_input, 'btree keys allocation failed')
	}
	vals := unsafe { &V(vcalloc(int(vals_bytes))) }
	if vals == unsafe { nil } {
		unsafe {
			free(keys)
			free(node)
		}
		return errors.new_literal(err_overflow, .invalid_input, 'btree values allocation failed')
	}
	mut children := unsafe { &BTreeNodeSlot[K, V](nil) }
	if !leaf {
		children = unsafe { &BTreeNodeSlot[K, V](vcalloc(int(children_bytes))) }
		if children == unsafe { nil } {
			unsafe {
				free(vals)
				free(keys)
				free(node)
			}
			return errors.new_literal(err_overflow, .invalid_input, 'btree children allocation failed')
		}
	}
	unsafe {
		node.n = 0
		node.leaf = leaf
		node.keys = keys
		node.vals = vals
		node.children = children
	}
	return node
}

fn free_btree_node_shallow[K, V](node &BTreeNode[K, V]) {
	if node == unsafe { nil } {
		return
	}
	unsafe {
		if node.keys != nil {
			free(node.keys)
		}
		if node.vals != nil {
			free(node.vals)
		}
		if node.children != nil {
			free(node.children)
		}
		free(node)
	}
}

fn destroy_btree_subtree[K, V](node &BTreeNode[K, V]) {
	if node == unsafe { nil } {
		return
	}
	if !node.leaf && node.children != unsafe { nil } {
		for i in 0 .. node.n + 1 {
			child := unsafe { node.children[i].ptr }
			if child != unsafe { nil } {
				destroy_btree_subtree(child)
			}
		}
	}
	free_btree_node_shallow(node)
}

// new_btree constructs an empty BTree[K, V] with minimum degree cfg.order >= 2.
pub fn new_btree[K, V](cfg BTreeConfig, cmp collections.CompareFn[K]) !BTree[K, V] {
	if cfg.order < 2 || cfg.max_entries < 1 || cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid btree configuration')
	}
	if cfg.order > max_btree_order {
		return errors.new_literal(err_overflow, .invalid_input, 'btree order exceeds maximum')
	}
	ver := unsafe { &u64(vcalloc(int(sizeof(u64)))) }
	if ver == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'btree version allocation failed')
	}
	return BTree[K, V]{
		root:        unsafe { nil }
		ver:         ver
		cmp:         cmp
		order:       cfg.order
		max_entries: cfg.max_entries
		count:       0
		initialized: true
	}
}

fn (t &BTree[K, V]) is_initialized() bool {
	return t.initialized && t.ver != unsafe { nil } && t.cmp != unsafe { nil }
}

fn (t &BTree[K, V]) bump_ver() {
	unsafe {
		*t.ver += 1
	}
}

fn (t &BTree[K, V]) find_key_index(node &BTreeNode[K, V], key K) (int, bool) {
	mut lo := 0
	mut hi := node.n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := t.cmp(unsafe { node.keys[mid] }, key)
		if c < 0 {
			lo = mid + 1
		} else if c > 0 {
			hi = mid
		} else {
			return mid, true
		}
	}
	return lo, false
}

fn (t &BTree[K, V]) search_value(key K) ?V {
	mut cur := t.root
	for cur != unsafe { nil } {
		idx, found := t.find_key_index(cur, key)
		if found {
			return unsafe { cur.vals[idx] }
		}
		if cur.leaf {
			return none
		}
		cur = unsafe { cur.children[idx].ptr }
	}
	return none
}

fn (t &BTree[K, V]) update_existing(key K, value V) bool {
	mut cur := t.root
	for cur != unsafe { nil } {
		idx, found := t.find_key_index(cur, key)
		if found {
			unsafe {
				cur.vals[idx] = value
			}
			return true
		}
		if cur.leaf {
			return false
		}
		cur = unsafe { cur.children[idx].ptr }
	}
	return false
}

fn (t &BTree[K, V]) split_child(mut parent BTreeNode[K, V], idx int) ! {
	order := t.order
	mut y := unsafe { parent.children[idx].ptr }
	mut z := new_btree_node[K, V](order, y.leaf)!
	z.n = order - 1
	for j in 0 .. order - 1 {
		unsafe {
			z.keys[j] = y.keys[j + order]
			z.vals[j] = y.vals[j + order]
		}
	}
	if !y.leaf {
		for j in 0 .. order {
			unsafe {
				z.children[j].ptr = y.children[j + order].ptr
				y.children[j + order].ptr = nil
			}
		}
	}
	y.n = order - 1
	for j := parent.n; j >= idx + 1; j-- {
		unsafe {
			parent.children[j + 1].ptr = parent.children[j].ptr
		}
	}
	unsafe {
		parent.children[idx + 1].ptr = z
	}
	for j := parent.n - 1; j >= idx; j-- {
		unsafe {
			parent.keys[j + 1] = parent.keys[j]
			parent.vals[j + 1] = parent.vals[j]
		}
	}
	unsafe {
		parent.keys[idx] = y.keys[order - 1]
		parent.vals[idx] = y.vals[order - 1]
	}
	parent.n++
}

fn (t &BTree[K, V]) insert_non_full(node_ptr &BTreeNode[K, V], key K, value V) ! {
	mut cur := unsafe { node_ptr }
	for {
		if cur.leaf {
			idx, _ := t.find_key_index(cur, key)
			for j := cur.n - 1; j >= idx; j-- {
				unsafe {
					cur.keys[j + 1] = cur.keys[j]
					cur.vals[j + 1] = cur.vals[j]
				}
			}
			unsafe {
				cur.keys[idx] = key
				cur.vals[idx] = value
			}
			cur.n++
			return
		}
		mut idx, _ := t.find_key_index(cur, key)
		mut child := unsafe { cur.children[idx].ptr }
		if child.n == 2 * t.order - 1 {
			t.split_child(mut cur, idx)!
			if t.cmp(key, unsafe { cur.keys[idx] }) > 0 {
				idx++
			}
			child = unsafe { cur.children[idx].ptr }
		}
		cur = child
	}
}

// insert adds key and value to t; fails with err_duplicate_key or err_full.
pub fn (mut t BTree[K, V]) insert(key K, value V) ! {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized btree')
	}
	if _ := t.search_value(key) {
		return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in btree')
	}
	if t.count >= t.max_entries {
		return errors.new_literal(err_full, .limit_exceeded, 'btree is full')
	}
	t.insert_new_key(key, value)!
}

// set upserts key and value in t; fails with err_full when full on a new key.
pub fn (mut t BTree[K, V]) set(key K, value V) ! {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized btree')
	}
	if t.update_existing(key, value) {
		t.bump_ver()
		return
	}
	if t.count >= t.max_entries {
		return errors.new_literal(err_full, .limit_exceeded, 'btree is full')
	}
	t.insert_new_key(key, value)!
}

fn (mut t BTree[K, V]) insert_new_key(key K, value V) ! {
	if t.root == unsafe { nil } {
		mut r := new_btree_node[K, V](t.order, true)!
		unsafe {
			r.keys[0] = key
			r.vals[0] = value
		}
		r.n = 1
		t.root = r
		t.count = 1
		t.bump_ver()
		return
	}
	if t.root.n == 2 * t.order - 1 {
		if _ := t.search_value(key) {
			return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in btree')
		}
		mut s := new_btree_node[K, V](t.order, false)!
		unsafe {
			s.children[0].ptr = t.root
		}
		t.split_child(mut s, 0) or {
			free_btree_node_shallow(s)
			return err
		}
		t.root = s
	}
	t.insert_non_full(t.root, key, value)!
	t.count++
	t.bump_ver()
}

// get returns the value associated with key, or none.
pub fn (t &BTree[K, V]) get(key K) ?V {
	if !t.is_initialized() {
		return none
	}
	return t.search_value(key)
}

// contains reports whether key exists in t.
pub fn (t &BTree[K, V]) contains(key K) bool {
	if !t.is_initialized() {
		return false
	}
	if _ := t.search_value(key) {
		return true
	}
	return false
}

fn (t &BTree[K, V]) get_pred(node &BTreeNode[K, V], idx int) (K, V) {
	mut cur := unsafe { node.children[idx].ptr }
	for !cur.leaf {
		cur = unsafe { cur.children[cur.n].ptr }
	}
	last := cur.n - 1
	return unsafe { cur.keys[last] }, unsafe { cur.vals[last] }
}

fn (t &BTree[K, V]) get_succ(node &BTreeNode[K, V], idx int) (K, V) {
	mut cur := unsafe { node.children[idx + 1].ptr }
	for !cur.leaf {
		cur = unsafe { cur.children[0].ptr }
	}
	return unsafe { cur.keys[0] }, unsafe { cur.vals[0] }
}

fn (t &BTree[K, V]) borrow_from_prev(mut node BTreeNode[K, V], idx int) {
	mut child := unsafe { node.children[idx].ptr }
	mut sibling := unsafe { node.children[idx - 1].ptr }
	for i := child.n - 1; i >= 0; i-- {
		unsafe {
			child.keys[i + 1] = child.keys[i]
			child.vals[i + 1] = child.vals[i]
		}
	}
	if !child.leaf {
		for i := child.n; i >= 0; i-- {
			unsafe {
				child.children[i + 1].ptr = child.children[i].ptr
			}
		}
		unsafe {
			child.children[0].ptr = sibling.children[sibling.n].ptr
			sibling.children[sibling.n].ptr = nil
		}
	}
	unsafe {
		child.keys[0] = node.keys[idx - 1]
		child.vals[0] = node.vals[idx - 1]
		node.keys[idx - 1] = sibling.keys[sibling.n - 1]
		node.vals[idx - 1] = sibling.vals[sibling.n - 1]
	}
	child.n++
	sibling.n--
}

fn (t &BTree[K, V]) borrow_from_next(mut node BTreeNode[K, V], idx int) {
	mut child := unsafe { node.children[idx].ptr }
	mut sibling := unsafe { node.children[idx + 1].ptr }
	unsafe {
		child.keys[child.n] = node.keys[idx]
		child.vals[child.n] = node.vals[idx]
	}
	if !child.leaf {
		unsafe {
			child.children[child.n + 1].ptr = sibling.children[0].ptr
		}
	}
	unsafe {
		node.keys[idx] = sibling.keys[0]
		node.vals[idx] = sibling.vals[0]
	}
	for i := 1; i < sibling.n; i++ {
		unsafe {
			sibling.keys[i - 1] = sibling.keys[i]
			sibling.vals[i - 1] = sibling.vals[i]
		}
	}
	if !sibling.leaf {
		for i := 1; i <= sibling.n; i++ {
			unsafe {
				sibling.children[i - 1].ptr = sibling.children[i].ptr
			}
		}
		unsafe {
			sibling.children[sibling.n].ptr = nil
		}
	}
	child.n++
	sibling.n--
}

fn (t &BTree[K, V]) merge_children(mut node BTreeNode[K, V], idx int) {
	order := t.order
	mut child := unsafe { node.children[idx].ptr }
	sibling := unsafe { node.children[idx + 1].ptr }
	unsafe {
		child.keys[order - 1] = node.keys[idx]
		child.vals[order - 1] = node.vals[idx]
	}
	for i in 0 .. sibling.n {
		unsafe {
			child.keys[i + order] = sibling.keys[i]
			child.vals[i + order] = sibling.vals[i]
		}
	}
	if !child.leaf {
		for i in 0 .. sibling.n + 1 {
			unsafe {
				child.children[i + order].ptr = sibling.children[i].ptr
				sibling.children[i].ptr = nil
			}
		}
	}
	for i := idx + 1; i < node.n; i++ {
		unsafe {
			node.keys[i - 1] = node.keys[i]
			node.vals[i - 1] = node.vals[i]
		}
	}
	for i := idx + 2; i <= node.n; i++ {
		unsafe {
			node.children[i - 1].ptr = node.children[i].ptr
		}
	}
	unsafe {
		node.children[node.n].ptr = nil
	}
	child.n += sibling.n + 1
	node.n--
	free_btree_node_shallow(sibling)
}

fn (t &BTree[K, V]) fill_child(mut node BTreeNode[K, V], idx int) {
	if idx != 0 && unsafe { node.children[idx - 1].ptr.n } >= t.order {
		t.borrow_from_prev(mut node, idx)
	} else if idx != node.n && unsafe { node.children[idx + 1].ptr.n } >= t.order {
		t.borrow_from_next(mut node, idx)
	} else {
		if idx != node.n {
			t.merge_children(mut node, idx)
		} else {
			t.merge_children(mut node, idx - 1)
		}
	}
}

fn (t &BTree[K, V]) remove_from_node(mut node BTreeNode[K, V], key K) ?V {
	idx, found := t.find_key_index(node, key)
	if found {
		removed := unsafe { node.vals[idx] }
		if node.leaf {
			for i := idx + 1; i < node.n; i++ {
				unsafe {
					node.keys[i - 1] = node.keys[i]
					node.vals[i - 1] = node.vals[i]
				}
			}
			node.n--
			return removed
		}
		if unsafe { node.children[idx].ptr.n } >= t.order {
			pred_k, pred_v := t.get_pred(node, idx)
			unsafe {
				node.keys[idx] = pred_k
				node.vals[idx] = pred_v
			}
			mut lc := unsafe { node.children[idx].ptr }
			_ = t.remove_from_node(mut lc, pred_k)
			return removed
		}
		if unsafe { node.children[idx + 1].ptr.n } >= t.order {
			succ_k, succ_v := t.get_succ(node, idx)
			unsafe {
				node.keys[idx] = succ_k
				node.vals[idx] = succ_v
			}
			mut rc := unsafe { node.children[idx + 1].ptr }
			_ = t.remove_from_node(mut rc, succ_k)
			return removed
		}
		t.merge_children(mut node, idx)
		mut mc := unsafe { node.children[idx].ptr }
		return t.remove_from_node(mut mc, key)
	}
	if node.leaf {
		return none
	}
	is_last := idx == node.n
	if unsafe { node.children[idx].ptr.n } < t.order {
		t.fill_child(mut node, idx)
	}
	if is_last && idx > node.n {
		mut c := unsafe { node.children[idx - 1].ptr }
		return t.remove_from_node(mut c, key)
	}
	mut c := unsafe { node.children[idx].ptr }
	return t.remove_from_node(mut c, key)
}

// remove deletes key from t and returns its value, or none if absent.
pub fn (mut t BTree[K, V]) remove(key K) ?V {
	if !t.is_initialized() || t.root == unsafe { nil } {
		return none
	}
	if !t.contains(key) {
		return none
	}
	removed := t.remove_from_node(mut t.root, key) or { return none }
	if t.root.n == 0 {
		old_root := t.root
		if t.root.leaf {
			t.root = unsafe { nil }
		} else {
			t.root = unsafe { t.root.children[0].ptr }
		}
		free_btree_node_shallow(old_root)
	}
	t.count--
	t.bump_ver()
	return removed
}

fn (t &BTree[K, V]) count_range_node(node &BTreeNode[K, V], lo K, hi K) int {
	if node == unsafe { nil } {
		return 0
	}
	mut total := 0
	for i in 0 .. node.n {
		k := unsafe { node.keys[i] }
		if !node.leaf {
			can_left := t.cmp(lo, k) < 0 && (i == 0 || t.cmp(unsafe { node.keys[i - 1] }, hi) < 0)
			if can_left {
				total += t.count_range_node(unsafe { node.children[i].ptr }, lo, hi)
			}
		}
		if t.cmp(lo, k) <= 0 && t.cmp(k, hi) < 0 {
			total++
		}
		if t.cmp(k, hi) >= 0 {
			return total
		}
	}
	if !node.leaf {
		if node.n == 0 || t.cmp(unsafe { node.keys[node.n - 1] }, hi) < 0 {
			total += t.count_range_node(unsafe { node.children[node.n].ptr }, lo, hi)
		}
	}
	return total
}

fn (t &BTree[K, V]) write_range_node(node &BTreeNode[K, V], lo K, hi K, mut out []TreeEntry[K, V], mut pos &int) {
	if node == unsafe { nil } {
		return
	}
	for i in 0 .. node.n {
		k := unsafe { node.keys[i] }
		if !node.leaf {
			can_left := t.cmp(lo, k) < 0 && (i == 0 || t.cmp(unsafe { node.keys[i - 1] }, hi) < 0)
			if can_left {
				t.write_range_node(unsafe { node.children[i].ptr }, lo, hi, mut out, mut pos)
			}
		}
		if t.cmp(lo, k) <= 0 && t.cmp(k, hi) < 0 {
			unsafe {
				out[*pos] = TreeEntry[K, V]{
					key:   k
					value: node.vals[i]
				}
				*pos += 1
			}
		}
		if t.cmp(k, hi) >= 0 {
			return
		}
	}
	if !node.leaf {
		if node.n == 0 || t.cmp(unsafe { node.keys[node.n - 1] }, hi) < 0 {
			t.write_range_node(unsafe { node.children[node.n].ptr }, lo, hi, mut out, mut pos)
		}
	}
}

// range_into writes ascending entries in [lo, hi) into out[0..n], failing atomically
// with err_buffer_too_small if out.len < n.
pub fn (t &BTree[K, V]) range_into(lo K, hi K, mut out []TreeEntry[K, V]) !int {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized btree')
	}
	if t.cmp(lo, hi) > 0 {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid btree range: lo > hi')
	}
	if t.cmp(lo, hi) == 0 || t.root == unsafe { nil } {
		return 0
	}
	match_count := t.count_range_node(t.root, lo, hi)
	if out.len < match_count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small for btree range')
	}
	mut pos := 0
	t.write_range_node(t.root, lo, hi, mut out, mut &pos)
	return match_count
}

fn (mut it BTreeRangeIter[K, V]) push_frame(node &BTreeNode[K, V], idx int) ! {
	if it.stack_len >= it.stack_cap {
		new_cap := if it.stack_cap == 0 { 64 } else { it.stack_cap * 2 }
		new_stack := alloc_zeroed[BTreeIterFrame[K, V]](new_cap, 'btree iterator stack allocation failed')!
		for i in 0 .. it.stack_len {
			unsafe {
				new_stack[i] = it.stack[i]
			}
		}
		if it.stack != unsafe { nil } {
			unsafe { free(it.stack) }
		}
		it.stack = new_stack
		it.stack_cap = new_cap
	}
	unsafe {
		it.stack[it.stack_len] = BTreeIterFrame[K, V]{
			node: node
			idx:  idx
		}
	}
	it.stack_len++
}

// range_iter opens a single-owner heap cursor over half-open [lo, hi).
// Callers must call destroy() under -gc none, even after exhaustion or invalidation.
pub fn (t &BTree[K, V]) range_iter(lo K, hi K) !BTreeRangeIter[K, V] {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized btree')
	}
	if t.cmp(lo, hi) > 0 {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid btree range: lo > hi')
	}
	init_cap := 64
	stack := alloc_zeroed[BTreeIterFrame[K, V]](init_cap, 'btree iterator allocation failed')!
	mut it := BTreeRangeIter[K, V]{
		ver_ptr:      t.ver
		expected_ver: unsafe { *t.ver }
		cmp:          t.cmp
		hi:           hi
		stack:        stack
		stack_len:    0
		stack_cap:    init_cap
		initialized:  true
	}
	if t.cmp(lo, hi) == 0 || t.root == unsafe { nil } {
		return it
	}
	mut cur := t.root
	for cur != unsafe { nil } {
		idx, _ := t.find_key_index(cur, lo)
		if idx < cur.n && t.cmp(unsafe { cur.keys[idx] }, hi) < 0 {
			it.push_frame(cur, idx) or {
				it.destroy()
				return err
			}
		}
		if cur.leaf {
			break
		}
		cur = unsafe { cur.children[idx].ptr }
	}
	return it
}

// next advances the cursor and returns (entry, true), or (_, false) when exhausted.
// Fails with err_iterator_invalidated if the owning BTree was mutated.
pub fn (mut it BTreeRangeIter[K, V]) next() !(TreeEntry[K, V], bool) {
	if !it.initialized || it.ver_ptr == unsafe { nil } || it.cmp == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized btree range iterator')
	}
	if unsafe { *it.ver_ptr } != it.expected_ver {
		return errors.new_literal(err_iterator_invalidated, .conflict, 'btree mutated during iteration')
	}
	if it.stack_len == 0 {
		return TreeEntry[K, V]{}, false
	}
	top := unsafe { it.stack[it.stack_len - 1] }
	node := top.node
	idx := top.idx
	entry := TreeEntry[K, V]{
		key:   unsafe { node.keys[idx] }
		value: unsafe { node.vals[idx] }
	}
	if idx + 1 < node.n && it.cmp(unsafe { node.keys[idx + 1] }, it.hi) < 0 {
		unsafe {
			it.stack[it.stack_len - 1].idx = idx + 1
		}
	} else {
		it.stack_len--
	}
	if !node.leaf {
		mut child := unsafe { node.children[idx + 1].ptr }
		for child != unsafe { nil } {
			if child.n > 0 && it.cmp(unsafe { child.keys[0] }, it.hi) < 0 {
				it.push_frame(child, 0)!
			}
			if child.leaf {
				break
			}
			child = unsafe { child.children[0].ptr }
		}
	}
	return entry, true
}

// destroy releases the iterator's traversal stack; idempotent.
pub fn (mut it BTreeRangeIter[K, V]) destroy() {
	if it.stack != unsafe { nil } {
		unsafe { free(it.stack) }
		it.stack = unsafe { nil }
	}
	it.stack_len = 0
	it.stack_cap = 0
	it.ver_ptr = unsafe { nil }
	it.cmp = unsafe { nil }
	it.initialized = false
}

// len returns the number of entries in t.
pub fn (t &BTree[K, V]) len() int {
	if !t.is_initialized() {
		return 0
	}
	return t.count
}

// version returns the current monotonic mutation version of t.
pub fn (t &BTree[K, V]) version() u64 {
	if !t.is_initialized() {
		return 0
	}
	return unsafe { *t.ver }
}

// is_empty reports whether t contains no entries.
pub fn (t &BTree[K, V]) is_empty() bool {
	return t.len() == 0
}

// clear removes all entries from t and increments its mutation version.
pub fn (mut t BTree[K, V]) clear() {
	if !t.is_initialized() {
		return
	}
	if t.root != unsafe { nil } {
		destroy_btree_subtree(t.root)
		t.root = unsafe { nil }
	}
	t.count = 0
	t.bump_ver()
}

// destroy frees all nodes and metadata owned by t; idempotent.
pub fn (mut t BTree[K, V]) destroy() {
	if t.root != unsafe { nil } {
		destroy_btree_subtree(t.root)
		t.root = unsafe { nil }
	}
	if t.ver != unsafe { nil } {
		unsafe { free(t.ver) }
		t.ver = unsafe { nil }
	}
	t.count = 0
	t.cmp = unsafe { nil }
	t.initialized = false
}

// ============================================================================
// 2. RadixTree[V]
// ============================================================================

pub struct RadixConfig {
pub:
	max_entries   int
	max_key_bytes int
}

pub struct PrefixMatch[V] {
pub:
	matched_len int
	value       V
}

// RadixStep reports the outcome of a RadixCursor step operation.
// Returning a struct rather than a narrow scalar avoids V 0.5.3 memdup heap
// promotion on mut-receiver callers under -gc none (vlang/v#33658).
pub struct RadixStep {
pub:
	matched  bool
	advanced int
}

struct RadixChildSlot[V] {
mut:
	ptr &RadixNode[V] = unsafe { nil }
}

struct RadixNode[V] {
mut:
	edge_data    &u8 = unsafe { nil }
	edge_len     int
	has_val      bool
	value        V
	subtree_vals int
	children     &RadixChildSlot[V] = unsafe { nil }
	child_count  int
	child_cap    int
}

pub struct RadixTree[V] {
mut:
	root          &RadixNode[V] = unsafe { nil }
	ver           &u64          = unsafe { nil }
	max_entries   int
	max_key_bytes int
	count         int
	initialized   bool
}

// RadixCursor is a zero-allocation byte-oriented cursor over a path-compressed
// RadixTree[V]. Non-owning: valid while the owning RadixTree[V] stays alive and
// unmutated. Copying a RadixCursor duplicates only its O(1) position state for
// zero-allocation DFS backtracking without copying key paths.
pub struct RadixCursor[V] {
mut:
	root         &RadixNode[V] = unsafe { nil }
	node         &RadixNode[V] = unsafe { nil }
	ver_ptr      &u64          = unsafe { nil }
	expected_ver u64
	edge_off     int
	depth_       int
	pruned       bool
	initialized  bool
}

struct RadixPathStep[V] {
mut:
	parent    &RadixNode[V] = unsafe { nil }
	child_idx int
}

fn alloc_edge_bytes(src &u8, len int) !&u8 {
	if len <= 0 {
		return unsafe { &u8(nil) }
	}
	buf := unsafe { &u8(vcalloc(len)) }
	if buf == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'radix edge allocation failed')
	}
	for i in 0 .. len {
		unsafe {
			buf[i] = src[i]
		}
	}
	return buf
}

fn new_radix_node[V](src &u8, edge_len int) !&RadixNode[V] {
	node := unsafe { &RadixNode[V](vcalloc(int(sizeof(RadixNode[V])))) }
	if node == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'radix node allocation failed')
	}
	edge_buf := alloc_edge_bytes(src, edge_len) or {
		unsafe { free(node) }
		return err
	}
	unsafe {
		node.edge_data = edge_buf
		node.edge_len = edge_len
	}
	return node
}

fn destroy_radix_subtree[V](node &RadixNode[V]) {
	if node == unsafe { nil } {
		return
	}
	if node.children != unsafe { nil } {
		for i in 0 .. node.child_count {
			child := unsafe { node.children[i].ptr }
			if child != unsafe { nil } {
				destroy_radix_subtree(child)
			}
		}
		unsafe { free(node.children) }
	}
	if node.edge_data != unsafe { nil } {
		unsafe { free(node.edge_data) }
	}
	unsafe { free(node) }
}

// new_radix_tree constructs an empty path-compressed RadixTree[V].
pub fn new_radix_tree[V](cfg RadixConfig) !RadixTree[V] {
	if cfg.max_entries < 1 || cfg.max_key_bytes < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid radix tree configuration')
	}
	ver := alloc_zeroed[u64](1, 'radix version allocation failed')!
	root := new_radix_node[V](unsafe { &u8(nil) }, 0) or {
		unsafe { free(ver) }
		return err
	}
	return RadixTree[V]{
		root:          root
		ver:           ver
		max_entries:   cfg.max_entries
		max_key_bytes: cfg.max_key_bytes
		count:         0
		initialized:   true
	}
}

fn (r &RadixTree[V]) is_initialized() bool {
	return r.initialized && r.root != unsafe { nil } && r.ver != unsafe { nil }
}

fn (r &RadixTree[V]) bump_ver() {
	unsafe {
		*r.ver += 1
	}
}

fn find_radix_child[V](node &RadixNode[V], first_byte u8) (int, bool) {
	mut lo := 0
	mut hi := node.child_count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := unsafe { node.children[mid].ptr }
		b := unsafe { c.edge_data[0] }
		if b < first_byte {
			lo = mid + 1
		} else if b > first_byte {
			hi = mid
		} else {
			return mid, true
		}
	}
	return lo, false
}

fn add_radix_child[V](mut parent RadixNode[V], child &RadixNode[V], insert_idx int) ! {
	if parent.child_count >= parent.child_cap {
		new_cap := if parent.child_cap == 0 { 4 } else { parent.child_cap * 2 }
		new_arr := alloc_zeroed[RadixChildSlot[V]](new_cap, 'radix children allocation failed')!
		for i in 0 .. parent.child_count {
			unsafe {
				new_arr[i].ptr = parent.children[i].ptr
			}
		}
		if parent.children != unsafe { nil } {
			unsafe { free(parent.children) }
		}
		parent.children = new_arr
		parent.child_cap = new_cap
	}
	for i := parent.child_count - 1; i >= insert_idx; i-- {
		unsafe {
			parent.children[i + 1].ptr = parent.children[i].ptr
		}
	}
	unsafe {
		parent.children[insert_idx].ptr = child
	}
	parent.child_count++
}

fn remove_radix_child_at[V](mut parent RadixNode[V], idx int) {
	for i := idx + 1; i < parent.child_count; i++ {
		unsafe {
			parent.children[i - 1].ptr = parent.children[i].ptr
		}
	}
	parent.child_count--
	if parent.children != unsafe { nil } {
		unsafe {
			parent.children[parent.child_count].ptr = nil
		}
	}
}

fn radix_lcp(a &u8, a_len int, b &u8, b_len int) int {
	limit := if a_len < b_len { a_len } else { b_len }
	mut i := 0
	for i < limit {
		if unsafe { a[i] != b[i] } {
			break
		}
		i++
	}
	return i
}

fn (mut r RadixTree[V]) inc_subtree_vals_to(key string, target &RadixNode[V]) {
	mut d := r.root
	mut dpos := 0
	for {
		d.subtree_vals++
		if d == target {
			break
		}
		c_idx, found := find_radix_child(d, key[dpos])
		if !found {
			break
		}
		child := unsafe { d.children[c_idx].ptr }
		d = child
		dpos += child.edge_len
	}
}

fn (mut r RadixTree[V]) upsert(key string, value V, allow_overwrite bool) ! {
	if !r.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized radix tree')
	}
	if key.len > r.max_key_bytes {
		return errors.new_literal(err_full, .limit_exceeded, 'radix key exceeds max_key_bytes')
	}
	mut cur := r.root
	mut pos := 0
	for {
		if pos == key.len {
			if cur.has_val {
				if !allow_overwrite {
					return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in radix tree')
				}
				cur.value = value
				r.bump_ver()
				return
			}
			if r.count >= r.max_entries {
				return errors.new_literal(err_full, .limit_exceeded, 'radix tree is full')
			}
			cur.has_val = true
			cur.value = value
			r.inc_subtree_vals_to(key, cur)
			r.count++
			r.bump_ver()
			return
		}
		c_idx, found := find_radix_child(cur, key[pos])
		if !found {
			if r.count >= r.max_entries {
				return errors.new_literal(err_full, .limit_exceeded, 'radix tree is full')
			}
			rem_len := key.len - pos
			mut leaf := new_radix_node[V](unsafe { key.str + pos }, rem_len)!
			leaf.has_val = true
			leaf.value = value
			leaf.subtree_vals = 1
			add_radix_child(mut cur, leaf, c_idx) or {
				destroy_radix_subtree(leaf)
				return err
			}
			r.inc_subtree_vals_to(key, cur)
			r.count++
			r.bump_ver()
			return
		}
		mut child := unsafe { cur.children[c_idx].ptr }
		lcp := radix_lcp(child.edge_data, child.edge_len, unsafe { key.str + pos }, key.len - pos)
		if lcp == child.edge_len {
			cur = child
			pos += lcp
			continue
		}
		// Partial edge match: key cannot already exist, so check capacity before splitting.
		if r.count >= r.max_entries {
			return errors.new_literal(err_full, .limit_exceeded, 'radix tree is full')
		}
		mut split_node := new_radix_node[V](child.edge_data, lcp)!
		suffix_len := child.edge_len - lcp
		new_child_edge := alloc_edge_bytes(unsafe { child.edge_data + lcp }, suffix_len) or {
			destroy_radix_subtree(split_node)
			return err
		}
		split_node.subtree_vals = child.subtree_vals
		if pos + lcp == key.len {
			add_radix_child(mut split_node, child, 0) or {
				unsafe { free(new_child_edge) }
				destroy_radix_subtree(split_node)
				return err
			}
			if child.edge_data != unsafe { nil } {
				unsafe { free(child.edge_data) }
			}
			child.edge_data = new_child_edge
			child.edge_len = suffix_len
			split_node.has_val = true
			split_node.value = value
			split_node.subtree_vals++
			unsafe {
				cur.children[c_idx].ptr = split_node
			}
		} else {
			rem_len := key.len - (pos + lcp)
			mut leaf := new_radix_node[V](unsafe { key.str + pos + lcp }, rem_len) or {
				unsafe { free(new_child_edge) }
				destroy_radix_subtree(split_node)
				return err
			}
			leaf.has_val = true
			leaf.value = value
			leaf.subtree_vals = 1
			// Pre-allocate space for 2 children in split_node before mutating child.
			new_arr := alloc_zeroed[RadixChildSlot[V]](4, 'radix split children allocation failed') or {
				unsafe { free(new_child_edge) }
				destroy_radix_subtree(leaf)
				destroy_radix_subtree(split_node)
				return err
			}
			split_node.children = new_arr
			split_node.child_cap = 4
			if child.edge_data != unsafe { nil } {
				unsafe { free(child.edge_data) }
			}
			child.edge_data = new_child_edge
			child.edge_len = suffix_len
			if unsafe { child.edge_data[0] < leaf.edge_data[0] } {
				unsafe {
					split_node.children[0].ptr = child
					split_node.children[1].ptr = leaf
				}
			} else {
				unsafe {
					split_node.children[0].ptr = leaf
					split_node.children[1].ptr = child
				}
			}
			split_node.child_count = 2
			split_node.subtree_vals++
			unsafe {
				cur.children[c_idx].ptr = split_node
			}
		}
		r.inc_subtree_vals_to(key, cur)
		r.count++
		r.bump_ver()
		return
	}
}

// insert adds key and value to r; fails with err_duplicate_key or err_full.
pub fn (mut r RadixTree[V]) insert(key string, value V) ! {
	r.upsert(key, value, false)!
}

// set upserts key and value in r; fails with err_full when full or key exceeds max_key_bytes.
pub fn (mut r RadixTree[V]) set(key string, value V) ! {
	r.upsert(key, value, true)!
}

// get returns the value associated with key, or none.
pub fn (r &RadixTree[V]) get(key string) ?V {
	if !r.is_initialized() || key.len > r.max_key_bytes {
		return none
	}
	mut cur := r.root
	mut pos := 0
	for pos < key.len {
		c_idx, found := find_radix_child(cur, key[pos])
		if !found {
			return none
		}
		child := unsafe { cur.children[c_idx].ptr }
		if pos + child.edge_len > key.len {
			return none
		}
		lcp := radix_lcp(child.edge_data, child.edge_len, unsafe { key.str + pos }, child.edge_len)
		if lcp != child.edge_len {
			return none
		}
		cur = child
		pos += child.edge_len
	}
	if cur.has_val {
		return cur.value
	}
	return none
}

// contains reports whether key exists in r.
pub fn (r &RadixTree[V]) contains(key string) bool {
	if _ := r.get(key) {
		return true
	}
	return false
}

// remove deletes key from r, collapsing redundant single-child internal nodes.
pub fn (mut r RadixTree[V]) remove(key string) ?V {
	if !r.is_initialized() || key.len > r.max_key_bytes {
		return none
	}
	mut cur := r.root
	mut pos := 0
	mut depth := 0
	for pos < key.len {
		c_idx, found := find_radix_child(cur, key[pos])
		if !found {
			return none
		}
		child := unsafe { cur.children[c_idx].ptr }
		if pos + child.edge_len > key.len {
			return none
		}
		lcp := radix_lcp(child.edge_data, child.edge_len, unsafe { key.str + pos }, child.edge_len)
		if lcp != child.edge_len {
			return none
		}
		depth++
		cur = child
		pos += child.edge_len
	}
	if !cur.has_val {
		return none
	}
	mut steps := []RadixPathStep[V]{cap: depth}
	defer {
		unsafe { steps.free() }
	}
	cur = r.root
	pos = 0
	for pos < key.len {
		c_idx, _ := find_radix_child(cur, key[pos])
		child := unsafe { cur.children[c_idx].ptr }
		steps << RadixPathStep[V]{
			parent:    cur
			child_idx: c_idx
		}
		cur = child
		pos += child.edge_len
	}
	removed := cur.value
	cur.has_val = false
	cur.value = V{}
	cur.subtree_vals--
	r.count--
	for s in steps {
		mut mp := s.parent
		mp.subtree_vals--
	}
	mut idx := steps.len - 1
	for idx >= 0 {
		step := steps[idx]
		mut parent := step.parent
		mut node := unsafe { parent.children[step.child_idx].ptr }
		if !node.has_val && node.child_count == 0 {
			remove_radix_child_at(mut parent, step.child_idx)
			destroy_radix_subtree(node)
			idx--
			continue
		}
		if !node.has_val && node.child_count == 1 {
			mut only_child := unsafe { node.children[0].ptr }
			merged_len := node.edge_len + only_child.edge_len
			merged_buf := unsafe { &u8(vcalloc(merged_len)) }
			if merged_buf != unsafe { nil } {
				for i in 0 .. node.edge_len {
					unsafe {
						merged_buf[i] = node.edge_data[i]
					}
				}
				for i in 0 .. only_child.edge_len {
					unsafe {
						merged_buf[node.edge_len + i] = only_child.edge_data[i]
					}
				}
				if only_child.edge_data != unsafe { nil } {
					unsafe { free(only_child.edge_data) }
				}
				only_child.edge_data = merged_buf
				only_child.edge_len = merged_len
				unsafe {
					parent.children[step.child_idx].ptr = only_child
					node.child_count = 0
				}
				destroy_radix_subtree(node)
			}
			break
		}
		break
	}
	r.bump_ver()
	return removed
}

// longest_prefix returns the longest stored prefix of key and its value, or none.
pub fn (r &RadixTree[V]) longest_prefix(key string) ?PrefixMatch[V] {
	if !r.is_initialized() || r.count == 0 {
		return none
	}
	mut cur := r.root
	mut pos := 0
	mut best_found := false
	mut best_len := 0
	mut best_val := V{}
	for {
		if cur.has_val {
			best_found = true
			best_len = pos
			best_val = cur.value
		}
		if pos == key.len {
			break
		}
		c_idx, found := find_radix_child(cur, key[pos])
		if !found {
			break
		}
		child := unsafe { cur.children[c_idx].ptr }
		if pos + child.edge_len > key.len {
			break
		}
		lcp := radix_lcp(child.edge_data, child.edge_len, unsafe { key.str + pos }, child.edge_len)
		if lcp != child.edge_len {
			break
		}
		pos += child.edge_len
		cur = child
	}
	if best_found {
		return PrefixMatch[V]{
			matched_len: best_len
			value:       best_val
		}
	}
	return none
}

// prefix_count returns the count of stored keys starting with prefix.
pub fn (r &RadixTree[V]) prefix_count(prefix string) int {
	if !r.is_initialized() || r.count == 0 {
		return 0
	}
	mut cur := r.root
	mut pos := 0
	for pos < prefix.len {
		c_idx, found := find_radix_child(cur, prefix[pos])
		if !found {
			return 0
		}
		child := unsafe { cur.children[c_idx].ptr }
		rem := prefix.len - pos
		cmp_len := if rem < child.edge_len { rem } else { child.edge_len }
		lcp := radix_lcp(child.edge_data, cmp_len, unsafe { prefix.str + pos }, cmp_len)
		if lcp != cmp_len {
			return 0
		}
		pos += cmp_len
		cur = child
		if rem < child.edge_len {
			break
		}
	}
	return cur.subtree_vals
}

// len returns the number of keys stored in r.
pub fn (r &RadixTree[V]) len() int {
	if !r.is_initialized() {
		return 0
	}
	return r.count
}

// version returns the current monotonic mutation version of r.
pub fn (r &RadixTree[V]) version() u64 {
	if !r.is_initialized() {
		return 0
	}
	return unsafe { *r.ver }
}

// is_empty reports whether r contains no keys.
pub fn (r &RadixTree[V]) is_empty() bool {
	return r.len() == 0
}

// clear removes all keys from r and increments its mutation version.
pub fn (mut r RadixTree[V]) clear() {
	if !r.is_initialized() {
		return
	}
	if r.root.children != unsafe { nil } {
		for i in 0 .. r.root.child_count {
			child := unsafe { r.root.children[i].ptr }
			if child != unsafe { nil } {
				destroy_radix_subtree(child)
			}
		}
		unsafe { free(r.root.children) }
		r.root.children = unsafe { nil }
	}
	r.root.child_count = 0
	r.root.child_cap = 0
	r.root.has_val = false
	r.root.value = V{}
	r.root.subtree_vals = 0
	r.count = 0
	r.bump_ver()
}

// destroy frees all nodes, edge buffers, and version metadata owned by r; idempotent.
pub fn (mut r RadixTree[V]) destroy() {
	if r.root != unsafe { nil } {
		destroy_radix_subtree(r.root)
		r.root = unsafe { nil }
	}
	if r.ver != unsafe { nil } {
		unsafe { free(r.ver) }
		r.ver = unsafe { nil }
	}
	r.count = 0
	r.initialized = false
}

// cursor opens a zero-allocation byte-oriented cursor positioned at the root of r.
// Fails with err_uninitialized if r is uninitialized or destroyed.
// The owning RadixTree[V] must outlive the returned RadixCursor[V].
pub fn (r &RadixTree[V]) cursor() !RadixCursor[V] {
	if !r.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized radix tree')
	}
	return RadixCursor[V]{
		root:         r.root
		node:         r.root
		ver_ptr:      r.ver
		expected_ver: unsafe { *r.ver }
		edge_off:     0
		depth_:       0
		pruned:       false
		initialized:  true
	}
}

fn (c RadixCursor[V]) check_live() ! {
	if !c.initialized || c.root == unsafe { nil } || c.node == unsafe { nil }
		|| c.ver_ptr == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized radix cursor')
	}
	if unsafe { *c.ver_ptr } != c.expected_ver {
		return errors.new_literal(err_iterator_invalidated, .conflict, 'radix tree mutated during cursor navigation')
	}
}

// is_valid reports whether c is initialized and its owning tree has not been mutated.
pub fn (c RadixCursor[V]) is_valid() bool {
	if !c.initialized || c.root == unsafe { nil } || c.node == unsafe { nil }
		|| c.ver_ptr == unsafe { nil } {
		return false
	}
	return unsafe { *c.ver_ptr } == c.expected_ver
}

// is_pruned reports whether prune_subtree() has been called on c.
pub fn (c RadixCursor[V]) is_pruned() bool {
	return c.is_valid() && c.pruned
}

// depth returns the matched byte depth from the root (0 if uninitialized or invalidated).
pub fn (c RadixCursor[V]) depth() int {
	return if c.is_valid() { c.depth_ } else { 0 }
}

// at_node reports whether c is positioned at a compressed node boundary rather than mid-edge.
pub fn (c RadixCursor[V]) at_node() !bool {
	c.check_live()!
	return c.edge_off == c.node.edge_len
}

// has_value reports whether a stored key terminates at c's exact byte position.
// Returns false when c is mid-edge or pruned.
pub fn (c RadixCursor[V]) has_value() !bool {
	c.check_live()!
	if c.pruned {
		return false
	}
	return c.edge_off == c.node.edge_len && c.node.has_val
}

// value returns (value, true) if a stored key terminates at c's exact byte position,
// or (V{}, false) when mid-edge, pruned, or on a non-terminal internal node.
pub fn (c RadixCursor[V]) value() !(V, bool) {
	c.check_live()!
	if !c.pruned && c.edge_off == c.node.edge_len && c.node.has_val {
		return c.node.value, true
	}
	return V{}, false
}

// prefix_count returns the number of stored keys whose byte prefix matches c's path
// (0 when pruned). Matches RadixTree.prefix_count(current_prefix).
pub fn (c RadixCursor[V]) prefix_count() !int {
	c.check_live()!
	if c.pruned {
		return 0
	}
	return c.node.subtree_vals
}

// remaining_edge_len returns the number of unmatched bytes remaining on the current
// compressed edge (0 at a node boundary or when pruned).
pub fn (c RadixCursor[V]) remaining_edge_len() !int {
	c.check_live()!
	if c.pruned {
		return 0
	}
	return c.node.edge_len - c.edge_off
}

// remaining_edge_byte returns the byte at offset in [0, remaining_edge_len()) along
// the current compressed edge without allocating.
pub fn (c RadixCursor[V]) remaining_edge_byte(offset int) !u8 {
	c.check_live()!
	rem := if c.pruned { 0 } else { c.node.edge_len - c.edge_off }
	if offset < 0 || offset >= rem {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor edge offset out of bounds')
	}
	return unsafe { c.node.edge_data[c.edge_off + offset] }
}

// step_byte advances c by a single byte b in O(1) inside a compressed edge or
// O(log child_count) at a node boundary (0 heap allocations).
// Returns RadixStep{ matched: false, advanced: 0 } leaving c unchanged if b does
// not match or c is pruned.
pub fn (mut c RadixCursor[V]) step_byte(b u8) !RadixStep {
	c.check_live()!
	if c.pruned {
		return RadixStep{}
	}
	if c.edge_off < c.node.edge_len {
		if unsafe { c.node.edge_data[c.edge_off] } != b {
			return RadixStep{}
		}
		c.edge_off++
		c.depth_++
		return RadixStep{
			matched:  true
			advanced: 1
		}
	}
	c_idx, found := find_radix_child(c.node, b)
	if !found {
		return RadixStep{}
	}
	c.node = unsafe { c.node.children[c_idx].ptr }
	c.edge_off = 1
	c.depth_++
	return RadixStep{
		matched:  true
		advanced: 1
	}
}

fn (mut c RadixCursor[V]) step_raw(ptr &u8, len int) !RadixStep {
	c.check_live()!
	if c.pruned {
		return RadixStep{}
	}
	if len == 0 {
		return RadixStep{
			matched:  true
			advanced: 0
		}
	}
	mut cur := c.node
	mut off := c.edge_off
	mut pos := 0
	for pos < len {
		if off < cur.edge_len {
			rem_edge := cur.edge_len - off
			rem_pref := len - pos
			cmp_len := if rem_pref < rem_edge { rem_pref } else { rem_edge }
			lcp := radix_lcp(unsafe { cur.edge_data + off }, cmp_len, unsafe { ptr + pos },
				cmp_len)
			if lcp != cmp_len {
				return RadixStep{}
			}
			off += cmp_len
			pos += cmp_len
		} else {
			c_idx, found := find_radix_child(cur, unsafe { ptr[pos] })
			if !found {
				return RadixStep{}
			}
			cur = unsafe { cur.children[c_idx].ptr }
			off = 1
			pos++
		}
	}
	c.node = cur
	c.edge_off = off
	c.depth_ += len
	return RadixStep{
		matched:  true
		advanced: len
	}
}

// step_bytes atomically advances c along all bytes in prefix (0 heap allocations).
// On partial mismatch or pruned cursor, leaves c unchanged and returns matched: false.
pub fn (mut c RadixCursor[V]) step_bytes(prefix []u8) !RadixStep {
	return c.step_raw(unsafe { &u8(prefix.data) }, prefix.len)
}

// step_prefix atomically advances c along all UTF-8/raw bytes in prefix (0 heap allocations).
// On partial mismatch or pruned cursor, leaves c unchanged and returns matched: false.
pub fn (mut c RadixCursor[V]) step_prefix(prefix string) !RadixStep {
	return c.step_raw(prefix.str, prefix.len)
}

// child_count returns the number of outgoing single-byte transitions from c's
// current position (0 when pruned, 1 when mid-edge, node.child_count at a node).
pub fn (c RadixCursor[V]) child_count() !int {
	c.check_live()!
	if c.pruned {
		return 0
	}
	if c.edge_off < c.node.edge_len {
		return 1
	}
	return c.node.child_count
}

// child_byte returns the byte label of outgoing single-byte transition index
// in [0, child_count()) in ascending byte order.
pub fn (c RadixCursor[V]) child_byte(index int) !u8 {
	c.check_live()!
	if c.pruned {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
	}
	if c.edge_off < c.node.edge_len {
		if index != 0 {
			return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
		}
		return unsafe { c.node.edge_data[c.edge_off] }
	}
	if index < 0 || index >= c.node.child_count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
	}
	child := unsafe { c.node.children[index].ptr }
	return unsafe { child.edge_data[0] }
}

// child_cursor returns a new RadixCursor[V] advanced by 1 byte along outgoing
// transition index in [0, child_count()) without mutating c or allocating on the heap.
pub fn (c RadixCursor[V]) child_cursor(index int) !RadixCursor[V] {
	c.check_live()!
	if c.pruned {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
	}
	if c.edge_off < c.node.edge_len {
		if index != 0 {
			return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
		}
		return RadixCursor[V]{
			root:         c.root
			node:         c.node
			ver_ptr:      c.ver_ptr
			expected_ver: c.expected_ver
			edge_off:     c.edge_off + 1
			depth_:       c.depth_ + 1
			pruned:       false
			initialized:  true
		}
	}
	if index < 0 || index >= c.node.child_count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'radix cursor child index out of bounds')
	}
	child := unsafe { c.node.children[index].ptr }
	return RadixCursor[V]{
		root:         c.root
		node:         child
		ver_ptr:      c.ver_ptr
		expected_ver: c.expected_ver
		edge_off:     1
		depth_:       c.depth_ + 1
		pruned:       false
		initialized:  true
	}
}

// prune_subtree marks c's subtree as pruned so subsequent descent (step_byte,
// step_bytes, step_prefix, child_count, child_cursor) skips all descendants.
// Sibling or parent cursor copies remain unaffected.
pub fn (mut c RadixCursor[V]) prune_subtree() ! {
	c.check_live()!
	c.pruned = true
}

// reset repositions c back to the root of the owning tree and clears any pruned state.
pub fn (mut c RadixCursor[V]) reset() ! {
	c.check_live()!
	c.node = c.root
	c.edge_off = 0
	c.depth_ = 0
	c.pruned = false
}

// ============================================================================
// 3. IntervalTree[T]
// ============================================================================

pub struct Interval {
pub:
	start i64
	end   i64
}

pub struct IntervalEntry[T] {
pub:
	id       u64
	interval Interval
	value    T
}

pub struct IntervalTreeConfig {
pub:
	max_entries int
}

struct IntervalNode[T] {
mut:
	entry   IntervalEntry[T]
	max_end i64
	height  int
	left    &IntervalNode[T] = unsafe { nil }
	right   &IntervalNode[T] = unsafe { nil }
}

@[heap]
struct IntervalIdNode {
mut:
	id     u64
	start  i64
	height int
	left   &IntervalIdNode = unsafe { nil }
	right  &IntervalIdNode = unsafe { nil }
}

pub struct IntervalTree[T] {
mut:
	root        &IntervalNode[T] = unsafe { nil }
	id_root     &IntervalIdNode  = unsafe { nil }
	next_id     u64
	max_entries int
	count       int
	initialized bool
}

fn new_interval_node[T](entry IntervalEntry[T]) !&IntervalNode[T] {
	n := unsafe { &IntervalNode[T](vcalloc(int(sizeof(IntervalNode[T])))) }
	if n == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'interval node allocation failed')
	}
	n.entry = entry
	n.max_end = entry.interval.end
	n.height = 1
	return n
}

fn destroy_interval_subtree[T](n &IntervalNode[T]) {
	if n == unsafe { nil } {
		return
	}
	destroy_interval_subtree(n.left)
	destroy_interval_subtree(n.right)
	unsafe { free(n) }
}

fn new_interval_id_node(id u64, start i64) !&IntervalIdNode {
	mut n := unsafe { &IntervalIdNode(vcalloc(int(sizeof(IntervalIdNode)))) }
	if n == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'interval id node allocation failed')
	}
	n.id = id
	n.start = start
	n.height = 1
	return n
}

fn destroy_interval_id_subtree(n &IntervalIdNode) {
	if n == unsafe { nil } {
		return
	}
	destroy_interval_id_subtree(n.left)
	destroy_interval_id_subtree(n.right)
	unsafe { free(n) }
}

fn interval_height[T](n &IntervalNode[T]) int {
	if n == unsafe { nil } {
		return 0
	}
	return n.height
}

fn update_interval_node[T](mut n IntervalNode[T]) {
	lh := interval_height(n.left)
	rh := interval_height(n.right)
	n.height = 1 + if lh > rh { lh } else { rh }
	mut m := n.entry.interval.end
	if n.left != unsafe { nil } && n.left.max_end > m {
		m = n.left.max_end
	}
	if n.right != unsafe { nil } && n.right.max_end > m {
		m = n.right.max_end
	}
	n.max_end = m
}

fn interval_balance_factor[T](n &IntervalNode[T]) int {
	return interval_height(n.left) - interval_height(n.right)
}

fn rotate_right_interval[T](mut y IntervalNode[T]) &IntervalNode[T] {
	mut x := y.left
	t2 := x.right
	x.right = y
	y.left = t2
	update_interval_node(mut y)
	update_interval_node(mut x)
	return x
}

fn rotate_left_interval[T](mut x IntervalNode[T]) &IntervalNode[T] {
	mut y := x.right
	t2 := y.left
	y.left = x
	x.right = t2
	update_interval_node(mut x)
	update_interval_node(mut y)
	return y
}

fn rebalance_interval_node[T](mut n IntervalNode[T]) &IntervalNode[T] {
	update_interval_node(mut n)
	bf := interval_balance_factor(n)
	if bf > 1 {
		if interval_balance_factor(n.left) < 0 {
			mut lc := n.left
			n.left = rotate_left_interval(mut lc)
		}
		return rotate_right_interval(mut n)
	}
	if bf < -1 {
		if interval_balance_factor(n.right) > 0 {
			mut rc := n.right
			n.right = rotate_right_interval(mut rc)
		}
		return rotate_left_interval(mut n)
	}
	return n
}

fn cmp_interval_key(start_a i64, id_a u64, start_b i64, id_b u64) int {
	if start_a < start_b {
		return -1
	}
	if start_a > start_b {
		return 1
	}
	if id_a < id_b {
		return -1
	}
	if id_a > id_b {
		return 1
	}
	return 0
}

fn insert_interval_node[T](node &IntervalNode[T], new_node &IntervalNode[T]) &IntervalNode[T] {
	if node == unsafe { nil } {
		return new_node
	}
	mut n := node
	c := cmp_interval_key(new_node.entry.interval.start, new_node.entry.id, n.entry.interval.start,
		n.entry.id)
	if c < 0 {
		n.left = insert_interval_node(n.left, new_node)
	} else {
		n.right = insert_interval_node(n.right, new_node)
	}
	return rebalance_interval_node(mut n)
}

fn detach_min_interval_node[T](node &IntervalNode[T]) (&IntervalNode[T], &IntervalNode[T]) {
	mut n := node
	if n.left == unsafe { nil } {
		r := n.right
		n.right = unsafe { nil }
		return r, n
	}
	new_left, min_n := detach_min_interval_node(n.left)
	n.left = new_left
	return rebalance_interval_node(mut n), min_n
}

fn remove_interval_node[T](node &IntervalNode[T], start i64, entry_id u64) (&IntervalNode[T], T, bool) {
	if node == unsafe { nil } {
		return unsafe { nil }, T{}, false
	}
	mut n := node
	c := cmp_interval_key(start, entry_id, n.entry.interval.start, n.entry.id)
	if c < 0 {
		new_left, removed_val, ok := remove_interval_node(n.left, start, entry_id)
		if !ok {
			return n, T{}, false
		}
		n.left = new_left
		return rebalance_interval_node(mut n), removed_val, true
	}
	if c > 0 {
		new_right, removed_val, ok := remove_interval_node(n.right, start, entry_id)
		if !ok {
			return n, T{}, false
		}
		n.right = new_right
		return rebalance_interval_node(mut n), removed_val, true
	}
	removed_val := n.entry.value
	if n.left == unsafe { nil } {
		r := n.right
		unsafe { free(n) }
		return r, removed_val, true
	}
	if n.right == unsafe { nil } {
		l := n.left
		unsafe { free(n) }
		return l, removed_val, true
	}
	new_right, mut succ := detach_min_interval_node(n.right)
	succ.left = n.left
	succ.right = new_right
	unsafe { free(n) }
	return rebalance_interval_node(mut succ), removed_val, true
}

fn id_height(n &IntervalIdNode) int {
	if n == unsafe { nil } {
		return 0
	}
	return n.height
}

fn update_id_node(mut n IntervalIdNode) {
	lh := id_height(n.left)
	rh := id_height(n.right)
	n.height = 1 + if lh > rh { lh } else { rh }
}

fn id_balance_factor(n &IntervalIdNode) int {
	return id_height(n.left) - id_height(n.right)
}

fn rotate_right_id(mut y IntervalIdNode) &IntervalIdNode {
	mut x := y.left
	t2 := x.right
	x.right = y
	y.left = t2
	update_id_node(mut y)
	update_id_node(mut x)
	return x
}

fn rotate_left_id(mut x IntervalIdNode) &IntervalIdNode {
	mut y := x.right
	t2 := y.left
	y.left = x
	x.right = t2
	update_id_node(mut x)
	update_id_node(mut y)
	return y
}

fn rebalance_id_node(mut n IntervalIdNode) &IntervalIdNode {
	update_id_node(mut n)
	bf := id_balance_factor(n)
	if bf > 1 {
		if id_balance_factor(n.left) < 0 {
			mut lc := n.left
			n.left = rotate_left_id(mut lc)
		}
		return rotate_right_id(mut n)
	}
	if bf < -1 {
		if id_balance_factor(n.right) > 0 {
			mut rc := n.right
			n.right = rotate_right_id(mut rc)
		}
		return rotate_left_id(mut n)
	}
	return n
}

fn insert_id_node(mut node IntervalIdNode, new_node &IntervalIdNode) &IntervalIdNode {
	if new_node.id < node.id {
		if node.left == unsafe { nil } {
			node.left = new_node
		} else {
			mut lc := node.left
			node.left = insert_id_node(mut lc, new_node)
		}
	} else {
		if node.right == unsafe { nil } {
			node.right = new_node
		} else {
			mut rc := node.right
			node.right = insert_id_node(mut rc, new_node)
		}
	}
	return rebalance_id_node(mut node)
}

fn find_id_start(node &IntervalIdNode, id u64) ?i64 {
	mut cur := unsafe { node }
	for cur != unsafe { nil } {
		if id < cur.id {
			cur = cur.left
		} else if id > cur.id {
			cur = cur.right
		} else {
			return cur.start
		}
	}
	return none
}

fn detach_min_id_node(mut node IntervalIdNode) (&IntervalIdNode, &IntervalIdNode) {
	if node.left == unsafe { nil } {
		r := node.right
		node.right = unsafe { nil }
		return r, node
	}
	mut lc := node.left
	new_left, min_n := detach_min_id_node(mut lc)
	node.left = new_left
	return rebalance_id_node(mut node), min_n
}

fn remove_id_node(mut node IntervalIdNode, id u64) &IntervalIdNode {
	if id < node.id {
		if node.left != unsafe { nil } {
			mut lc := node.left
			node.left = remove_id_node(mut lc, id)
		}
		return rebalance_id_node(mut node)
	}
	if id > node.id {
		if node.right != unsafe { nil } {
			mut rc := node.right
			node.right = remove_id_node(mut rc, id)
		}
		return rebalance_id_node(mut node)
	}
	if node.left == unsafe { nil } {
		r := node.right
		unsafe { free(node) }
		return r
	}
	if node.right == unsafe { nil } {
		l := node.left
		unsafe { free(node) }
		return l
	}
	mut rc := node.right
	new_right, mut succ := detach_min_id_node(mut rc)
	succ.left = node.left
	succ.right = new_right
	unsafe { free(node) }
	return rebalance_id_node(mut succ)
}

// new_interval_tree constructs an empty IntervalTree[T].
pub fn new_interval_tree[T](cfg IntervalTreeConfig) !IntervalTree[T] {
	if cfg.max_entries < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid interval tree configuration')
	}
	return IntervalTree[T]{
		root:        unsafe { nil }
		id_root:     unsafe { nil }
		next_id:     1
		max_entries: cfg.max_entries
		count:       0
		initialized: true
	}
}

fn (t &IntervalTree[T]) is_initialized() bool {
	return t.initialized
}

// insert adds half-open interval iv [start, end) with value and returns its unique entry_id.
pub fn (mut t IntervalTree[T]) insert(iv Interval, value T) !u64 {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized interval tree')
	}
	if iv.start >= iv.end {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid interval: start >= end')
	}
	if t.count >= t.max_entries {
		return errors.new_literal(err_full, .limit_exceeded, 'interval tree is full')
	}
	if t.next_id == max_u64 {
		return errors.new_literal(err_overflow, .invalid_input, 'interval entry id overflow')
	}
	id := t.next_id
	entry := IntervalEntry[T]{
		id:       id
		interval: iv
		value:    value
	}
	iv_node := new_interval_node[T](entry)!
	id_node := new_interval_id_node(id, iv.start) or {
		unsafe { free(iv_node) }
		return err
	}
	t.next_id++
	t.root = insert_interval_node(t.root, iv_node)
	if t.id_root == unsafe { nil } {
		t.id_root = id_node
	} else {
		mut id_r := t.id_root
		t.id_root = insert_id_node(mut id_r, id_node)
	}
	t.count++
	return id
}

// remove deletes the entry with entry_id and returns its value, failing with err_not_found if absent.
pub fn (mut t IntervalTree[T]) remove(entry_id u64) !T {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized interval tree')
	}
	start := find_id_start(t.id_root, entry_id) or {
		return errors.new_literal(err_not_found, .not_found, 'interval entry not found')
	}
	new_root, removed, ok := remove_interval_node(t.root, start, entry_id)
	if !ok {
		return errors.new_literal(err_not_found, .not_found, 'interval entry not found')
	}
	t.root = new_root
	if t.id_root != unsafe { nil } {
		mut id_r := t.id_root
		t.id_root = remove_id_node(mut id_r, entry_id)
	}
	t.count--
	return removed
}

fn count_interval_overlaps[T](node &IntervalNode[T], query Interval) int {
	if node == unsafe { nil } {
		return 0
	}
	mut total := 0
	if node.left != unsafe { nil } && node.left.max_end > query.start {
		total += count_interval_overlaps(node.left, query)
	}
	if node.entry.interval.start < query.end && query.start < node.entry.interval.end {
		total++
	}
	if node.right != unsafe { nil } && node.entry.interval.start < query.end {
		total += count_interval_overlaps(node.right, query)
	}
	return total
}

fn write_interval_overlaps[T](node &IntervalNode[T], query Interval, mut out []IntervalEntry[T], mut pos &int) {
	if node == unsafe { nil } {
		return
	}
	if node.left != unsafe { nil } && node.left.max_end > query.start {
		write_interval_overlaps(node.left, query, mut out, mut pos)
	}
	if node.entry.interval.start < query.end && query.start < node.entry.interval.end {
		unsafe {
			out[*pos] = node.entry
			*pos += 1
		}
	}
	if node.right != unsafe { nil } && node.entry.interval.start < query.end {
		write_interval_overlaps(node.right, query, mut out, mut pos)
	}
}

// overlap_count returns the number of stored intervals overlapping half-open query.
pub fn (t &IntervalTree[T]) overlap_count(query Interval) !int {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized interval tree')
	}
	if query.start >= query.end {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid query interval: start >= end')
	}
	return count_interval_overlaps(t.root, query)
}

// overlap_into writes overlapping entries into out[0..n], failing atomically
// with err_buffer_too_small if out.len < n.
pub fn (t &IntervalTree[T]) overlap_into(query Interval, mut out []IntervalEntry[T]) !int {
	if !t.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized interval tree')
	}
	if query.start >= query.end {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid query interval: start >= end')
	}
	match_count := count_interval_overlaps(t.root, query)
	if out.len < match_count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small for interval overlap')
	}
	mut pos := 0
	write_interval_overlaps(t.root, query, mut out, mut &pos)
	return match_count
}

// len returns the number of intervals stored in t.
pub fn (t &IntervalTree[T]) len() int {
	if !t.is_initialized() {
		return 0
	}
	return t.count
}

// is_empty reports whether t contains no intervals.
pub fn (t &IntervalTree[T]) is_empty() bool {
	return t.len() == 0
}

// clear removes all intervals from t.
pub fn (mut t IntervalTree[T]) clear() {
	if !t.is_initialized() {
		return
	}
	destroy_interval_subtree(t.root)
	destroy_interval_id_subtree(t.id_root)
	t.root = unsafe { nil }
	t.id_root = unsafe { nil }
	t.count = 0
}

// destroy frees all nodes owned by t; idempotent.
pub fn (mut t IntervalTree[T]) destroy() {
	destroy_interval_subtree(t.root)
	destroy_interval_id_subtree(t.id_root)
	t.root = unsafe { nil }
	t.id_root = unsafe { nil }
	t.count = 0
	t.initialized = false
}

// ============================================================================
// 4. Heap[T]
// ============================================================================

pub struct HeapConfig {
pub:
	initial_cap int
	max_cap     int
}

pub struct Heap[T] {
mut:
	buf         memory.Buffer[T]
	cmp         collections.CompareFn[T] = unsafe { nil }
	count       int
	max_cap_val int
	initialized bool
}

// new_heap constructs a binary Heap[T] ordered by cmp (cmp(a, b) < 0 gives a higher priority).
pub fn new_heap[T](cfg HeapConfig, cmp collections.CompareFn[T]) !Heap[T] {
	if cfg.initial_cap < 1 || cfg.max_cap < cfg.initial_cap || cmp == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid heap configuration')
	}
	buf := alloc_buffer[T](cfg.initial_cap)!
	return Heap[T]{
		buf:         buf
		cmp:         cmp
		count:       0
		max_cap_val: cfg.max_cap
		initialized: true
	}
}

fn (h &Heap[K]) is_initialized() bool {
	return h.initialized && h.buf.is_valid() && h.cmp != unsafe { nil }
}

fn (mut h Heap[T]) sift_up(start_idx int) {
	mut idx := start_idx
	for idx > 0 {
		parent := (idx - 1) / 2
		cur_val := h.buf.at(idx) or { return }
		par_val := h.buf.at(parent) or { return }
		if h.cmp(cur_val, par_val) < 0 {
			h.buf.set(idx, par_val) or { return }
			h.buf.set(parent, cur_val) or { return }
			idx = parent
		} else {
			break
		}
	}
}

fn (mut h Heap[T]) sift_down(start_idx int) {
	mut idx := start_idx
	for {
		left := 2 * idx + 1
		if left >= h.count {
			break
		}
		mut best := left
		right := left + 1
		if right < h.count {
			l_val := h.buf.at(left) or { return }
			r_val := h.buf.at(right) or { return }
			if h.cmp(r_val, l_val) < 0 {
				best = right
			}
		}
		cur_val := h.buf.at(idx) or { return }
		best_val := h.buf.at(best) or { return }
		if h.cmp(best_val, cur_val) < 0 {
			h.buf.set(idx, best_val) or { return }
			h.buf.set(best, cur_val) or { return }
			idx = best
		} else {
			break
		}
	}
}

fn copy_heap_buf[T](src &memory.Buffer[T], mut dst memory.Buffer[T], count int) ! {
	for i in 0 .. count {
		v := src.at(i)!
		dst.set(i, v)!
	}
}

// push inserts value into h; fails atomically with err_full beyond max_cap.
pub fn (mut h Heap[T]) push(value T) ! {
	if !h.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized heap')
	}
	if h.count >= h.max_cap_val {
		return errors.new_literal(err_full, .limit_exceeded, 'heap is full')
	}
	cur_cap := h.buf.len()
	if h.count >= cur_cap {
		mut new_cap := if cur_cap > h.max_cap_val / 2 { h.max_cap_val } else { cur_cap * 2 }
		if new_cap <= cur_cap {
			return errors.new_literal(err_full, .limit_exceeded, 'heap is full')
		}
		mut new_buf := alloc_buffer[T](new_cap)!
		copy_heap_buf(&h.buf, mut new_buf, h.count) or {
			new_buf.destroy()
			return err
		}
		h.buf.destroy()
		h.buf = new_buf
	}
	h.buf.set(h.count, value)!
	h.count++
	h.sift_up(h.count - 1)
}

// pop removes and returns the highest-priority element, or none when empty.
pub fn (mut h Heap[T]) pop() ?T {
	if !h.is_initialized() || h.count == 0 {
		return none
	}
	top := h.buf.at(0) or { return none }
	h.count--
	if h.count > 0 {
		last := h.buf.at(h.count) or { return none }
		h.buf.set(0, last) or { return none }
		h.sift_down(0)
	}
	return top
}

// peek returns the highest-priority element without removing it, or none when empty.
pub fn (h &Heap[T]) peek() ?T {
	if !h.is_initialized() || h.count == 0 {
		return none
	}
	return h.buf.at(0) or { return none }
}

// replace_top atomically replaces the top element with value and sifts down,
// returning the previous top element or failing with err_empty when empty.
pub fn (mut h Heap[T]) replace_top(value T) !T {
	if !h.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized heap')
	}
	if h.count == 0 {
		return errors.new_literal(err_empty, .not_found, 'heap is empty')
	}
	old_top := h.buf.at(0)!
	h.buf.set(0, value)!
	h.sift_down(0)
	return old_top
}

// len returns the number of elements in h.
pub fn (h &Heap[T]) len() int {
	if !h.is_initialized() {
		return 0
	}
	return h.count
}

// cap returns the current backing capacity of h.
pub fn (h &Heap[T]) cap() int {
	if !h.is_initialized() {
		return 0
	}
	return h.buf.len()
}

// max_cap returns the configured maximum capacity of h.
pub fn (h &Heap[T]) max_cap() int {
	if !h.is_initialized() {
		return 0
	}
	return h.max_cap_val
}

// is_empty reports whether h contains no elements.
pub fn (h &Heap[T]) is_empty() bool {
	return h.len() == 0
}

// clear removes all elements from h without releasing its backing buffer.
pub fn (mut h Heap[T]) clear() {
	if !h.is_initialized() {
		return
	}
	h.count = 0
}

// destroy frees the backing buffer owned by h; idempotent.
pub fn (mut h Heap[T]) destroy() {
	h.buf.destroy()
	h.count = 0
	h.cmp = unsafe { nil }
	h.initialized = false
}
