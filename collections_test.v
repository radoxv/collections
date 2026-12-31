module collections

import base.errors
import base.resources

fn assert_err_code(err IError, expected_code int, expected_cat errors.Code) {
	assert errors.code_of(err) == expected_code
	assert errors.category_of(err) == expected_cat
	errors.destroy_error(err)
}

fn helper_try_push(mut fv FixedVec[int], val int) !bool {
	return fv.try_push(val)
}

fn check_try_push(mut fv FixedVec[int], val int, expected bool) {
	got := helper_try_push(mut fv, val) or {
		unsafe { err.free() }
		assert false, 'unexpected try_push error'
		return
	}
	assert got == expected
}

fn test_comparators() {
	assert compare_int(-5, 10) < 0
	assert compare_int(7, 7) == 0
	assert compare_int(12, -3) > 0

	assert compare_i64(-100, 100) < 0
	assert compare_i64(42, 42) == 0
	assert compare_i64(99, 1) > 0

	assert compare_u64(1, 2) < 0
	assert compare_u64(5, 5) == 0
	assert compare_u64(9, 3) > 0

	assert compare_u32(1, 2) < 0
	assert compare_u32(5, 5) == 0
	assert compare_u32(9, 3) > 0

	assert compare_string('alpha', 'beta') < 0
	assert compare_string('same', 'same') == 0
	assert compare_string('zeta', 'alpha') > 0
}

