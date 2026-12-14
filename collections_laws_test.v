module collections

import base.errors

struct LawPrng {
mut:
	state u64
}

fn new_law_prng(seed u64) LawPrng {
	return LawPrng{
		state: if seed == 0 { u64(0x9e3779b97f4a7c15) } else { seed }
	}
}

fn (mut p LawPrng) next_u64() u64 {
	mut x := p.state
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	p.state = x
	return x
}

fn (mut p LawPrng) next_int(bound int) int {
	if bound <= 0 {
		return 0
	}
	return int(p.next_u64() % u64(bound))
}

fn check_law_try_push(mut fv FixedVec[int], val int, expected bool) ! {
	ok := fv.try_push(val) or {
		unsafe { err.free() }
		return error('unexpected try_push error')
	}
	if ok != expected {
		return error('try_push mismatch: got=${ok}, want=${expected}')
	}
}

fn verify_fixed_vec_model(fv &FixedVec[int], model []int, cap_val int, seed u64) ! {
	if fv.len() != model.len {
		return error('seed=${seed}: FixedVec len mismatch: got=${fv.len()}, want=${model.len}')
	}
	if fv.cap() != cap_val {
		return error('seed=${seed}: FixedVec cap mismatch: got=${fv.cap()}, want=${cap_val}')
	}
	if fv.len() < 0 || fv.len() > fv.cap() {
		return error('seed=${seed}: FixedVec len out of range')
	}
	for i in 0 .. model.len {
		got := fv.at(i)!
		if got != model[i] {
			return error('seed=${seed}: FixedVec at(${i}) mismatch: got=${got}, want=${model[i]}')
		}
	}
}

