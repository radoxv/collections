module slots

import base.errors

struct LawRng {
mut:
	state u64
}

fn (mut r LawRng) next_u64() u64 {
	mut x := r.state
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	r.state = x
	return x
}

fn (mut r LawRng) next_int(bound int) int {
	return int(r.next_u64() % u64(bound))
}

fn verify_slot_map_oracle(sm &SlotMap[int], other &SlotMap[int], live_h []Handle, live_v []int, retired_h []Handle, policy WrapPolicy, mut prev_retired &int) ! {
	assert sm.len() == live_h.len
	assert sm.len() + sm.free_count() + sm.retired_count() == sm.cap()
	if policy == .retire_slot {
		assert sm.retired_count() >= *prev_retired
		unsafe {
			*prev_retired = sm.retired_count()
		}
	} else {
		assert sm.retired_count() == 0
	}
	for i, h in live_h {
		assert sm.get_checked(h)! == live_v[i]
		if _ := other.get_checked(h) {
			assert false
		} else {
			assert errors.code_of(err) == err_store_mismatch
			errors.destroy_error(err)
		}
	}
	if policy == .retire_slot {
		for rh in retired_h {
			if _ := sm.get_checked(rh) {
				assert false
			} else {
				assert errors.code_of(err) == err_stale_handle
				errors.destroy_error(err)
			}
		}
	}
}

fn step_slot_map_law(mut sm SlotMap[int], mut live_h []Handle, mut live_v []int, mut retired_h []Handle, policy WrapPolicy, step int, mut rng LawRng) ! {
	op := rng.next_int(10)
	if op < 4 {
		val := int(rng.next_u64() & 0xffff)
		if sm.free_count() > 0 {
			h := sm.insert(val)!
			assert h.is_valid()
			assert h.generation() >= 1
			live_h << h
			live_v << val
		} else {
			if _ := sm.insert(val) {
				assert false
			} else {
				assert errors.code_of(err) == err_exhausted
				errors.destroy_error(err)
			}
		}
	} else if op < 6 && live_h.len > 0 {
		idx := rng.next_int(live_h.len)
		new_val := int(rng.next_u64() & 0xffff)
		sm.replace(live_h[idx], new_val)!
		live_v[idx] = new_val
	} else if op < 9 && live_h.len > 0 {
		idx := rng.next_int(live_h.len)
		h := live_h[idx]
		expected_v := live_v[idx]
		got := sm.remove(h)!
		assert got == expected_v
		last := live_h.len - 1
		if idx < last {
			live_h[idx] = live_h[last]
			live_v[idx] = live_v[last]
		}
		live_h.delete_last()
		live_v.delete_last()
		if policy == .retire_slot && retired_h.len < 128 {
			retired_h << h
		}
	} else if step % 30 == 29 {
		for h in live_h {
			if policy == .retire_slot && retired_h.len < 128 {
				retired_h << h
			}
		}
		sm.clear()
		live_h.clear()
		live_v.clear()
	}
}

fn run_slot_map_law_case(policy WrapPolicy, mg u32, mut rng LawRng) ! {
	cap_val := 5
	mut sm := new_slot_map[int](SlotMapConfig{
		capacity:       cap_val
		max_generation: mg
		wrap_policy:    policy
		zero_on_remove: true
	})!
	defer {
		sm.destroy()
	}
	mut other := new_slot_map[int](SlotMapConfig{
		capacity:       2
		max_generation: mg
		wrap_policy:    policy
	})!
	defer {
		other.destroy()
	}
	mut live_h := []Handle{cap: cap_val}
	mut live_v := []int{cap: cap_val}
	mut retired_h := []Handle{cap: 128}
	defer {
		unsafe {
			live_h.free()
			live_v.free()
			retired_h.free()
		}
	}
	mut prev_retired := 0

	for step in 0 .. 120 {
		step_slot_map_law(mut sm, mut live_h, mut live_v, mut retired_h, policy, step, mut
			rng)!
		verify_slot_map_oracle(&sm, &other, live_h, live_v, retired_h, policy, mut &prev_retired)!
	}
}

fn test_law_slot_map_generational_isolation_and_policies() ! {
	seed := u64(0x5107_0001_2026_1209)
	mut rng := LawRng{
		state: seed
	}
	max_gens := [u32(1), 2, 3, max_u32]!
	policies := [WrapPolicy.retire_slot, .wrap_nonzero]!

	for policy in policies {
		for mg in max_gens {
			run_slot_map_law_case(policy, mg, mut rng)!
		}
	}
}

fn verify_sparse_set_oracle(ss &SparseSet[int], univ int, model_len int, present []bool, model_val []int) ! {
	assert ss.len() == model_len
	d_ids := ss.dense_ids()!
	d_vals := ss.dense_values()!
	assert d_ids.len() == model_len
	assert d_vals.len() == model_len
	for i in 0 .. model_len {
		did := d_ids.at(i)!
		assert int(did) < univ
		assert present[did]
		assert ss.sparse.at(int(did))! == u32(i)
		assert d_vals.at(i)! == model_val[did]
	}
	for u in 0 .. univ {
		uid := u32(u)
		assert ss.contains(uid) == present[u]
		if present[u] {
			assert ss.get(uid) or { -1 } == model_val[u]
		} else {
			assert ss.get(uid) == none
		}
	}
}

