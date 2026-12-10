module tree

import collections
import base.errors

fn cmp_rev_int(a int, b int) int {
	return collections.compare_int(b, a)
}

fn check_btree_order(ord int) ! {
	mut bt := new_btree[int, int](BTreeConfig{
		order:       ord
		max_entries: 128
	}, collections.compare_int)!
	for i in 1 .. 61 {
		bt.insert(i * 10, i * 100)!
	}
	assert bt.len() == 60
	assert bt.contains(300)
	assert (bt.get(300) or { -1 }) == 3000

	// Duplicate insert fails with err_duplicate_key.
	if _ := bt.insert(300, 999) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
	}

	// set upserts existing key.
	bt.set(300, 3333)!
	assert (bt.get(300) or { -1 }) == 3333

	// Remove keys in interleaved order to exercise borrow and merge paths.
	for i := 1; i <= 60; i += 2 {
		v := bt.remove(i * 10) or { -1 }
		assert v == i * 100
	}
	assert bt.len() == 30
	assert !bt.contains(10)
	assert bt.remove(10) == none

	// Half-open [200, 400) -> 200, 220, ..., 380 (10 items).
	mut out := []TreeEntry[int, int]{len: 12, init: TreeEntry[int, int]{
		key:   -99
		value: -99
	}}
	defer {
		unsafe { out.free() }
	}
	n := bt.range_into(200, 400, mut out)!
	assert n == 10
	for j in 0 .. 10 {
		expected_k := (j * 2 + 20) * 10
		assert out[j].key == expected_k
		expected_v := if expected_k == 300 { 3333 } else { expected_k * 10 }
		assert out[j].value == expected_v
	}
	assert out[10].key == -99
	assert out[11].key == -99

	// Buffer too small fails atomically leaving sentinels intact.
	mut small := []TreeEntry[int, int]{len: 4, init: TreeEntry[int, int]{
		key:   -77
		value: -77
	}}
	if _ := bt.range_into(200, 400, mut small) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	for e in small {
		assert e.key == -77
		assert e.value == -77
	}
	unsafe {
		small.free()
	}

	// Invalid range lo > hi fails with err_invalid_range.
	mut empty_out := []TreeEntry[int, int]{}
	if _ := bt.range_into(500, 100, mut empty_out) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_range
		errors.destroy_error(err)
	}
	unsafe { empty_out.free() }

	// Drain remaining keys so root collapses cleanly.
	for i := 2; i <= 60; i += 2 {
		if _ := bt.remove(i * 10) {
		}
	}
	assert bt.is_empty()
	bt.destroy()
	bt.destroy()
}

fn test_btree_orders_split_merge_and_range() ! {
	orders := [2, 3, 4]
	defer {
		unsafe { orders.free() }
	}
	for ord in orders {
		check_btree_order(ord)!
	}
}

fn test_btree_full_and_range_iter() ! {
	mut bt := new_btree[int, int](BTreeConfig{
		order:       2
		max_entries: 5
	}, collections.compare_int)!
	defer {
		bt.destroy()
	}
	for v in [50, 10, 40, 20, 30] {
		bt.insert(v, v * 2)!
	}
	if _ := bt.insert(60, 120) {
		assert false
	} else {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
	}

	// Normal drain of BTreeRangeIter over [15, 45) -> 20, 30, 40.
	mut it := bt.range_iter(15, 45)!
	mut got := []int{cap: 4}
	defer {
		unsafe { got.free() }
	}
	for {
		entry, has_next := it.next()!
		if !has_next {
			break
		}
		got << entry.key
	}
	assert got.len == 3
	assert got[0] == 20 && got[1] == 30 && got[2] == 40
	it.destroy()
	it.destroy()

	// Invalidation after remove (merge/rebalance).
	mut it2 := bt.range_iter(0, 100)!
	e0, ok0 := it2.next()!
	assert ok0 && e0.key == 10
	_ = bt.remove(20)
	if _, _ := it2.next() {
		assert false
	} else {
		assert errors.code_of(err) == err_iterator_invalidated
		errors.destroy_error(err)
	}
	it2.destroy()

	// Invalidation after clear.
	mut it3 := bt.range_iter(0, 100)!
	bt.clear()
	if _, _ := it3.next() {
		assert false
	} else {
		assert errors.code_of(err) == err_iterator_invalidated
		errors.destroy_error(err)
	}
	it3.destroy()
}

