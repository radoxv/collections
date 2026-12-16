module search

import collections
import base.errors

fn test_index_range_helpers() {
	empty := IndexRange{
		start: 3
		end:   3
	}
	assert empty.len() == 0
	assert empty.is_empty()

	inv := IndexRange{
		start: 5
		end:   2
	}
	assert inv.len() == 0
	assert inv.is_empty()

	r := IndexRange{
		start: 1
		end:   4
	}
	assert r.len() == 3
	assert !r.is_empty()
}

fn test_sorted_view_basic_and_errors() ! {
	mut empty_arr := []int{}
	sv_empty := new_sorted_view[int](empty_arr, collections.compare_int)!
	assert sv_empty.len() == 0
	assert sv_empty.is_empty()
	assert sv_empty.lower_bound(5) == 0
	assert sv_empty.upper_bound(5) == 0
	assert sv_empty.find(5) == none
	assert !sv_empty.contains(5)
	if _ := sv_empty.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	// Nil comparator rejected (21101)
	if _ := new_sorted_view[int](empty_arr, unsafe { nil }) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Unsorted rejected (21103)
	mut bad := [10, 30, 20, 40]
	defer {
		unsafe { bad.free() }
	}
	if _ := new_sorted_view[int](bad, collections.compare_int) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_sorted
		errors.destroy_error(err)
	}

	// Zero-value safety
	zv := SortedView[int]{}
	assert zv.len() == 0
	assert zv.is_empty()
	assert zv.lower_bound(10) == 0
	assert zv.upper_bound(10) == 0
	assert zv.find(10) == none
	assert !zv.contains(10)
	if _ := zv.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	// Bounds & equal_range with duplicates
	mut arr := [10, 20, 20, 20, 30, 50]
	defer {
		unsafe { arr.free() }
	}
	sv := new_sorted_view[int](arr, collections.compare_int)!
	assert sv.len() == 6
	assert !sv.is_empty()
	assert sv.lower_bound(20) == 1
	assert sv.upper_bound(20) == 4
	er := sv.equal_range(20)
	assert er.start == 1 && er.end == 4 && er.len() == 3
	assert sv.find(20) or { -1 } == 1
	assert sv.contains(20)
	assert sv.find(25) == none
	assert !sv.contains(25)
	assert sv.lower_bound(5) == 0
	assert sv.lower_bound(60) == 6
	assert sv.at(0)! == 10
	assert sv.at(5)! == 50
}

fn check_eytzinger_size(sz int) ! {
	mut arr := []int{cap: sz}
	defer {
		unsafe { arr.free() }
	}
	for i in 0 .. sz {
		arr << (i * 2 + 1)
	}
	mut ey := new_eytzinger[int](arr, collections.compare_int)!
	assert ey.len() == sz
	assert ey.is_empty() == (sz == 0)
	for i in 0 .. sz {
		val := arr[i]
		assert ey.at_original(i)! == val
		assert ey.lower_bound(val) == i
		assert ey.find(val) or { -1 } == i
		assert ey.contains(val)
		assert ey.lower_bound(val - 1) == i
		assert ey.find(val - 1) == none
		assert !ey.contains(val - 1)
	}
	assert ey.lower_bound(sz * 2 + 10) == sz
	ey.destroy()
	ey.destroy()
}