fn run_sparse_set_law_case(univ int, cap_val int, mut rng LawRng) ! {
	mut ss := new_sparse_set[int](SparseSetConfig{
		universe: univ
		capacity: cap_val
	})!
	defer {
		ss.destroy()
	}
	mut present := []bool{len: univ, init: false}
	mut model_val := []int{len: univ, init: 0}
	defer {
		unsafe {
			present.free()
			model_val.free()
		}
	}
	mut model_len := 0

	for step in 0 .. 150 {
		id := u32(rng.next_int(univ))
		val := int(rng.next_u64() & 0xffff)
		op := rng.next_int(10)

		if op < 4 {
			if present[id] {
				if _ := ss.insert(id, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_duplicate_id
					errors.destroy_error(err)
				}
			} else if model_len >= cap_val {
				if _ := ss.insert(id, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_exhausted
					errors.destroy_error(err)
				}
			} else {
				ss.insert(id, val)!
				present[id] = true
				model_val[id] = val
				model_len++
			}
		} else if op < 6 {
			if present[id] || model_len < cap_val {
				ss.set(id, val)!
				if !present[id] {
					present[id] = true
					model_len++
				}
				model_val[id] = val
			} else {
				if _ := ss.set(id, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_exhausted
					errors.destroy_error(err)
				}
			}
		} else if op < 9 {
			if present[id] {
				got := ss.remove(id)!
				assert got == model_val[id]
				present[id] = false
				model_len--
			} else {
				if _ := ss.remove(id) {
					assert false
				} else {
					assert errors.code_of(err) == err_not_found
					errors.destroy_error(err)
				}
			}
		} else if step % 40 == 39 {
			ss.clear()
			for u in 0 .. univ {
				present[u] = false
			}
			model_len = 0
		}

		verify_sparse_set_oracle(&ss, univ, model_len, present, model_val)!
	}
}

fn test_law_sparse_set_bijection_model() ! {
	seed := u64(0x59a2_5e70_2026_1209)
	mut rng := LawRng{
		state: seed
	}
	universes := [1, 4, 64]!
	for univ in universes {
		cap_val := if univ == 1 {
			1
		} else if univ == 4 {
			3
		} else {
			32
		}
		run_sparse_set_law_case(univ, cap_val, mut rng)!
	}
}

fn verify_dense_store_oracle(ds &DenseStore[int], live_h []Handle, live_v []int, stale_h []Handle, policy WrapPolicy) ! {
	assert ds.len() == live_h.len
	assert ds.len() + ds.free_count() + ds.retired_count() == ds.cap()
	dv := ds.dense_view()!
	assert dv.len() == ds.len()
	for i in 0 .. ds.len() {
		h := ds.handle_at(i)!
		assert ds.get_checked(h)! == dv.at(i)!
	}
	for i, lh in live_h {
		assert ds.get_checked(lh)! == live_v[i]
	}
	if policy == .retire_slot {
		for sh in stale_h {
			if _ := ds.get_checked(sh) {
				assert false
			} else {
				assert errors.code_of(err) == err_stale_handle
				errors.destroy_error(err)
			}
		}
	}
}

fn step_dense_store_law(mut ds DenseStore[int], mut live_h []Handle, mut live_v []int, mut stale_h []Handle, policy WrapPolicy, step int, mut rng LawRng) ! {
	op := rng.next_int(10)
	if op < 4 {
		val := int(rng.next_u64() & 0xffff)
		if ds.free_count() > 0 {
			h := ds.insert(val)!
			live_h << h
			live_v << val
		} else {
			if _ := ds.insert(val) {
				assert false
			} else {
				assert errors.code_of(err) == err_exhausted
				errors.destroy_error(err)
			}
		}
	} else if op < 6 && live_h.len > 0 {
		didx := rng.next_int(live_h.len)
		new_val := int(rng.next_u64() & 0xffff)
		h := ds.handle_at(didx)!
		ds.replace(h, new_val)!
		for i, lh in live_h {
			if lh.equals(h) {
				live_v[i] = new_val
			}
		}
	} else if op < 9 && ds.len() > 0 {
		didx := rng.next_int(ds.len())
		rh, rv := ds.swap_remove_at(didx)!
		mut found_idx := -1
		for i, lh in live_h {
			if lh.equals(rh) {
				found_idx = i
				break
			}
		}
		assert found_idx >= 0
		assert live_v[found_idx] == rv
		last := live_h.len - 1
		if found_idx < last {
			live_h[found_idx] = live_h[last]
			live_v[found_idx] = live_v[last]
		}
		live_h.delete_last()
		live_v.delete_last()
		if policy == .retire_slot && stale_h.len < 128 {
			stale_h << rh
		}
	} else if step % 35 == 34 {
		for lh in live_h {
			if policy == .retire_slot && stale_h.len < 128 {
				stale_h << lh
			}
		}
		ds.clear()
		live_h.clear()
		live_v.clear()
	}
}

fn run_dense_store_law_case(policy WrapPolicy, mut rng LawRng) ! {
	cap_val := 8
	mut ds := new_dense_store[int](SlotMapConfig{
		capacity:       cap_val
		max_generation: 2
		wrap_policy:    policy
		zero_on_remove: true
	})!
	defer {
		ds.destroy()
	}
	mut live_h := []Handle{cap: cap_val}
	mut live_v := []int{cap: cap_val}
	mut stale_h := []Handle{cap: 128}
	defer {
		unsafe {
			live_h.free()
			live_v.free()
			stale_h.free()
		}
	}

	for step in 0 .. 120 {
		step_dense_store_law(mut ds, mut live_h, mut live_v, mut stale_h, policy, step, mut
			rng)!
		verify_dense_store_oracle(&ds, live_h, live_v, stale_h, policy)!
	}
}

fn test_law_dense_store_bijection_and_wrap_policies() ! {
	seed := u64(0xde45_e570_2026_1209)
	mut rng := LawRng{
		state: seed
	}
	policies := [WrapPolicy.retire_slot, .wrap_nonzero]!
	for policy in policies {
		run_dense_store_law_case(policy, mut rng)!
	}
}