fn test_radix_tree_split_merge_and_owned_keys() ! {
	mut rt := new_radix_tree[int](RadixConfig{
		max_entries:   16
		max_key_bytes: 32
	})!
	defer {
		rt.destroy()
	}

	// Empty key support.
	rt.insert('', 1)!
	assert (rt.get('') or { -1 }) == 1
	assert rt.len() == 1

	// Dynamic caller key freed immediately after insert.
	mut kbuf := []u8{cap: 12}
	for b in '/api/v1/user'.bytes() {
		kbuf << b
	}
	dyn_key := kbuf.bytestr()
	unsafe { kbuf.free() }
	rt.insert(dyn_key, 42)!
	unsafe { dyn_key.free() }
	assert (rt.get('/api/v1/user') or { -1 }) == 42

	rt.insert('/api/v1', 100)!
	rt.insert('/api/v1/users', 200)!
	rt.insert('/api/v2/items', 300)!
	assert rt.len() == 5

	// Duplicate rejected.
	if _ := rt.insert('/api/v1', 999) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
	}

	// Oversized key rejected.
	if _ := rt.insert('012345678901234567890123456789012', 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
	}

	// prefix_count and longest_prefix.
	assert rt.prefix_count('/api/v1') == 3
	assert rt.prefix_count('/api') == 4
	assert rt.prefix_count('/none') == 0

	m := rt.longest_prefix('/api/v1/users/99') or {
		assert false
		PrefixMatch[int]{}
	}
	assert m.matched_len == 13
	assert m.value == 200

	// Remove leaf and internal node, verifying collapse and longest_prefix fallback.
	assert (rt.remove('/api/v1/users') or { -1 }) == 200
	assert (rt.remove('/api/v1/user') or { -1 }) == 42
	m2 := rt.longest_prefix('/api/v1/users/99') or {
		assert false
		PrefixMatch[int]{}
	}
	assert m2.matched_len == 7
	assert m2.value == 100
	assert rt.prefix_count('/api/v1') == 1

	rt.clear()
	assert rt.is_empty()
	rt.destroy()
	rt.destroy()
}

fn test_interval_tree_duplicates_touching_and_atomic() ! {
	mut it := new_interval_tree[int](IntervalTreeConfig{
		max_entries: 16
	})!
	defer {
		it.destroy()
	}

	// Invalid interval start >= end.
	if _ := it.insert(Interval{ start: 10, end: 10 }, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_range
		errors.destroy_error(err)
	}

	id1 := it.insert(Interval{ start: 10, end: 20 }, 1)!
	id2 := it.insert(Interval{ start: 10, end: 20 }, 2)!
	id3 := it.insert(Interval{ start: 20, end: 30 }, 3)!
	assert id1 != id2 && id2 != id3
	assert it.len() == 3

	// Touching [20, 30) does NOT overlap [10, 20).
	assert it.overlap_count(Interval{ start: 10, end: 20 })! == 2
	assert it.overlap_count(Interval{ start: 20, end: 30 })! == 1

	// Buffer too small fails atomically.
	mut small := []IntervalEntry[int]{len: 1, init: IntervalEntry[int]{
		id:    999
		value: -1
	}}
	if _ := it.overlap_into(Interval{ start: 12, end: 18 }, mut small) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert small[0].id == 999
	unsafe { small.free() }

	// Remove id1 and double-remove id1 -> 20505.
	assert it.remove(id1)! == 1
	if _ := it.remove(id1) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_found
		errors.destroy_error(err)
	}

	mut out := []IntervalEntry[int]{len: 2}
	defer {
		unsafe { out.free() }
	}
	cnt := it.overlap_into(Interval{ start: 12, end: 18 }, mut out)!
	assert cnt == 1
	assert out[0].id == id2 && out[0].value == 2

	it.clear()
	assert it.is_empty()
	it.destroy()
	it.destroy()
}