fn test_eytzinger_sizes_and_duplicates() ! {
	sizes := [0, 1, 2, 3, 7, 8, 15, 16, 17]
	defer {
		unsafe { sizes.free() }
	}
	for sz in sizes {
		check_eytzinger_size(sz)!
	}

	// Duplicate run
	mut dups := [1, 2, 2, 2, 2, 3]
	defer {
		unsafe { dups.free() }
	}
	mut ey_dup := new_eytzinger[int](dups, collections.compare_int)!
	assert ey_dup.lower_bound(2) == 1
	assert ey_dup.find(2) or { -1 } == 1
	assert ey_dup.contains(2)
	assert ey_dup.lower_bound(4) == 6
	assert ey_dup.find(4) == none
	ey_dup.destroy()

	// Zero-value & destroyed checks
	mut zv := Eytzinger[int]{}
	assert zv.len() == 0
	assert zv.is_empty()
	assert zv.lower_bound(1) == 0
	assert zv.find(1) == none
	assert !zv.contains(1)
	if _ := zv.at_original(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zv.destroy()
}

fn test_implicit_btree_block_lens_and_duplicates() ! {
	mut arr := [1, 2, 2, 2, 2, 3]
	defer {
		unsafe { arr.free() }
	}

	// Invalid block_len < 2 rejected (21101)
	if _ := new_implicit_btree[int](arr, 1, collections.compare_int) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Nil cmp rejected
	if _ := new_implicit_btree[int](arr, 2, unsafe { nil }) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Unsorted rejected
	mut bad := [3, 1, 2]
	defer {
		unsafe { bad.free() }
	}
	if _ := new_implicit_btree[int](bad, 2, collections.compare_int) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_sorted
		errors.destroy_error(err)
	}

	block_lens := [2, 3, 4, 8, 16]
	defer {
		unsafe { block_lens.free() }
	}
	for bl in block_lens {
		mut bt := new_implicit_btree[int](arr, bl, collections.compare_int)!
		assert bt.block_len() == bl
		assert bt.len() == 6
		assert !bt.is_empty()
		assert bt.lower_bound(2) == 1
		assert bt.find(2) or { -1 } == 1
		assert bt.contains(2)
		assert bt.lower_bound(0) == 0
		assert bt.find(0) == none
		assert !bt.contains(0)
		assert bt.lower_bound(3) == 5
		assert bt.find(3) or { -1 } == 5
		assert bt.lower_bound(4) == 6
		assert bt.find(4) == none
		bt.destroy()
		bt.destroy()
	}

	// Empty ImplicitBTree
	mut empty := []int{}
	mut bt_empty := new_implicit_btree[int](empty, 4, collections.compare_int)!
	assert bt_empty.len() == 0
	assert bt_empty.is_empty()
	assert bt_empty.block_len() == 4
	assert bt_empty.lower_bound(1) == 0
	assert bt_empty.find(1) == none
	bt_empty.destroy()
}

