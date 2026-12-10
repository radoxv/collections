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