fn run_fixed_vec_law(cap_val int, seed u64) ! {
	mut rng := new_law_prng(seed)
	mut fv := new_fixed_vec[int](cap_val)!
	defer {
		fv.destroy()
	}
	mut model := []int{cap: cap_val}
	defer {
		unsafe { model.free() }
	}

	for step in 0 .. 250 {
		op := rng.next_int(6)
		val := rng.next_int(10000) - 5000
		match op {
			0 {
				if model.len < cap_val {
					fv.push(val)!
					model << val
				} else {
					if _ := fv.push(val) {
						return error('seed=${seed} step=${step}: expected push full error')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				}
			}
			1 {
				if model.len < cap_val {
					check_law_try_push(mut fv, val, true)!
					model << val
				} else {
					check_law_try_push(mut fv, val, false)!
				}
			}
			2 {
				got := fv.pop()
				if model.len == 0 {
					assert got == none
				} else {
					want := model[model.len - 1]
					model.delete(model.len - 1)
					assert (got or { -99999 }) == want
				}
			}
			3 {
				if model.len > 0 {
					pos := rng.next_int(model.len)
					fv.set(pos, val)!
					model[pos] = val
				}
			}
			4 {
				if model.len > 0 {
					pos := rng.next_int(model.len)
					got := fv.swap_remove(pos)!
					want := model[pos]
					last := model[model.len - 1]
					model[pos] = last
					model.delete(model.len - 1)
					assert got == want
				}
			}
			else {
				if rng.next_int(10) == 0 {
					fv.clear()
					model.clear()
				}
			}
		}
		verify_fixed_vec_model(&fv, model, cap_val, seed)!
	}
}

fn test_law_fixed_vec_model_refinement() ! {
	caps := [1, 2, 7, 8, 9, 16]
	defer {
		unsafe { caps.free() }
	}
	for idx, cap_val in caps {
		seed := u64(0x10001 + idx * 97)
		run_fixed_vec_law(cap_val, seed)!
	}
}

fn verify_small_vec_model(sv &SmallVec[int], model []int, peak_len int, inline_cap int, seed u64) ! {
	if sv.len() != model.len {
		return error('seed=${seed}: SmallVec len mismatch: got=${sv.len()}, want=${model.len}')
	}
	want_spilled := peak_len > inline_cap
	if sv.is_spilled() != want_spilled {
		return error('seed=${seed}: SmallVec spilled mismatch: got=${sv.is_spilled()}, want=${want_spilled}')
	}
	for i in 0 .. model.len {
		got := sv.at(i)!
		if got != model[i] {
			return error('seed=${seed}: SmallVec at(${i}) mismatch: got=${got}, want=${model[i]}')
		}
	}
}

fn run_small_vec_law(ic int, mc int, seed u64) ! {
	mut rng := new_law_prng(seed)
	mut sv := new_small_vec[int](SmallVecConfig{
		inline_cap: ic
		max_cap:    mc
	})!
	defer {
		sv.destroy()
	}
	mut model := []int{cap: mc}
	defer {
		unsafe { model.free() }
	}
	mut copy_buf := []int{len: mc, cap: mc}
	defer {
		unsafe { copy_buf.free() }
	}
	mut peak_len := 0

	for step in 0 .. 250 {
		op := rng.next_int(5)
		val := rng.next_int(10000)
		match op {
			0, 1 {
				if model.len < mc {
					sv.push(val)!
					model << val
					if model.len > peak_len {
						peak_len = model.len
					}
				} else {
					if _ := sv.push(val) {
						return error('seed=${seed} step=${step}: expected small_vec full error')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				}
			}
			2 {
				got := sv.pop()
				if model.len == 0 {
					assert got == none
				} else {
					want := model[model.len - 1]
					model.delete(model.len - 1)
					assert (got or { -1 }) == want
				}
			}
			3 {
				if model.len > 0 {
					pos := rng.next_int(model.len)
					sv.set(pos, val)!
					model[pos] = val
				}
			}
			else {
				if rng.next_int(12) == 0 {
					sv.clear()
					model.clear()
				}
			}
		}
		verify_small_vec_model(&sv, model, peak_len, ic, seed)!
		n := sv.copy_into(mut copy_buf)!
		assert n == model.len
		for i in 0 .. n {
			assert copy_buf[i] == model[i]
		}
	}
}

fn test_law_small_vec_model_refinement() ! {
	inlines := [1, 4, 8, 8]
	maxes := [4, 8, 9, 16]
	defer {
		unsafe {
			inlines.free()
			maxes.free()
		}
	}
	for idx in 0 .. inlines.len {
		seed := u64(0x20002 + idx * 131)
		run_small_vec_law(inlines[idx], maxes[idx], seed)!
	}
}

fn verify_deque_model(dq &Deque[int], model []int, seed u64) ! {
	if dq.len() != model.len {
		return error('seed=${seed}: Deque len mismatch: got=${dq.len()}, want=${model.len}')
	}
	for i in 0 .. model.len {
		got := dq.at(i)!
		if got != model[i] {
			return error('seed=${seed}: Deque at(${i}) mismatch: got=${got}, want=${model[i]}')
		}
	}
	mut it := dq.iter()
	mut idx := 0
	for {
		val := it.next() or { break }
		if idx >= model.len || val != model[idx] {
			return error('seed=${seed}: Deque iter mismatch at ${idx}')
		}
		idx++
	}
	if idx != model.len {
		return error('seed=${seed}: Deque iter count mismatch: got=${idx}, want=${model.len}')
	}
}

fn model_pop_front(mut model []int) int {
	val := model[0]
	for i := 0; i < model.len - 1; i++ {
		model[i] = model[i + 1]
	}
	model.trim(model.len - 1)
	return val
}

fn run_deque_law(ic int, mc int, seed u64) ! {
	mut rng := new_law_prng(seed)
	mut dq := new_deque[int](DequeConfig{
		initial_cap: ic
		max_cap:     mc
	})!
	defer {
		dq.destroy()
	}
	mut model := []int{cap: mc}
	defer {
		unsafe { model.free() }
	}

	for step in 0 .. 300 {
		op := rng.next_int(6)
		val := rng.next_int(10000)
		match op {
			0 {
				if model.len < mc {
					dq.push_front(val)!
					model.prepend(val)
				} else {
					if _ := dq.push_front(val) {
						return error('seed=${seed} step=${step}: expected deque full')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				}
			}
			1 {
				if model.len < mc {
					dq.push_back(val)!
					model << val
				} else {
					if _ := dq.push_back(val) {
						return error('seed=${seed} step=${step}: expected deque full')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				}
			}
			2 {
				got := dq.pop_front()
				if model.len == 0 {
					assert got == none
				} else {
					want := model_pop_front(mut model)
					assert (got or { -1 }) == want
				}
			}
			3 {
				got := dq.pop_back()
				if model.len == 0 {
					assert got == none
				} else {
					want := model[model.len - 1]
					model.delete(model.len - 1)
					assert (got or { -1 }) == want
				}
			}
			4 {
				if model.len > 0 {
					pos := rng.next_int(model.len)
					dq.set(pos, val)!
					model[pos] = val
				}
			}
			else {
				if rng.next_int(15) == 0 {
					dq.clear()
					model.clear()
				}
			}
		}
		verify_deque_model(&dq, model, seed)!
	}
}

fn test_law_deque_wrap_around_and_growth() ! {
	init_caps := [1, 3, 5]
	max_caps := [7, 11, 13]
	defer {
		unsafe {
			init_caps.free()
			max_caps.free()
		}
	}
	for idx in 0 .. init_caps.len {
		seed := u64(0x30003 + idx * 173)
		run_deque_law(init_caps[idx], max_caps[idx], seed)!
	}
}

fn oracle_find(keys []int, key int) int {
	for i, k in keys {
		if k == key {
			return i
		}
	}
	return -1
}

fn verify_flat_map_model(fm &FlatMap[int, int], mkeys []int, mvals []int, seed u64) ! {
	if fm.len() != mkeys.len {
		return error('seed=${seed}: FlatMap len mismatch: got=${fm.len()}, want=${mkeys.len}')
	}
	mut prev := 0
	for i in 0 .. fm.len() {
		entry := fm.entry_at(i)!
		if i > 0 && compare_int(prev, entry.key) >= 0 {
			return error('seed=${seed}: FlatMap not strictly ascending at ${i}')
		}
		prev = entry.key
		oidx := oracle_find(mkeys, entry.key)
		if oidx < 0 || mvals[oidx] != entry.value {
			return error('seed=${seed}: FlatMap entry mismatch at ${i} key=${entry.key}')
		}
	}
	for i in 0 .. mkeys.len {
		k := mkeys[i]
		if !fm.contains(k) {
			return error('seed=${seed}: FlatMap missing key=${k}')
		}
		got := fm.get(k) or { -99999 }
		if got != mvals[i] {
			return error('seed=${seed}: FlatMap get(${k})=${got}, want=${mvals[i]}')
		}
	}
}

fn run_flat_map_law(mc int, seed u64) ! {
	mut rng := new_law_prng(seed)
	mut fm := new_flat_map[int, int](FlatMapConfig{
		initial_cap: 1
		max_cap:     mc
	}, compare_int)!
	defer {
		fm.destroy()
	}
	mut mkeys := []int{cap: mc}
	mut mvals := []int{cap: mc}
	defer {
		unsafe {
			mkeys.free()
			mvals.free()
		}
	}

	for step in 0 .. 300 {
		op := rng.next_int(5)
		key := rng.next_int(mc * 2) - mc
		val := rng.next_int(10000)
		oidx := oracle_find(mkeys, key)
		match op {
			0 {
				if oidx >= 0 {
					if _ := fm.insert(key, val) {
						return error('seed=${seed} step=${step}: expected duplicate_key')
					} else {
						assert errors.code_of(err) == err_duplicate_key
						errors.destroy_error(err)
					}
				} else if mkeys.len >= mc {
					if _ := fm.insert(key, val) {
						return error('seed=${seed} step=${step}: expected err_full')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				} else {
					fm.insert(key, val)!
					mkeys << key
					mvals << val
				}
			}
			1 {
				if oidx >= 0 {
					fm.set(key, val)!
					mvals[oidx] = val
				} else if mkeys.len >= mc {
					if _ := fm.set(key, val) {
						return error('seed=${seed} step=${step}: expected err_full')
					} else {
						assert errors.code_of(err) == err_full
						errors.destroy_error(err)
					}
				} else {
					fm.set(key, val)!
					mkeys << key
					mvals << val
				}
			}
			2 {
				if oidx >= 0 {
					old := fm.replace(key, val)!
					assert old == mvals[oidx]
					mvals[oidx] = val
				} else {
					if _ := fm.replace(key, val) {
						return error('seed=${seed} step=${step}: expected err_not_found')
					} else {
						assert errors.code_of(err) == err_not_found
						errors.destroy_error(err)
					}
				}
			}
			3 {
				got := fm.remove(key)
				if oidx < 0 {
					assert got == none
				} else {
					want := mvals[oidx]
					mkeys.delete(oidx)
					mvals.delete(oidx)
					assert (got or { -99999 }) == want
				}
			}
			else {
				if rng.next_int(15) == 0 {
					fm.clear()
					mkeys.clear()
					mvals.clear()
				}
			}
		}
		verify_flat_map_model(&fm, mkeys, mvals, seed)!
	}
}

fn test_law_flat_map_total_order_and_linear_oracle() ! {
	max_caps := [3, 8, 17]
	defer {
		unsafe { max_caps.free() }
	}
	for idx, mc in max_caps {
		seed := u64(0x40004 + idx * 211)
		run_flat_map_law(mc, seed)!
	}
}

// Independent stable bottom-up merge sort oracle for AC-26 differential verification.
fn merge_sort_oracle_u32(mut arr []RadixEntryU32, mut tmp []RadixEntryU32) {
	n := arr.len
	mut width := 1
	for width < n {
		mut left := 0
		for left < n {
			mid := if left + width < n { left + width } else { n }
			right := if left + 2 * width < n { left + 2 * width } else { n }
			mut i := left
			mut j := mid
			mut k := left
			for i < mid && j < right {
				if arr[i].key <= arr[j].key {
					tmp[k] = arr[i]
					i++
				} else {
					tmp[k] = arr[j]
					j++
				}
				k++
			}
			for i < mid {
				tmp[k] = arr[i]
				i++
				k++
			}
			for j < right {
				tmp[k] = arr[j]
				j++
				k++
			}
			for p := left; p < right; p++ {
				arr[p] = tmp[p]
			}
			left += 2 * width
		}
		width *= 2
	}
}

fn merge_sort_oracle_u64(mut arr []RadixEntryU64, mut tmp []RadixEntryU64) {
	n := arr.len
	mut width := 1
	for width < n {
		mut left := 0
		for left < n {
			mid := if left + width < n { left + width } else { n }
			right := if left + 2 * width < n { left + 2 * width } else { n }
			mut i := left
			mut j := mid
			mut k := left
			for i < mid && j < right {
				if arr[i].key <= arr[j].key {
					tmp[k] = arr[i]
					i++
				} else {
					tmp[k] = arr[j]
					j++
				}
				k++
			}
			for i < mid {
				tmp[k] = arr[i]
				i++
				k++
			}
			for j < right {
				tmp[k] = arr[j]
				j++
				k++
			}
			for p := left; p < right; p++ {
				arr[p] = tmp[p]
			}
			left += 2 * width
		}
		width *= 2
	}
}

fn check_radix_sort_case(n int, pattern int, seed u64) ! {
	mut rng := new_law_prng(seed)
	mut got32 := []RadixEntryU32{len: n}
	mut exp32 := []RadixEntryU32{len: n}
	mut scr32 := []RadixEntryU32{len: n}
	mut raw32 := []u32{len: n}
	mut raw_scr32 := []u32{len: n}
	mut got64 := []RadixEntryU64{len: n}
	mut exp64 := []RadixEntryU64{len: n}
	mut scr64 := []RadixEntryU64{len: n}
	mut raw64 := []u64{len: n}
	mut raw_scr64 := []u64{len: n}
	defer {
		unsafe {
			got32.free()
			exp32.free()
			scr32.free()
			raw32.free()
			raw_scr32.free()
			got64.free()
			exp64.free()
			scr64.free()
			raw64.free()
			raw_scr64.free()
		}
	}

	for i in 0 .. n {
		mut k32 := u32(0)
		mut k64 := u64(0)
		if pattern == 0 {
			// Sorted
			k32 = u32(i)
			k64 = u64(i)
		} else if pattern == 1 {
			// Reverse sorted
			k32 = u32(n - i)
			k64 = u64(n - i)
		} else if pattern == 2 {
			// All equal
			k32 = u32(0xdeadbeef)
			k64 = u64(0xdeadbeefcafebabe)
		} else if pattern == 3 {
			// Heavy duplicates + sparse constant bytes (exercises odd/even skips)
			k32 = u32(0x44000000) | (u32(rng.next_int(17)) << 8)
			k64 = u64(0xaa00bb00cc00dd00) | (u64(rng.next_int(19)) << 24)
		} else {
			// Full random across all bits
			r := rng.next_u64()
			k32 = u32(r)
			k64 = r
		}
		got32[i] = RadixEntryU32{
			key:   k32
			index: i
		}
		exp32[i] = got32[i]
		raw32[i] = k32
		got64[i] = RadixEntryU64{
			key:   k64
			index: i
		}
		exp64[i] = got64[i]
		raw64[i] = k64
	}

	radix_sort_entries_u32_into(mut got32, mut scr32)!
	merge_sort_oracle_u32(mut exp32, mut scr32)
	radix_sort_u32_into(mut raw32, mut raw_scr32)!

	radix_sort_entries_u64_into(mut got64, mut scr64)!
	merge_sort_oracle_u64(mut exp64, mut scr64)
	radix_sort_u64_into(mut raw64, mut raw_scr64)!

	for i in 0 .. n {
		assert got32[i].key == exp32[i].key
		assert got32[i].index == exp32[i].index
		assert raw32[i] == exp32[i].key
		assert got64[i].key == exp64[i].key
		assert got64[i].index == exp64[i].index
		assert raw64[i] == exp64[i].key
	}
}

fn test_law_radix_sort_differential_merge_oracle() ! {
	sizes := [0, 1, 2, 15, 64, 96, 97, 128, 257, 1024]
	defer {
		unsafe { sizes.free() }
	}
	for s_idx, n in sizes {
		for pat in 0 .. 5 {
			check_radix_sort_case(n, pat, u64(0x90001 + s_idx * 97 + pat * 13))!
		}
	}
}

fn check_radix_mask_u32(mask int) ! {
	n := 110
	mut got := []RadixEntryU32{len: n}
	mut exp := []RadixEntryU32{len: n}
	mut scr := []RadixEntryU32{len: n}
	defer {
		unsafe {
			got.free()
			exp.free()
			scr.free()
		}
	}
	for i in 0 .. n {
		mut k := u32(0)
		for p in 0 .. 4 {
			b := if (mask & (1 << p)) != 0 {
				u32(((n - 1 - i) + p * 3) % 11)
			} else {
				u32(0x5a + p)
			}
			k |= b << u32(p * 8)
		}
		got[i] = RadixEntryU32{
			key:   k
			index: i
		}
		exp[i] = got[i]
	}
	radix_sort_entries_u32_into(mut got, mut scr)!
	merge_sort_oracle_u32(mut exp, mut scr)
	for i in 0 .. n {
		assert got[i].key == exp[i].key
		assert got[i].index == exp[i].index
	}
}

fn check_radix_mask_u64(mask int) ! {
	n := 110
	mut got := []RadixEntryU64{len: n}
	mut exp := []RadixEntryU64{len: n}
	mut scr := []RadixEntryU64{len: n}
	defer {
		unsafe {
			got.free()
			exp.free()
			scr.free()
		}
	}
	for i in 0 .. n {
		mut k := u64(0)
		for p in 0 .. 8 {
			b := if (mask & (1 << p)) != 0 {
				u64(((n - 1 - i) + p * 5) % 13)
			} else {
				u64(0xa0 + p)
			}
			k |= b << u64(p * 8)
		}
		got[i] = RadixEntryU64{
			key:   k
			index: i
		}
		exp[i] = got[i]
	}
	radix_sort_entries_u64_into(mut got, mut scr)!
	merge_sort_oracle_u64(mut exp, mut scr)
	for i in 0 .. n {
		assert got[i].key == exp[i].key
		assert got[i].index == exp[i].index
	}
}

fn test_law_radix_sort_all_digit_skip_masks() ! {
	// Exercise all 16 u32 active-byte masks (0..4 executed passes) and
	// all 256 u64 active-byte masks (0..8 executed passes) above cutoff.
	for m in 0 .. 16 {
		check_radix_mask_u32(m)!
	}
	for m in 0 .. 256 {
		check_radix_mask_u64(m)!
	}
}