fn test_prefix_index_collations_ownership_and_errors() ! {
	mut items := ['APP', 'app', 'apple', 'boat']
	defer {
		unsafe { (&array(&items)).free() }
	}

	// Unset collation rejected (21101)
	if _ := new_prefix_index(items, .unset) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// .byte_lex
	mut pi_lex := new_prefix_index(items, .byte_lex)!
	assert pi_lex.len() == 4
	assert pi_lex.collation() == .byte_lex
	assert !pi_lex.is_empty()
	r_lex := pi_lex.prefix('app')!
	assert r_lex.start == 1 && r_lex.end == 3 && r_lex.len() == 2
	r_all := pi_lex.prefix('')!
	assert r_all.start == 0 && r_all.end == 4
	r_miss := pi_lex.prefix('cat')!
	assert r_miss.is_empty()
	assert pi_lex.at(0)! == 'APP'
	assert pi_lex.at(3)! == 'boat'
	if _ := pi_lex.at(4) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}
	pi_lex.destroy()
	pi_lex.destroy()

	// .ascii_ci
	mut pi_ci := new_prefix_index(items, .ascii_ci)!
	assert pi_ci.collation() == .ascii_ci
	r_ci := pi_ci.prefix('app')!
	assert r_ci.start == 0 && r_ci.end == 3 && r_ci.len() == 3
	pi_ci.destroy()

	// Unsorted under .byte_lex ('a' > 'B' in ASCII)
	mut unsorted := ['apple', 'Boat']
	defer {
		unsafe { (&array(&unsorted)).free() }
	}
	if _ := new_prefix_index(unsorted, .byte_lex) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_sorted
		errors.destroy_error(err)
	}

	// Caller-freed cloned input strings remain valid in PrefixIndex
	s1 := 'alpha'.clone()
	s2 := 'alpine'.clone()
	mut owned_in := [s1, s2]
	mut owned_freed := false
	defer {
		if !owned_freed {
			unsafe { owned_in.free() }
		}
	}
	mut pi_owned := new_prefix_index(owned_in, .byte_lex)!
	unsafe {
		owned_in.free()
	}
	owned_freed = true
	assert pi_owned.at(0)! == 'alpha'
	assert pi_owned.at(1)! == 'alpine'
	r_al := pi_owned.prefix('alp')!
	assert r_al.start == 0 && r_al.end == 2
	pi_owned.destroy()

	// Invalid UTF-8 rejected in constructor and query (21105)
	mut bad_bytes := [u8(0xff), u8(0x80)]
	bad_str := unsafe { tos(bad_bytes.data, bad_bytes.len) }
	mut bad_items := [bad_str]
	defer {
		unsafe {
			(&array(&bad_items)).free()
			bad_bytes.free()
		}
	}
	if _ := new_prefix_index(bad_items, .byte_lex) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_utf8
		errors.destroy_error(err)
	}

	mut pi_q := new_prefix_index(items, .byte_lex)!
	defer {
		pi_q.destroy()
	}
	if _ := pi_q.prefix(bad_str) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_utf8
		errors.destroy_error(err)
	}

	// Zero-value PrefixIndex
	mut zv := PrefixIndex{}
	assert zv.len() == 0
	assert zv.is_empty()
	assert zv.collation() == .unset
	if _ := zv.prefix('a') {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := zv.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zv.destroy()
}

fn test_prefix_index_nul_terminated_views() ! {
	mut items := ['app', 'apple', 'boat']
	defer {
		unsafe { (&array(&items)).free() }
	}
	mut pi := new_prefix_index(items, .byte_lex)!
	defer {
		pi.destroy()
	}
	assert pi.len() == 3
	for i in 0 .. pi.len() {
		s := pi.at(i)!
		assert unsafe { s.str[s.len] } == 0
	}
}

fn compare_int_desc(a int, b int) int {
	return collections.compare_int(b, a)
}

