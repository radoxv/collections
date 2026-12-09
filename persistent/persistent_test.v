module persistent

import base.errors
import collections.hash

fn make_test_seed() hash.HashSeed {
	return hash.HashSeed{
		k0: u64(0x1122334455667788)
		k1: u64(0x99aabbccddeeff00)
	}
}

fn identity_u64_hash(_ hash.HashBuilder, k u64) u64 {
	return k
}

fn const_u64_hash(_ hash.HashBuilder, _ u64) u64 {
	return u64(0xdeadbeefcafebabe)
}

fn collision_and_shared_prefix_hash(_ hash.HashBuilder, k u64) u64 {
	if k == 4 {
		return u64(32)
	}
	return u64(0)
}

fn test_persistent_map_basic_and_immutability() ! {
	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 64
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		m0.destroy()
	}
	assert m0.is_empty()
	assert m0.len() == 0

	mut m1 := m0.with(1, 10)!
	defer {
		m1.destroy()
	}
	mut m2 := m1.with(2, 20)!
	defer {
		m2.destroy()
	}
	mut m3 := m2.with(3, 30)!
	defer {
		m3.destroy()
	}
	mut m4 := m3.with(2, 200)!
	defer {
		m4.destroy()
	}
	mut m5 := m4.without(1)!
	defer {
		m5.destroy()
	}

	assert m0.len() == 0
	assert m1.len() == 1
	assert (m1.get(1) or { -1 }) == 10
	assert !m1.contains(2)

	assert m2.len() == 2
	assert (m2.get(2) or { -1 }) == 20
	assert !m2.contains(3)

	assert m3.len() == 3
	assert (m3.get(2) or { -1 }) == 20
	assert (m3.get(3) or { -1 }) == 30

	assert m4.len() == 3
	assert (m4.get(2) or { -1 }) == 200

	assert m5.len() == 2
	assert !m5.contains(1)
	assert (m5.get(2) or { -1 }) == 200
	assert (m5.get(3) or { -1 }) == 30
}

fn test_persistent_map_reverse_order_destroy() ! {
	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 64
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	mut m1 := m0.with(1, 10)!
	mut m2 := m1.with(2, 20)!
	mut m3 := m2.with(3, 30)!
	mut m4 := m3.with(4, 40)!

	// Destroy parents BEFORE children.
	m0.destroy()
	m0.destroy() // idempotent
	m1.destroy()
	m2.destroy()
	m3.destroy()

	assert m4.len() == 4
	assert (m4.get(1) or { -1 }) == 10
	assert (m4.get(2) or { -1 }) == 20
	assert (m4.get(3) or { -1 }) == 30
	assert (m4.get(4) or { -1 }) == 40
	m4.destroy()
}

fn test_persistent_map_high_bit_depth_13_and_collisions() ! {
	// Keys differing only in high bits [60..63] force full 13-level HAMT descent.
	k_low := u64(0x0000_0000_0000_0001)
	k_hi1 := u64(0x1000_0000_0000_0001)
	k_hi2 := u64(0xf000_0000_0000_0001)

	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 32
		seed:        make_test_seed()
	}, identity_u64_hash, hash.eq_u64)!
	defer {
		m0.destroy()
	}
	mut m1 := m0.with(k_low, 100)!
	defer {
		m1.destroy()
	}
	mut m2 := m1.with(k_hi1, 200)!
	defer {
		m2.destroy()
	}
	mut m3 := m2.with(k_hi2, 300)!
	defer {
		m3.destroy()
	}
	assert m3.len() == 3
	assert (m3.get(k_low) or { -1 }) == 100
	assert (m3.get(k_hi1) or { -1 }) == 200
	assert (m3.get(k_hi2) or { -1 }) == 300

	mut m4 := m3.without(k_hi1)!
	defer {
		m4.destroy()
	}
	assert m4.len() == 2
	assert !m4.contains(k_hi1)
	assert (m4.get(k_low) or { -1 }) == 100
	assert (m4.get(k_hi2) or { -1 }) == 300
	assert (m3.get(k_hi1) or { -1 }) == 200

	// Forced exact 64-bit hash collisions -> collision leaf.
	mut c0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 16
		seed:        make_test_seed()
	}, const_u64_hash, hash.eq_u64)!
	defer {
		c0.destroy()
	}
	mut c1 := c0.with(10, 1)!
	defer {
		c1.destroy()
	}
	mut c2 := c1.with(20, 2)!
	defer {
		c2.destroy()
	}
	mut c3 := c2.with(30, 3)!
	defer {
		c3.destroy()
	}
	mut c4 := c3.with(20, 22)!
	defer {
		c4.destroy()
	}
	mut c5 := c4.without(10)!
	defer {
		c5.destroy()
	}
	mut c6 := c5.without(30)!
	defer {
		c6.destroy()
	}

	assert c3.len() == 3
	assert (c3.get(20) or { -1 }) == 2
	assert c4.len() == 3
	assert (c4.get(20) or { -1 }) == 22
	assert c5.len() == 2
	assert !c5.contains(10)
	assert (c5.get(30) or { -1 }) == 3
	assert c6.len() == 1
	assert (c6.get(20) or { -1 }) == 22
}