fn test_heap_min_max_replace_and_cap() ! {
	mut min_h := new_heap[int](HeapConfig{
		initial_cap: 2
		max_cap:     4
	}, collections.compare_int)!
	defer {
		min_h.destroy()
	}

	if _ := min_h.replace_top(5) {
		assert false
	} else {
		assert errors.code_of(err) == err_empty
		errors.destroy_error(err)
	}

	for v in [30, 10, 40, 20] {
		min_h.push(v)!
	}
	assert min_h.len() == 4
	assert (min_h.peek() or { -1 }) == 10

	if _ := min_h.push(50) {
		assert false
	} else {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
	}

	old := min_h.replace_top(15)!
	assert old == 10
	mut expected := [15, 20, 30, 40]
	defer {
		unsafe { expected.free() }
	}
	for exp in expected {
		assert (min_h.pop() or { -1 }) == exp
	}
	assert min_h.pop() == none

	mut max_h := new_heap[int](HeapConfig{
		initial_cap: 2
		max_cap:     8
	}, cmp_rev_int)!
	defer {
		max_h.destroy()
	}
	for v in [5, 1, 9, 3] {
		max_h.push(v)!
	}
	assert (max_h.pop() or { -1 }) == 9
	assert (max_h.pop() or { -1 }) == 5
	max_h.clear()
	assert max_h.is_empty()
}

fn test_tree_zero_values() {
	mut bt := BTree[int, int]{}
	if _ := bt.insert(1, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	assert bt.len() == 0
	assert bt.get(1) == none
	bt.destroy()

	mut it := BTreeRangeIter[int, int]{}
	if _, _ := it.next() {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	it.destroy()

	mut rt := RadixTree[int]{}
	if _ := rt.insert('a', 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	assert rt.len() == 0
	assert rt.longest_prefix('a') == none
	rt.destroy()

	mut ivt := IntervalTree[int]{}
	if _ := ivt.insert(Interval{ start: 0, end: 1 }, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	assert ivt.len() == 0
	ivt.destroy()

	mut hp := Heap[int]{}
	if _ := hp.push(1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	assert hp.len() == 0
	assert hp.peek() == none
	hp.destroy()
}

fn test_btree_absent_remove_preserves_version_and_live_iter() ! {
	mut bt := new_btree[int, int](BTreeConfig{
		order:       2
		max_entries: 32
	}, collections.compare_int)!
	defer {
		bt.destroy()
	}
	for i in 1 .. 15 {
		bt.insert(i * 10, i * 100)!
	}
	assert bt.len() == 14

	mut it := bt.range_iter(10, 150)!
	defer {
		it.destroy()
	}
	first_entry, ok := it.next()!
	assert ok
	assert first_entry.key == 10
	assert first_entry.value == 100

	ver_before := bt.version()
	for i in 0 .. 40 {
		absent_k := i * 10 + 5
		assert bt.remove(absent_k) == none
	}
	assert bt.version() == ver_before
	assert bt.len() == 14

	for expected_i in 2 .. 15 {
		entry, has_next := it.next()!
		assert has_next
		assert entry.key == expected_i * 10
		assert entry.value == expected_i * 100
	}
	_, done := it.next()!
	assert !done
}

fn test_btree_duplicate_insert_on_full_root_preserves_version_and_root() ! {
	mut bt := new_btree[int, int](BTreeConfig{
		order:       2
		max_entries: 16
	}, collections.compare_int)!
	defer {
		bt.destroy()
	}
	bt.insert(10, 100)!
	bt.insert(20, 200)!
	bt.insert(30, 300)!
	assert bt.root != unsafe { nil }
	assert bt.root.n == 3
	assert bt.root.leaf
	root_before := bt.root
	ver_before := bt.version()

	if _ := bt.insert(20, 999) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
	}
	assert bt.version() == ver_before
	assert bt.root == root_before
	assert bt.root.n == 3
	assert bt.root.leaf
	assert bt.len() == 3
	assert (bt.get(20) or { -1 }) == 200
}

fn test_radix_tree_deep_nested_prefixes_no_leak() ! {
	mut rt := new_radix_tree[int](RadixConfig{
		max_entries:   64
		max_key_bytes: 64
	})!
	defer {
		rt.destroy()
	}
	full := 'a'.repeat(50)
	defer {
		unsafe { full.free() }
	}
	for i in 1 .. 51 {
		k := full[..i]
		rt.insert(k, i)!
		unsafe { k.free() }
	}
	assert rt.len() == 50
	assert (rt.get(full) or { -1 }) == 50

	assert (rt.remove(full) or { -1 }) == 50
	for i := 45; i >= 5; i -= 5 {
		k := full[..i]
		assert (rt.remove(k) or { -1 }) == i
		unsafe { k.free() }
	}
	assert rt.len() == 40
	k49 := full[..49]
	assert (rt.get(k49) or { -1 }) == 49
	unsafe { k49.free() }
	assert rt.get(full) == none
}