fn test_sorted_view_intersect_into_galloping_and_errors() ! {
	// Zero-value rejection
	zv := SortedView[int]{}
	mut small_items := [1, 10, 10, 500]
	mut large_items := []int{cap: 512}
	for i in 0 .. 512 {
		large_items << i * 2
	}
	large_items[5] = 10
	large_items[6] = 10
	mut dst := []int{len: 8, init: 77}
	defer {
		unsafe {
			small_items.free()
			large_items.free()
			dst.free()
		}
	}
	sv_small := new_sorted_view[int](small_items, collections.compare_int)!
	sv_large := new_sorted_view[int](large_items, collections.compare_int)!

	if _ := zv.intersect_into(sv_small, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	// Comparator mismatch rejected
	mut desc_items := [10, 5, 1]
	defer {
		unsafe { desc_items.free() }
	}
	sv_desc := new_sorted_view[int](desc_items, compare_int_desc)!
	if _ := sv_small.intersect_into(sv_desc, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Overlapping dst rejected atomically
	if _ := sv_small.intersect_into(sv_large, mut small_items) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Skewed galloping intersection (ratio 128 >= 16) with duplicates
	n := sv_small.intersect_into(sv_large, mut dst)!
	assert n == 3
	assert dst[0] == 10 && dst[1] == 10 && dst[2] == 500
	assert dst[3] == 77 // tail untouched

	// Atomic err_buffer_too_small leaves dst intact
	mut tiny := [91, 92]
	defer {
		unsafe { tiny.free() }
	}
	if _ := sv_small.intersect_into(sv_large, mut tiny) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert tiny[0] == 91 && tiny[1] == 92
}

fn test_elias_fano_edges_and_errors() ! {
	// Zero-value fail closed
	mut zef := EliasFano{}
	assert zef.len() == 0
	assert zef.is_empty()
	assert zef.lower_bound(0) == 0
	assert zef.rank(10) == 0
	assert zef.next_geq(0) == none
	assert !zef.contains(0)
	if _ := zef.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zef.destroy()

	// Unsorted rejected
	mut bad := [u64(5), 3, 7]
	defer {
		unsafe { bad.free() }
	}
	if mut ef := new_elias_fano(bad) {
		ef.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_not_sorted
		errors.destroy_error(err)
	}

	// Empty list
	mut empty := []u64{}
	mut ef_empty := new_elias_fano(empty)!
	defer {
		ef_empty.destroy()
	}
	assert ef_empty.len() == 0
	assert ef_empty.is_empty()
	assert ef_empty.byte_len() == 0
	assert ef_empty.next_geq(0) == none
	if _ := ef_empty.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	// All zeros
	mut zeros := [u64(0), 0, 0, 0]
	defer {
		unsafe { zeros.free() }
	}
	mut ef_z := new_elias_fano(zeros)!
	defer {
		ef_z.destroy()
	}
	assert ef_z.len() == 4
	assert ef_z.low_bits() == 0
	for i in 0 .. 4 {
		assert ef_z.at(i)! == 0
	}
	assert ef_z.lower_bound(0) == 0
	assert ef_z.lower_bound(1) == 4
	assert ef_z.next_geq(0)? == EliasFanoMatch{
		index: 0
		value: 0
	}
	assert ef_z.next_geq(1) == none

	// Single max_u64 and [0, max_u64] (no max_u64 + 1 overflow, l <= 63)
	mut single_max := [max_u64]
	defer {
		unsafe { single_max.free() }
	}
	mut ef_sm := new_elias_fano(single_max)!
	defer {
		ef_sm.destroy()
	}
	assert ef_sm.low_bits() == 63
	assert ef_sm.at(0)! == max_u64
	assert ef_sm.lower_bound(max_u64) == 0
	assert ef_sm.next_geq(max_u64 - 1)? == EliasFanoMatch{
		index: 0
		value: max_u64
	}

	mut extremes := [u64(0), 0, max_u64 - 1, max_u64, max_u64]
	defer {
		unsafe { extremes.free() }
	}
	mut ef_ext := new_elias_fano(extremes)!
	defer {
		ef_ext.destroy()
	}
	for i, want in extremes {
		assert ef_ext.at(i)! == want
	}
	assert ef_ext.lower_bound(0) == 0
	assert ef_ext.lower_bound(1) == 2
	assert ef_ext.lower_bound(max_u64 - 1) == 2
	assert ef_ext.lower_bound(max_u64) == 3
	assert ef_ext.contains(0)
	assert !ef_ext.contains(1)
	assert ef_ext.contains(max_u64)

	// Idempotent destroy
	ef_ext.destroy()
	ef_ext.destroy()
	assert ef_ext.len() == 0
}

fn test_implicit_btree_large_block_len_no_overflow() ! {
	mut items := [10, 20, 30]
	defer {
		unsafe { items.free() }
	}
	block_lens := [max_int / 2 + 1, max_int]
	defer {
		unsafe { block_lens.free() }
	}
	for bl in block_lens {
		mut t := new_implicit_btree[int](items, bl, collections.compare_int)!
		assert t.len() == 3
		assert t.block_len() == bl
		assert t.lower_bound(5) == 0
		assert t.lower_bound(10) == 0
		assert t.lower_bound(15) == 1
		assert t.lower_bound(20) == 1
		assert t.lower_bound(25) == 2
		assert t.lower_bound(30) == 2
		assert t.lower_bound(35) == 3
		assert t.find(10) or { -1 } == 0
		assert t.find(20) or { -1 } == 1
		assert t.find(30) or { -1 } == 2
		assert t.find(99) == none
		t.destroy()
	}
}