fn test_persistent_map_errors_and_max_entries() ! {
	if _ := new_map[u64, int](PersistentMapConfig{
		max_entries: 0
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)
	{
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut zero_m := PersistentMap[u64, int]{}
	if _ := zero_m.with(1, 2) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zero_m.destroy()

	mut m := new_map[u64, int](PersistentMapConfig{
		max_entries: 2
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		m.destroy()
	}
	mut m1 := m.with(1, 10)!
	defer {
		m1.destroy()
	}
	mut m2 := m1.with(2, 20)!
	defer {
		m2.destroy()
	}
	// Overwriting an existing key at max_entries must succeed.
	mut m2_upd := m2.with(2, 25)!
	defer {
		m2_upd.destroy()
	}
	assert (m2_upd.get(2) or { -1 }) == 25

	// Adding a 3rd distinct key fails with err_limit_exceeded.
	if _ := m2.with(3, 30) {
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}
}

fn test_persistent_vector_multi_level_and_reverse_destroy() ! {
	mut v := new_vector[int](PersistentVectorConfig{
		max_entries: 2048
	})!
	if _ := v.pop() {
		assert false
	} else {
		assert errors.code_of(err) == err_empty
		errors.destroy_error(err)
	}

	// Build > 1050 elements spanning 3 trie levels (32 -> 1024 -> 32768).
	mut snaps := []PersistentVector[int]{cap: 1101}
	snaps << v
	for i in 0 .. 1100 {
		next := snaps[snaps.len - 1].append(i * 3)!
		snaps << next
	}
	defer {
		for i := snaps.len - 1; i >= 0; i-- {
			snaps[i].destroy()
		}
		unsafe {
			snaps.free()
		}
	}

	// Destroy early parents before checking latest snapshot.
	for i in 0 .. 500 {
		snaps[i].destroy()
	}

	latest := unsafe { &snaps[snaps.len - 1] }
	assert latest.len() == 1100
	for i in 0 .. 1100 {
		assert latest.at(i)! == i * 3
	}

	mut updated := latest.with_at(1055, 99999)!
	defer {
		updated.destroy()
	}
	assert updated.at(1055)! == 99999
	assert latest.at(1055)! == 1055 * 3

	mut popped := updated.pop()!
	defer {
		popped.destroy()
	}
	assert popped.len() == 1099

	if _ := popped.at(1099) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}
	if _ := popped.with_at(-1, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}
}

fn test_persistent_set_operations() ! {
	mut s0 := new_set[u64](PersistentMapConfig{
		max_entries: 32
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		s0.destroy()
	}
	mut s1 := s0.with(7)!
	defer {
		s1.destroy()
	}
	mut s2 := s1.with(8)!
	defer {
		s2.destroy()
	}
	mut s3 := s2.with(9)!
	defer {
		s3.destroy()
	}
	mut s4 := s3.without(8)!
	defer {
		s4.destroy()
	}

	assert s3.len() == 3
	assert s3.contains(8)
	assert s4.len() == 2
	assert !s4.contains(8)
	assert s4.contains(7)
	assert s4.contains(9)
}

fn check_tmap_remove(mut tm TransientMap[u64, int], k u64, expected bool) ! {
	got := tm.remove(k)!
	assert got == expected
}

fn check_tvec_pop(mut tv TransientVector[int], expected_val int) ! {
	val, ok := tv.pop()!
	assert ok && val == expected_val
}

fn test_transient_map_and_vector_independent_and_freeze() ! {
	// Two independent transients from the SAME snapshot.
	mut base_m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 128
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		base_m0.destroy()
	}
	mut base_m1 := base_m0.with(1, 100)!
	defer {
		base_m1.destroy()
	}
	mut base_m2 := base_m1.with(2, 200)!
	defer {
		base_m2.destroy()
	}

	mut tm_a := base_m2.as_transient()!
	defer {
		tm_a.destroy()
	}
	mut tm_b := base_m2.as_transient()!
	defer {
		tm_b.destroy()
	}

	tm_a.set(3, 300)!
	tm_a.set(2, 222)!
	assert tm_b.len() == 2
	assert (tm_b.get(2) or { -1 }) == 200
	assert !tm_a.is_frozen()

	tm_b.set(4, 400)!
	check_tmap_remove(mut tm_b, 1, true)!
	check_tmap_remove(mut tm_b, 999, false)!

	mut snap_a := tm_a.freeze()!
	defer {
		snap_a.destroy()
	}
	mut snap_b := tm_b.freeze()!
	defer {
		snap_b.destroy()
	}

	assert tm_a.is_frozen()
	assert tm_b.is_frozen()
	assert (base_m2.get(1) or { -1 }) == 100
	assert (base_m2.get(2) or { -1 }) == 200
	assert !base_m2.contains(3)

	assert (snap_a.get(2) or { -1 }) == 222
	assert (snap_a.get(3) or { -1 }) == 300
	assert !snap_b.contains(1)
	assert (snap_b.get(4) or { -1 }) == 400

	// Post-freeze operations fail with err_frozen.
	if _ := tm_a.set(5, 500) {
		assert false
	} else {
		assert errors.code_of(err) == err_frozen
		errors.destroy_error(err)
	}
	if _ := tm_a.freeze() {
		assert false
	} else {
		assert errors.code_of(err) == err_frozen
		errors.destroy_error(err)
	}

	// Unfrozen transient destroy must leak 0 bytes.
	mut tm_unfrozen := base_m2.as_transient()!
	tm_unfrozen.set(77, 770)!
	tm_unfrozen.destroy()
	tm_unfrozen.destroy()

	// TransientVector across > 1050 elements + two independent transients.
	mut base_v := new_vector[int](PersistentVectorConfig{
		max_entries: 2048
	})!
	defer {
		base_v.destroy()
	}
	mut tv1 := base_v.as_transient()!
	defer {
		tv1.destroy()
	}
	for i in 0 .. 1060 {
		tv1.append(i)!
	}
	tv1.set_at(500, 55555)!
	check_tvec_pop(mut tv1, 1059)!

	mut v_snap := tv1.freeze()!
	defer {
		v_snap.destroy()
	}
	assert tv1.is_frozen()
	assert v_snap.len() == 1059
	assert v_snap.at(500)! == 55555

	if _ := tv1.append(1) {
		assert false
	} else {
		assert errors.code_of(err) == err_frozen
		errors.destroy_error(err)
	}
	if _, _ := tv1.pop() {
		assert false
	} else {
		assert errors.code_of(err) == err_frozen
		errors.destroy_error(err)
	}
	if _ := tv1.freeze() {
		assert false
	} else {
		assert errors.code_of(err) == err_frozen
		errors.destroy_error(err)
	}
}

struct PersistentWorkerArg {
mut:
	tid int
	m   PersistentMap[u64, int]
	v   PersistentVector[int]
	ok  bool
}

fn run_persistent_mt_worker(mut w PersistentWorkerArg) ! {
	base_k := u64(1000 + w.tid * 100)
	mut cur_m := w.m.clone_handle()!
	defer {
		cur_m.destroy()
	}
	mut cur_v := w.v.clone_handle()!
	defer {
		cur_v.destroy()
	}
	for i in 0 .. 40 {
		next_m := cur_m.with(base_k + u64(i), i)!
		cur_m.destroy()
		cur_m = next_m

		next_v := cur_v.append(w.tid * 100 + i)!
		cur_v.destroy()
		cur_v = next_v
	}
	mut all_ok := true
	for i in 0 .. 50 {
		if (cur_m.get(u64(i)) or { -1 }) != i * 2 {
			all_ok = false
		}
		if cur_v.at(i)! != i * 3 {
			all_ok = false
		}
	}
	for i in 0 .. 40 {
		if (cur_m.get(base_k + u64(i)) or { -1 }) != i {
			all_ok = false
		}
	}
	w.ok = all_ok
}

fn persistent_mt_worker(mut w PersistentWorkerArg) {
	defer {
		w.m.destroy()
		w.v.destroy()
	}
	if _ := run_persistent_mt_worker(mut w) {
	} else {
		errors.destroy_error(err)
	}
}

fn test_persistent_concurrent_clone_branch_and_destroy_tsan() ! {
	mut m := new_map[u64, int](PersistentMapConfig{
		max_entries: 512
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	mut v := new_vector[int](PersistentVectorConfig{
		max_entries: 512
	})!

	mut tm := m.as_transient()!
	mut tv := v.as_transient()!
	for i in 0 .. 50 {
		tm.set(u64(i), i * 2)!
		tv.append(i * 3)!
	}
	m.destroy()
	v.destroy()
	mut shared_m := tm.freeze()!
	mut shared_v := tv.freeze()!
	tm.destroy()
	tv.destroy()

	mut w0 := &PersistentWorkerArg{
		tid: 0
		m:   shared_m.clone_handle()!
		v:   shared_v.clone_handle()!
	}
	mut w1 := &PersistentWorkerArg{
		tid: 1
		m:   shared_m.clone_handle()!
		v:   shared_v.clone_handle()!
	}
	mut w2 := &PersistentWorkerArg{
		tid: 2
		m:   shared_m.clone_handle()!
		v:   shared_v.clone_handle()!
	}
	mut w3 := &PersistentWorkerArg{
		tid: 3
		m:   shared_m.clone_handle()!
		v:   shared_v.clone_handle()!
	}
	defer {
		unsafe {
			free(w0)
			free(w1)
			free(w2)
			free(w3)
		}
	}

	// Destroy parent handles BEFORE workers finish!
	shared_m.destroy()
	shared_v.destroy()

	t0 := spawn persistent_mt_worker(mut w0)
	t1 := spawn persistent_mt_worker(mut w1)
	t2 := spawn persistent_mt_worker(mut w2)
	t3 := spawn persistent_mt_worker(mut w3)

	t0.wait()
	t1.wait()
	t2.wait()
	t3.wait()

	assert w0.ok
	assert w1.ok
	assert w2.ok
	assert w3.ok
}

fn test_transient_non_empty_split_lsan() ! {
	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 128
		seed:        make_test_seed()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		m0.destroy()
	}
	mut m1 := m0.with(1, 10)!
	defer {
		m1.destroy()
	}
	mut t := m1.as_transient()!
	defer {
		t.destroy()
	}
	for k in 2 .. 60 {
		t.set(u64(k), k * 10)!
	}
	mut snap := t.freeze()!
	defer {
		snap.destroy()
	}
	assert m1.len() == 1
	assert (m1.get(1) or { -1 }) == 10
	assert snap.len() == 59
	for k in 1 .. 60 {
		assert (snap.get(u64(k)) or { -1 }) == k * 10
	}
}

fn test_transient_collision_update_uaf() ! {
	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 16
		seed:        make_test_seed()
	}, const_u64_hash, hash.eq_u64)!
	mut m1 := m0.with(10, 100)!
	mut m2 := m1.with(20, 200)!
	m0.destroy()
	m1.destroy()

	mut t := m2.as_transient()!
	defer {
		t.destroy()
	}
	// Release original snapshot before updating colliding key in transient
	// so n.ref_count == 1 and n.edit_id != t.edit_id.
	m2.destroy()

	t.set(20, 222)!
	mut snap := t.freeze()!
	defer {
		snap.destroy()
	}
	assert snap.len() == 2
	assert (snap.get(10) or { -1 }) == 100
	assert (snap.get(20) or { -1 }) == 222
}

fn check_collision_hoisting_persistent(m0 &PersistentMap[u64, int]) ! {
	mut m1 := m0.with(1, 11)!
	defer {
		m1.destroy()
	}
	mut m2 := m1.with(2, 22)!
	defer {
		m2.destroy()
	}
	mut m3 := m2.with(3, 33)!
	defer {
		m3.destroy()
	}
	mut m4 := m3.without(3)!
	defer {
		m4.destroy()
	}
	mut m5 := m4.with(4, 44)!
	defer {
		m5.destroy()
	}

	assert m5.len() == 3
	assert m5.contains(1) && m5.contains(2) && m5.contains(4)
	assert !m5.contains(3)
	assert (m5.get(1) or { -1 }) == 11
	assert (m5.get(2) or { -1 }) == 22
	assert (m5.get(4) or { -1 }) == 44
}

fn check_collision_hoisting_transient(mut t TransientMap[u64, int]) ! {
	t.set(1, 11)!
	t.set(2, 22)!
	t.set(3, 33)!
	removed := t.remove(3)!
	assert removed
	t.set(4, 44)!
	mut snap := t.freeze()!
	defer {
		snap.destroy()
	}

	assert snap.len() == 3
	assert snap.contains(1) && snap.contains(2) && snap.contains(4)
	assert !snap.contains(3)
	assert (snap.get(1) or { -1 }) == 11
	assert (snap.get(2) or { -1 }) == 22
	assert (snap.get(4) or { -1 }) == 44
}

fn test_collision_hoisting_and_path_sharing_key() ! {
	mut m0 := new_map[u64, int](PersistentMapConfig{
		max_entries: 16
		seed:        make_test_seed()
	}, collision_and_shared_prefix_hash, hash.eq_u64)!
	defer {
		m0.destroy()
	}
	check_collision_hoisting_persistent(&m0)!
	mut t := m0.as_transient()!
	defer {
		t.destroy()
	}
	check_collision_hoisting_transient(mut t)!
}

fn check_vector_pop_height_boundary(count int) ! {
	mut snaps := []PersistentVector[int]{cap: count + 1}
	snaps << new_vector[int](PersistentVectorConfig{
		max_entries: count + 16
	})!
	for i in 0 .. count {
		next := snaps[snaps.len - 1].append(i)!
		snaps << next
	}
	defer {
		for i := snaps.len - 1; i >= 0; i-- {
			snaps[i].destroy()
		}
		unsafe {
			snaps.free()
		}
	}

	v := unsafe { &snaps[snaps.len - 1] }
	mut v_popped := v.pop()!
	defer {
		v_popped.destroy()
	}
	assert v_popped.len() == count - 1
	for i in 0 .. count - 1 {
		assert v_popped.at(i)! == i
	}

	mut v_next := v_popped.append(999)!
	defer {
		v_next.destroy()
	}
	assert v_next.at(count - 1)! == 999
	assert v.at(count - 1)! == count - 1
}

fn test_persistent_vector_pop_height_boundaries() ! {
	check_vector_pop_height_boundary(33)!
	check_vector_pop_height_boundary(1025)!
}
