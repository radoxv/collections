module slots

import base.errors
import memory

fn test_handle_basics() {
	zero := Handle{}
	assert !zero.is_valid()
	assert zero.store_id() == 0
	assert zero.index() == 0
	assert zero.generation() == 0
	assert zero.equals(Handle{})

	h1 := Handle{
		store_id:   10
		index:      2
		generation: 3
	}
	h2 := Handle{
		store_id:   10
		index:      2
		generation: 3
	}
	h3 := Handle{
		store_id:   10
		index:      2
		generation: 4
	}
	assert h1.is_valid()
	assert h1.store_id() == 10
	assert h1.index() == 2
	assert h1.generation() == 3
	assert h1.equals(h2)
	assert !h1.equals(h3)
	assert !h1.equals(zero)
}

fn test_slot_map_invalid_config_and_zero_value() {
	if mut sm := new_slot_map[int](SlotMapConfig{
		capacity:       0
		max_generation: 4
		wrap_policy:    .retire_slot
	}) {
		sm.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		assert errors.category_of(err) == .invalid_input
		errors.destroy_error(err)
	}

	if mut sm := new_slot_map[int](SlotMapConfig{
		capacity:       4
		max_generation: 0
		wrap_policy:    .retire_slot
	}) {
		sm.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	if mut sm := new_slot_map[int](SlotMapConfig{
		capacity:       4
		max_generation: 4
		wrap_policy:    .unset
	}) {
		sm.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut z := SlotMap[int]{}
	assert z.len() == 0
	assert z.cap() == 0
	assert z.free_count() == 0
	assert z.retired_count() == 0
	assert z.store_id() == 0
	assert z.is_empty()
	assert !z.contains(Handle{})
	assert z.get(Handle{}) == none
	z.clear()
	z.destroy()
	z.destroy()

	if _ := z.insert(1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z.get_checked(Handle{}) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z.validate(Handle{}) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z.replace(Handle{}, 2) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z.remove(Handle{}) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
}

fn test_slot_map_crud_iter_and_errors() ! {
	mut sm := new_slot_map[int](SlotMapConfig{
		capacity:       3
		max_generation: 8
		wrap_policy:    .retire_slot
		zero_on_remove: true
	})!
	defer {
		sm.destroy()
	}
	assert sm.len() == 0
	assert sm.cap() == 3
	assert sm.free_count() == 3
	assert sm.retired_count() == 0
	assert sm.store_id() > 0
	assert sm.is_empty()

	h0 := sm.insert(10)!
	h1 := sm.insert(20)!
	h2 := sm.insert(30)!
	assert sm.len() == 3
	assert sm.free_count() == 0
	assert sm.len() + sm.free_count() + sm.retired_count() == sm.cap()

	if _ := sm.insert(40) {
		assert false
	} else {
		assert errors.code_of(err) == err_exhausted
		assert errors.category_of(err) == .limit_exceeded
		errors.destroy_error(err)
	}

	assert sm.get(h1) or { -1 } == 20
	assert sm.get_checked(h1)! == 20
	sm.validate(h1)!
	assert sm.contains(h1)

	sm.replace(h1, 25)!
	assert sm.get_checked(h1)! == 25

	// Iterate live entries
	mut sum := 0
	mut count := 0
	mut it := sm.iter()
	for entry in it {
		sum += entry.value
		count++
		assert sm.contains(entry.handle)
	}
	assert count == 3
	assert sum == 65

	// Invalid zero-value handle & OOB index
	if _ := sm.get_checked(Handle{}) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_handle
		errors.destroy_error(err)
	}
	oob_h := Handle{
		store_id:   sm.store_id()
		index:      99
		generation: 1
	}
	if _ := sm.validate(oob_h) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_handle
		errors.destroy_error(err)
	}

	// Remove h1 -> stale handle rejection
	removed := sm.remove(h1)!
	assert removed == 25
	assert !sm.contains(h1)
	assert sm.get(h1) == none
	assert sm.len() == 2
	assert sm.free_count() == 1
	if _ := sm.get_checked(h1) {
		assert false
	} else {
		assert errors.code_of(err) == err_stale_handle
		assert errors.category_of(err) == .conflict
		errors.destroy_error(err)
	}
	if _ := sm.replace(h1, 99) {
		assert false
	} else {
		assert errors.code_of(err) == err_stale_handle
		errors.destroy_error(err)
	}

	// Cross-store rejection (even when other store has smaller capacity)
	mut other := new_slot_map[int](SlotMapConfig{
		capacity:       1
		max_generation: 4
		wrap_policy:    .retire_slot
	})!
	defer {
		other.destroy()
	}
	assert !other.contains(h2)
	if _ := other.get_checked(h2) {
		assert false
	} else {
		assert errors.code_of(err) == err_store_mismatch
		assert errors.category_of(err) == .conflict
		errors.destroy_error(err)
	}
	if _ := other.replace(h0, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_store_mismatch
		errors.destroy_error(err)
	}

	// Clear invalidates remaining handles
	sm.clear()
	assert sm.is_empty()
	assert !sm.contains(h0)
	assert !sm.contains(h2)
}

fn test_slot_map_retire_and_wrap_policies() ! {
	// .retire_slot at max_generation = 1
	mut r1 := new_slot_map[int](SlotMapConfig{
		capacity:       1
		max_generation: 1
		wrap_policy:    .retire_slot
	})!
	defer {
		r1.destroy()
	}
	h_r1 := r1.insert(11)!
	assert h_r1.generation() == 1
	assert r1.remove(h_r1)! == 11
	assert r1.retired_count() == 1
	assert r1.free_count() == 0
	assert r1.len() == 0
	if _ := r1.insert(12) {
		assert false
	} else {
		assert errors.code_of(err) == err_exhausted
		errors.destroy_error(err)
	}

	// .retire_slot at max_generation = 2
	mut r2 := new_slot_map[int](SlotMapConfig{
		capacity:       1
		max_generation: 2
		wrap_policy:    .retire_slot
	})!
	defer {
		r2.destroy()
	}
	h_r2a := r2.insert(1)!
	assert h_r2a.generation() == 1
	_ = r2.remove(h_r2a)!
	assert r2.retired_count() == 0
	assert r2.free_count() == 1
	h_r2b := r2.insert(2)!
	assert h_r2b.generation() == 2
	_ = r2.remove(h_r2b)!
	assert r2.retired_count() == 1
	assert r2.free_count() == 0
	if _ := r2.insert(3) {
		assert false
	} else {
		assert errors.code_of(err) == err_exhausted
		errors.destroy_error(err)
	}

	// .wrap_nonzero at max_generation = 1
	mut w1 := new_slot_map[int](SlotMapConfig{
		capacity:       1
		max_generation: 1
		wrap_policy:    .wrap_nonzero
	})!
	defer {
		w1.destroy()
	}
	h_w1a := w1.insert(10)!
	assert h_w1a.generation() == 1
	_ = w1.remove(h_w1a)!
	assert w1.retired_count() == 0
	assert w1.free_count() == 1
	h_w1b := w1.insert(20)!
	assert h_w1b.is_valid()
	assert h_w1b.generation() == 1

	// .wrap_nonzero at max_generation = 2
	mut w2 := new_slot_map[int](SlotMapConfig{
		capacity:       1
		max_generation: 2
		wrap_policy:    .wrap_nonzero
	})!
	defer {
		w2.destroy()
	}
	h_w2a := w2.insert(100)!
	assert h_w2a.generation() == 1
	_ = w2.remove(h_w2a)!
	h_w2b := w2.insert(200)!
	assert h_w2b.generation() == 2
	_ = w2.remove(h_w2b)!
	h_w2c := w2.insert(300)!
	assert h_w2c.is_valid()
	assert h_w2c.generation() == 1
	assert w2.retired_count() == 0
}

fn test_slot_map_zero_on_remove_observability() ! {
	mut z_true := new_slot_map[u64](SlotMapConfig{
		capacity:       2
		max_generation: 4
		wrap_policy:    .retire_slot
		zero_on_remove: true
	})!
	defer {
		z_true.destroy()
	}
	h_t := z_true.insert(0xdeadbeefcafebabe)!
	idx_t := int(h_t.index())
	assert z_true.remove(h_t)! == 0xdeadbeefcafebabe
	assert z_true.values.at(idx_t)! == 0

	mut z_false := new_slot_map[u64](SlotMapConfig{
		capacity:       2
		max_generation: 4
		wrap_policy:    .retire_slot
		zero_on_remove: false
	})!
	defer {
		z_false.destroy()
	}
	h_f := z_false.insert(0xdeadbeefcafebabe)!
	idx_f := int(h_f.index())
	assert z_false.remove(h_f)! == 0xdeadbeefcafebabe
	assert z_false.values.at(idx_f)! == 0xdeadbeefcafebabe
}

fn assert_sparse_ids_and_vals(ss &SparseSet[int], id0 u32, id1 u32, v0 int, v1 int) ! {
	ids := ss.dense_ids()!
	vals := ss.dense_values()!
	assert ids.len() == 2
	assert vals.len() == 2
	assert ids.at(0)! == id0
	assert ids.at(1)! == id1
	assert vals.at(0)! == v0
	assert vals.at(1)! == v1
}

fn test_sparse_set_zero_value_and_invalid_config() {
	if mut bad := new_sparse_set[int](SparseSetConfig{
		universe: 4
		capacity: 5
	}) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut z := SparseSet[int]{}
	assert z.is_empty()
	assert z.len() == 0
	assert z.cap() == 0
	assert z.universe() == 0
	assert !z.contains(0)
	assert z.get(0) == none
	z.clear()
	z.destroy()
	if _ := z.insert(0, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
}

fn test_sparse_set_bijection_and_errors() ! {
	mut ss := new_sparse_set[int](SparseSetConfig{
		universe: 16
		capacity: 3
	})!
	defer {
		ss.destroy()
	}
	ss.insert(3, 30)!
	ss.insert(11, 110)!
	ss.insert(7, 70)!
	assert ss.len() == 3
	assert ss.contains(3)
	assert ss.get(11) or { -1 } == 110

	// Duplicate & exhausted & OOB
	if _ := ss.insert(3, 999) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_id
		errors.destroy_error(err)
	}
	if _ := ss.insert(5, 50) {
		assert false
	} else {
		assert errors.code_of(err) == err_exhausted
		errors.destroy_error(err)
	}
	if _ := ss.insert(16, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	// Upsert existing via set
	ss.set(11, 111)!
	assert ss.get(11) or { -1 } == 111

	// Swap-remove first (3) -> 7 moves to index 0
	assert ss.remove(3)! == 30
	assert !ss.contains(3)
	assert ss.len() == 2
	assert_sparse_ids_and_vals(&ss, u32(7), u32(11), 70, 111)!

	// Remove absent
	if _ := ss.remove(3) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_found
		errors.destroy_error(err)
	}

	// Remove last
	assert ss.remove(11)! == 111
	assert ss.len() == 1
	assert ss.remove(7)! == 70
	assert ss.is_empty()

	ss.set(2, 22)!
	assert ss.len() == 1
	ss.clear()
	assert ss.is_empty()
	assert !ss.contains(2)
}

fn test_dense_store_swap_remove_and_views() ! {
	mut z := DenseStore[int]{}
	assert z.len() == 0
	assert z.cap() == 0
	assert z.free_count() == 0
	assert z.retired_count() == 0
	assert z.store_id() == 0
	assert !z.contains(Handle{})
	assert z.get(Handle{}) == none
	z.clear()
	z.destroy()

	mut ds := new_dense_store[int](SlotMapConfig{
		capacity:       4
		max_generation: 4
		wrap_policy:    .retire_slot
		zero_on_remove: true
	})!
	defer {
		ds.destroy()
	}
	h0 := ds.insert(100)!
	h1 := ds.insert(200)!
	h2 := ds.insert(300)!
	assert ds.len() == 3
	assert ds.handle_at(0)!.equals(h0)
	assert ds.handle_at(1)!.equals(h1)
	assert ds.handle_at(2)!.equals(h2)

	// Swap-remove first (index 0): h2 moves to index 0
	rh0, rv0 := ds.swap_remove_at(0)!
	assert rh0.equals(h0)
	assert rv0 == 100
	assert !ds.contains(h0)
	assert ds.get_checked(h2)! == 300
	assert ds.get_checked(h1)! == 200
	assert ds.handle_at(0)!.equals(h2)
	assert ds.handle_at(1)!.equals(h1)
	assert ds.len() == 2

	// Replace moved handle
	ds.replace(h2, 333)!
	assert ds.get_checked(h2)! == 333

	// Swap-remove last (index 1, h1)
	rh1, rv1 := ds.swap_remove_at(1)!
	assert rh1.equals(h1)
	assert rv1 == 200
	assert !ds.contains(h1)
	assert ds.len() == 1

	// Swap-remove only remaining element (index 0, h2)
	rh2, rv2 := ds.swap_remove_at(0)!
	assert rh2.equals(h2)
	assert rv2 == 333
	assert !ds.contains(h2)
	assert ds.len() == 0
	assert ds.len() + ds.free_count() + ds.retired_count() == ds.cap()

	if _, _ := ds.swap_remove_at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	dv := ds.dense_view()!
	assert dv.is_valid()
	assert dv.len() == 0
}

fn spawn_store_id_worker(out_ptr &u64, offset int, pairs int) {
	mut p := unsafe { out_ptr }
	for i in 0 .. pairs {
		if mut sm := new_slot_map[int](SlotMapConfig{
			capacity:       2
			max_generation: 2
			wrap_policy:    .retire_slot
		}) {
			if mut ds := new_dense_store[int](SlotMapConfig{
				capacity:       2
				max_generation: 2
				wrap_policy:    .retire_slot
			}) {
				unsafe {
					p[offset + i * 2] = sm.store_id()
					p[offset + i * 2 + 1] = ds.store_id()
				}
				ds.destroy()
				sm.destroy()
			} else {
				errors.destroy_error(err)
				sm.destroy()
				return
			}
		} else {
			errors.destroy_error(err)
			return
		}
	}
}

fn test_concurrent_store_id_uniqueness() ! {
	threads := 4
	pairs := 32
	total := threads * pairs * 2
	mut buf := memory.buffer[u64](total)!
	defer {
		buf.destroy()
	}
	v := buf.as_view()!
	addr := v.address()!
	ptr := unsafe { &u64(voidptr(addr)) }

	mut handles := []thread{cap: threads}
	defer {
		unsafe { handles.free() }
	}
	for t in 0 .. threads {
		handles << spawn spawn_store_id_worker(ptr, t * pairs * 2, pairs)
	}
	for h in handles {
		h.wait()
	}

	for i in 0 .. total {
		id_i := buf.at(i)!
		assert id_i > 0
		for j in (i + 1) .. total {
			id_j := buf.at(j)!
			assert id_i != id_j
		}
	}
}

fn test_u32_capacity_and_universe_overflow_rejected() {
	$if x64 {
		// 0-based u32 indices represent [0, max_u32] (2^32 slots/IDs); max_u32 + 2 overflows u32.
		over_u32 := int(u64(max_u32) + 2)
		if mut sm := new_slot_map[int](SlotMapConfig{
			capacity:       over_u32
			max_generation: 4
			wrap_policy:    .retire_slot
		}) {
			sm.destroy()
			assert false
		} else {
			assert errors.code_of(err) == err_overflow
			errors.destroy_error(err)
		}
		if mut ds := new_dense_store[int](SlotMapConfig{
			capacity:       over_u32
			max_generation: 4
			wrap_policy:    .retire_slot
		}) {
			ds.destroy()
			assert false
		} else {
			assert errors.code_of(err) == err_overflow
			errors.destroy_error(err)
		}
		if mut ss := new_sparse_set[int](SparseSetConfig{
			universe: over_u32
			capacity: 1
		}) {
			ss.destroy()
			assert false
		} else {
			assert errors.code_of(err) == err_overflow
			errors.destroy_error(err)
		}
	}
}