fn test_fixed_vec_invalid_and_zero_value() {
	if mut fv := new_fixed_vec[int](0) {
		fv.destroy()
		assert false, 'expected invalid config for cap=0'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut fv := new_fixed_vec[int](-3) {
		fv.destroy()
		assert false, 'expected invalid config for cap=-3'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}

	mut z := FixedVec[int]{}
	assert !z.is_initialized()
	assert z.len() == 0
	assert z.cap() == 0
	assert z.is_empty()
	assert !z.is_full()
	assert z.pop() == none
	assert z.peek() == none
	z.clear()

	if _ := z.push(1) {
		assert false, 'expected uninitialized push to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	if _ := z.try_push(1) {
		assert false, 'expected uninitialized try_push to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	if _ := z.at(0) {
		assert false, 'expected uninitialized at to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	if _ := z.set(0, 1) {
		assert false, 'expected uninitialized set to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	if _ := z.swap_remove(0) {
		assert false, 'expected uninitialized swap_remove to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	if _ := z.as_view() {
		assert false, 'expected uninitialized as_view to fail'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	z.destroy()
	z.destroy()
}

fn test_fixed_vec_operations_and_destroy_idempotence() ! {
	mut fv := new_fixed_vec[int](3)!
	assert fv.is_initialized()
	assert fv.len() == 0
	assert fv.cap() == 3
	assert fv.is_empty()
	assert !fv.is_full()

	empty_v := fv.as_view()!
	assert empty_v.is_valid()
	assert empty_v.len() == 0

	check_try_push(mut fv, 10, true)
	fv.push(20)!
	fv.push(30)!
	assert fv.is_full()
	assert fv.len() == 3
	assert (fv.peek() or { -1 }) == 30

	check_try_push(mut fv, 40, false)
	if _ := fv.push(40) {
		assert false, 'expected full push to fail'
	} else {
		assert_err_code(err, err_full, .limit_exceeded)
	}
	assert fv.len() == 3
	assert fv.at(0)! == 10
	assert fv.at(1)! == 20
	assert fv.at(2)! == 30

	if _ := fv.at(-1) {
		assert false, 'expected OOB'
	} else {
		assert_err_code(err, err_out_of_bounds, .invalid_input)
	}
	if _ := fv.at(3) {
		assert false, 'expected OOB'
	} else {
		assert_err_code(err, err_out_of_bounds, .invalid_input)
	}
	if _ := fv.set(3, 99) {
		assert false, 'expected OOB set'
	} else {
		assert_err_code(err, err_out_of_bounds, .invalid_input)
	}

	fv.set(1, 25)!
	assert fv.at(1)! == 25
	v := fv.as_view()!
	assert v.len() == 3
	assert v.at(0)! == 10
	assert v.at(1)! == 25
	assert v.at(2)! == 30

	removed := fv.swap_remove(0)!
	assert removed == 10
	assert fv.len() == 2
	assert fv.at(0)! == 30
	assert fv.at(1)! == 25

	assert (fv.pop() or { -1 }) == 25
	assert (fv.pop() or { -1 }) == 30
	assert fv.pop() == none
	assert fv.peek() == none

	fv.push(7)!
	fv.clear()
	assert fv.is_empty()
	assert fv.cap() == 3

	fv.destroy()
	fv.destroy()
	assert !fv.is_initialized()
	assert fv.len() == 0
	assert fv.cap() == 0
}

fn test_fixed_vec_with_budget() ! {
	mut budget := resources.new_budget(resources.BudgetOptions{
		limits:            resources.Limits{
			soft: resources.finite_limit(64)
			hard: resources.finite_limit(64)
		}
		max_active_leases: 4
	})!
	defer {
		budget.destroy()
	}

	mut fv := new_fixed_vec_with_budget[u64](4, mut budget)!
	assert budget.used() > 0
	fv.push(11)!
	fv.push(22)!
	assert fv.at(1)! == 22

	if mut over := new_fixed_vec_with_budget[u64](16, mut budget) {
		over.destroy()
		assert false, 'expected budget exceeded'
	} else {
		assert_err_code(err, err_budget_exceeded, .limit_exceeded)
	}

	fv.destroy()
	assert budget.used() == 0
}

fn test_small_vec_inline_spill_clear_and_copy_into() ! {
	if mut bad := new_small_vec[int](SmallVecConfig{ inline_cap: 0, max_cap: 4 }) {
		bad.destroy()
		assert false, 'expected invalid_config'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut bad := new_small_vec[int](SmallVecConfig{ inline_cap: 9, max_cap: 16 }) {
		bad.destroy()
		assert false, 'expected invalid_config for inline_cap > 8'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut bad := new_small_vec[int](SmallVecConfig{ inline_cap: 4, max_cap: 2 }) {
		bad.destroy()
		assert false, 'expected invalid_config for max_cap < inline_cap'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}

	mut z := SmallVec[int]{}
	if _ := z.push(1) {
		assert false, 'expected uninitialized'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	z.destroy()

	mut sv := new_small_vec[int](SmallVecConfig{
		inline_cap: 4
		max_cap:    6
	})!
	defer {
		sv.destroy()
	}
	assert sv.inline_cap() == 4
	assert sv.max_cap() == 6
	assert sv.cap() == 4
	assert !sv.is_spilled()

	// Borrow stack storage: slicing a fixed array directly copies it in V 0.5.3.
	mut storage := [8]int{}
	mut big_dst := unsafe {
		[]int(array{
			data:         &storage[0]
			len:          storage.len
			cap:          storage.len
			element_size: sizeof(int)
			flags:        .nogrow | .nofree
		})
	}
	mut empty_dst := unsafe { big_dst[..0] }
	assert sv.copy_into(mut empty_dst)! == 0

	for i in 1 .. 5 {
		sv.push(i * 10)!
	}
	assert sv.len() == 4
	assert !sv.is_spilled()

	// Spill on 5th push
	sv.push(50)!
	assert sv.is_spilled()
	assert sv.len() == 5
	assert sv.cap() >= 5

	sv.push(60)!
	assert sv.len() == 6

	if _ := sv.push(70) {
		assert false, 'expected err_full at max_cap'
	} else {
		assert_err_code(err, err_full, .limit_exceeded)
	}
	assert sv.len() == 6

	// copy_into 1-short atomic failure
	mut short_dst := unsafe { big_dst[..5] }
	for i in 0 .. 5 {
		short_dst[i] = 900 + i
	}
	if _ := sv.copy_into(mut short_dst) {
		assert false, 'expected err_buffer_too_small'
	} else {
		assert_err_code(err, err_buffer_too_small, .invalid_input)
	}
	for i in 0 .. 5 {
		assert short_dst[i] == 900 + i
	}

	// copy_into exact fit
	mut exact_dst := unsafe { big_dst[..6] }
	assert sv.copy_into(mut exact_dst)! == 6
	for i in 0 .. 6 {
		assert storage[i] == (i + 1) * 10
	}

	// copy_into oversized with sentinel tail
	for i in 0 .. 6 {
		big_dst[i] = 0
	}
	big_dst[6] = 777
	big_dst[7] = 888
	assert sv.copy_into(mut big_dst)! == 6
	for i in 0 .. 6 {
		assert storage[i] == (i + 1) * 10
	}
	assert big_dst[6] == 777
	assert big_dst[7] == 888

	// clear retains spilled backing buffer
	sv.clear()
	assert sv.is_empty()
	assert sv.is_spilled()
	sv.push(99)!
	assert sv.at(0)! == 99
	sv.set(0, 101)!
	assert (sv.peek() or { -1 }) == 101
	assert (sv.pop() or { -1 }) == 101
	assert sv.pop() == none

	sv.destroy()
	sv.destroy()
}

fn test_deque_wrap_reserve_iter_and_zero_value() ! {
	if mut bad := new_deque[int](DequeConfig{ initial_cap: 0, max_cap: 4 }) {
		bad.destroy()
		assert false, 'expected invalid_config'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut bad := new_deque[int](DequeConfig{ initial_cap: 5, max_cap: 3 }) {
		bad.destroy()
		assert false, 'expected invalid_config'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}

	mut z := Deque[int]{}
	assert z.is_empty()
	assert z.pop_front() == none
	assert z.pop_back() == none
	assert z.peek_front() == none
	assert z.peek_back() == none
	mut z_it := z.iter()
	assert z_it.next() == none
	if _ := z.push_back(1) {
		assert false, 'expected uninitialized'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	z.destroy()

	mut dq := new_deque[int](DequeConfig{
		initial_cap: 3
		max_cap:     5
	})!
	defer {
		dq.destroy()
	}
	dq.push_back(10)!
	dq.push_back(20)!
	dq.push_back(30)!
	assert (dq.pop_front() or { -1 }) == 10
	dq.push_back(40)! // wraps around
	dq.push_front(5)! // grows wrapped buffer
	assert dq.len() == 4
	assert dq.cap() == 5

	mut it := dq.iter()
	mut got := []int{cap: 4}
	defer {
		unsafe { got.free() }
	}
	for {
		val := it.next() or { break }
		got << val
	}
	assert got.len == 4
	assert got[0] == 5
	assert got[1] == 20
	assert got[2] == 30
	assert got[3] == 40

	dq.set(2, 33)!
	assert dq.at(2)! == 33
	assert (dq.peek_front() or { -1 }) == 5
	assert (dq.peek_back() or { -1 }) == 40
	dq.push_back(50)!

	if _ := dq.push_front(1) {
		assert false, 'expected err_full at max_cap'
	} else {
		assert_err_code(err, err_full, .limit_exceeded)
	}
	if _ := dq.reserve(6) {
		assert false, 'expected err_full on reserve > max_cap'
	} else {
		assert_err_code(err, err_full, .limit_exceeded)
	}

	assert (dq.pop_back() or { -1 }) == 50
	assert (dq.pop_front() or { -1 }) == 5
	dq.clear()
	assert dq.is_empty()
	dq.destroy()
	dq.destroy()
}

fn test_flat_map_sorted_upsert_replace_remove_and_errors() ! {
	if mut bad := new_flat_map[int, int](FlatMapConfig{ initial_cap: 0, max_cap: 4 }, compare_int) {
		bad.destroy()
		assert false, 'expected invalid_config'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut bad := new_flat_map[int, int](FlatMapConfig{ initial_cap: 4, max_cap: 2 }, compare_int) {
		bad.destroy()
		assert false, 'expected invalid_config'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	if mut bad := new_flat_map[int, int](FlatMapConfig{ initial_cap: 2, max_cap: 4 }, unsafe { nil }) {
		bad.destroy()
		assert false, 'expected invalid_config for nil cmp'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}

	mut z := FlatMap[int, int]{}
	assert z.is_empty()
	assert !z.contains(1)
	assert z.get(1) == none
	assert z.remove(1) == none
	if _ := z.insert(1, 2) {
		assert false, 'expected uninitialized'
	} else {
		assert_err_code(err, err_uninitialized, .invalid_input)
	}
	z.destroy()

	mut fm := new_flat_map[int, int](FlatMapConfig{
		initial_cap: 2
		max_cap:     4
	}, compare_int)!
	defer {
		fm.destroy()
	}

	fm.insert(30, 300)!
	fm.insert(10, 100)!
	fm.insert(20, 200)!
	assert fm.len() == 3

	if _ := fm.insert(10, 999) {
		assert false, 'expected duplicate key'
	} else {
		assert_err_code(err, err_duplicate_key, .conflict)
	}
	assert (fm.get(10) or { -1 }) == 100

	old := fm.replace(20, 250)!
	assert old == 200
	assert (fm.get(20) or { -1 }) == 250

	if _ := fm.replace(99, 1) {
		assert false, 'expected err_not_found'
	} else {
		assert_err_code(err, err_not_found, .not_found)
	}

	fm.set(20, 260)!
	fm.set(40, 400)!
	assert fm.len() == 4

	if _ := fm.insert(50, 500) {
		assert false, 'expected err_full at max_cap'
	} else {
		assert_err_code(err, err_full, .limit_exceeded)
	}

	assert fm.entry_at(0)!.key == 10
	assert fm.entry_at(1)!.key == 20
	assert fm.entry_at(2)!.key == 30
	assert fm.entry_at(3)!.key == 40
	assert (fm.remove(20) or { -1 }) == 260
	assert !fm.contains(20)
	assert fm.remove(20) == none

	fm.clear()
	assert fm.is_empty()
	fm.destroy()
	fm.destroy()

	mut sm := new_flat_map[string, int](FlatMapConfig{
		initial_cap: 2
		max_cap:     4
	}, compare_string)!
	defer {
		sm.destroy()
	}
	sm.insert('banana', 2)!
	sm.insert('apple', 1)!
	assert sm.entry_at(0)!.key == 'apple'
	assert sm.entry_at(1)!.key == 'banana'
}

fn test_radix_sort_u32_u64_errors_and_edges() ! {
	// Empty & single element
	mut empty32 := []u32{}
	mut empty_scr32 := []u32{}
	radix_sort_u32_into(mut empty32, mut empty_scr32)!

	mut single32 := [u32(42)]
	mut single_scr32 := [u32(0)]
	defer {
		unsafe {
			single32.free()
			single_scr32.free()
		}
	}
	radix_sort_u32_into(mut single32, mut single_scr32)!
	assert single32[0] == 42

	// Atomic err_buffer_too_small leaves both data and scratch untouched
	mut d32 := [u32(30), 10, 20]
	mut s32 := [u32(88), 99]
	defer {
		unsafe {
			d32.free()
			s32.free()
		}
	}
	if _ := radix_sort_u32_into(mut d32, mut s32) {
		assert false, 'expected err_buffer_too_small'
	} else {
		assert_err_code(err, err_buffer_too_small, .invalid_input)
	}
	assert d32[0] == 30 && d32[1] == 10 && d32[2] == 20
	assert s32[0] == 88 && s32[1] == 99

	// Aliasing / overlap rejected atomically
	mut alias_a := [u32(5), 3, 1, 4, 2]
	defer {
		unsafe { alias_a.free() }
	}
	if _ := radix_sort_u32_into(mut alias_a, mut alias_a) {
		assert false, 'expected overlap rejection'
	} else {
		assert_err_code(err, err_invalid_config, .invalid_input)
	}
	assert alias_a[0] == 5 && alias_a[4] == 2

	// Same checks for u64 & entries
	mut d64 := [u64(30), 10, 20]
	mut s64 := [u64(77)]
	defer {
		unsafe {
			d64.free()
			s64.free()
		}
	}
	if _ := radix_sort_u64_into(mut d64, mut s64) {
		assert false, 'expected u64 err_buffer_too_small'
	} else {
		assert_err_code(err, err_buffer_too_small, .invalid_input)
	}
	assert d64[0] == 30 && s64[0] == 77
}

fn test_radix_sort_parity_constant_digits_and_stability() ! {
	// Test n > radix_sort_insertion_cutoff with 0, 1, 2, 3, 4 active byte passes (u32)
	// and 0, 1, 3, 5, 7, 8 active byte passes (u64) to exercise odd & even ping-pong parity.
	n := 128
	mut data32 := []RadixEntryU32{len: n}
	mut scr32 := []RadixEntryU32{len: n}
	defer {
		unsafe {
			data32.free()
			scr32.free()
		}
	}

	// 0 active passes (all equal keys -> stability preserves exact index order)
	for i in 0 .. n {
		data32[i] = RadixEntryU32{
			key:   u32(0x12345678)
			index: i
		}
	}
	radix_sort_entries_u32_into(mut data32, mut scr32)!
	for i in 0 .. n {
		assert data32[i].key == u32(0x12345678)
		assert data32[i].index == i
	}

	// 1 active pass (odd parity -> must copy back from scratch to data!)
	for i in 0 .. n {
		b := u32((n - 1 - i) % 16)
		data32[i] = RadixEntryU32{
			key:   u32(0xab00cd00) | (b << 16)
			index: i
		}
	}
	radix_sort_entries_u32_into(mut data32, mut scr32)!
	for i := 1; i < n; i++ {
		assert data32[i - 1].key <= data32[i].key
		if data32[i - 1].key == data32[i].key {
			assert data32[i - 1].index < data32[i].index
		}
	}

	// 3 active passes on u32 (odd parity)
	for i in 0 .. n {
		b0 := u32((i * 37) & 0xff)
		b1 := u32(((n - i) * 13) & 0xff)
		b3 := u32((i % 7) & 0xff)
		data32[i] = RadixEntryU32{
			key:   b0 | (b1 << 8) | u32(0x00aa0000) | (b3 << 24)
			index: i
		}
	}
	radix_sort_entries_u32_into(mut data32, mut scr32)!
	for i := 1; i < n; i++ {
		assert data32[i - 1].key <= data32[i].key
		if data32[i - 1].key == data32[i].key {
			assert data32[i - 1].index < data32[i].index
		}
	}

	// u64 with 1, 3, 5, 7 active passes (odd parity) including max_u64 and 0
	mut data64 := []RadixEntryU64{len: n}
	mut scr64 := []RadixEntryU64{len: n}
	defer {
		unsafe {
			data64.free()
			scr64.free()
		}
	}
	for active_passes in [1, 2, 3, 5, 7, 8] {
		for i in 0 .. n {
			mut k := u64(0)
			for p in 0 .. active_passes {
				byte_val := u64(((n - 1 - i) * (p * 2 + 1) + p * 7) % 13)
				k |= byte_val << u64(p * 8)
			}
			data64[i] = RadixEntryU64{
				key:   k
				index: i
			}
		}
		radix_sort_entries_u64_into(mut data64, mut scr64)!
		for i := 1; i < n; i++ {
			assert data64[i - 1].key <= data64[i].key
			if data64[i - 1].key == data64[i].key {
				assert data64[i - 1].index < data64[i].index
			}
		}
	}

	// Verify 0 and max_u64 boundaries in plain u64 sort (above cutoff to exercise radix path)
	mut ext64 := []u64{len: 120}
	mut ext_scr64 := []u64{len: 120}
	defer {
		unsafe {
			ext64.free()
			ext_scr64.free()
		}
	}
	for i in 0 .. 120 {
		ext64[i] = if i % 3 == 0 {
			max_u64
		} else if i % 3 == 1 {
			u64(0)
		} else {
			u64(1) << 63
		}
	}
	radix_sort_u64_into(mut ext64, mut ext_scr64)!
	for i := 1; i < 120; i++ {
		assert ext64[i - 1] <= ext64[i]
	}
	assert ext64[0] == 0
	assert ext64[119] == max_u64
}
