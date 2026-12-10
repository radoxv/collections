module persistent

import base.errors
import collections.hash

struct LcgRng {
mut:
	state u64
}

fn (mut r LcgRng) next() u64 {
	r.state = r.state * u64(6364136223846793005) + u64(1442695040888963407)
	return r.state
}

fn (mut r LcgRng) next_int(bound int) int {
	return int((r.next() >> 16) % u64(bound))
}

struct ModelEntry {
mut:
	key u64
	val int
}

fn model_set(mut entries []ModelEntry, key u64, val int) {
	for i in 0 .. entries.len {
		if entries[i].key == key {
			entries[i].val = val
			return
		}
	}
	entries << ModelEntry{
		key: key
		val: val
	}
}

fn model_remove(mut entries []ModelEntry, key u64) {
	for i in 0 .. entries.len {
		if entries[i].key == key {
			entries.delete(i)
			return
		}
	}
}

fn model_clone(src []ModelEntry) []ModelEntry {
	mut out := []ModelEntry{cap: src.len + 1}
	for e in src {
		out << e
	}
	return out
}

fn verify_map_against_model(m &PersistentMap[u64, int], model []ModelEntry) ! {
	assert m.len() == model.len
	for e in model {
		got := m.get(e.key) or { return error('missing key in persistent map') }
		assert got == e.val
	}
}

fn test_law_persistent_map_multi_version_history_and_shuffled_teardown() ! {
	seed := hash.HashSeed{
		k0: u64(0x0102030405060708)
		k1: u64(0x1112131415161718)
	}
	mut rng := LcgRng{
		state: u64(0x20261209)
	}
	mut snaps := []PersistentMap[u64, int]{cap: 32}
	mut models := [][]ModelEntry{cap: 32}
	defer {
		for i in 0 .. snaps.len {
			snaps[i].destroy()
		}
		for i in 0 .. models.len {
			unsafe {
				models[i].free()
			}
		}
		models.clear()
		unsafe {
			snaps.free()
			models.free()
		}
	}

	snaps << new_map[u64, int](PersistentMapConfig{
		max_entries: 128
		seed:        seed
	}, hash.hash_u64_key, hash.eq_u64)!
	models << []ModelEntry{cap: 64}

	for step in 0 .. 28 {
		parent := unsafe { &snaps[step] }
		mut next_model := model_clone(models[step])
		key := u64(rng.next_int(24))
		if rng.next_int(4) == 0 {
			next_snap := parent.without(key)!
			model_remove(mut next_model, key)
			snaps << next_snap
			models << next_model
		} else {
			val := int(rng.next_int(10000))
			next_snap := parent.with(key, val)!
			model_set(mut next_model, key, val)
			snaps << next_snap
			models << next_model
		}
		// Verify ALL prior versions remain bit-for-bit intact.
		for v_idx in 0 .. snaps.len {
			verify_map_against_model(unsafe { &snaps[v_idx] }, models[v_idx])!
		}
	}

	// Destroy versions in shuffled order and verify remaining live versions.
	mut order := []int{cap: snaps.len}
	defer {
		unsafe {
			order.free()
		}
	}
	for i in 0 .. snaps.len {
		order << i
	}
	for i := order.len - 1; i > 0; i-- {
		j := rng.next_int(i + 1)
		tmp := order[i]
		order[i] = order[j]
		order[j] = tmp
	}
	mut destroyed := []bool{len: snaps.len}
	defer {
		unsafe {
			destroyed.free()
		}
	}
	for idx in order {
		snaps[idx].destroy()
		destroyed[idx] = true
		for v_idx in 0 .. snaps.len {
			if !destroyed[v_idx] {
				verify_map_against_model(unsafe { &snaps[v_idx] }, models[v_idx])!
			}
		}
	}
}

fn step_vector_history_law(mut snaps []PersistentVector[int], mut models [][]int, step int, mut rng LcgRng) ! {
	parent := unsafe { &snaps[step] }
	mut next_model := []int{cap: models[step].len + 1}
	mut committed := false
	defer {
		if !committed {
			unsafe { next_model.free() }
		}
	}
	for x in models[step] {
		next_model << x
	}
	op := rng.next_int(5)
	if op == 0 && next_model.len > 0 {
		next_snap := parent.pop()!
		next_model.delete(next_model.len - 1)
		snaps << next_snap
		models << next_model
	} else if op == 1 && next_model.len > 0 {
		idx := rng.next_int(next_model.len)
		val := rng.next_int(10000)
		next_snap := parent.with_at(idx, val)!
		next_model[idx] = val
		snaps << next_snap
		models << next_model
	} else {
		val := rng.next_int(10000)
		next_snap := parent.append(val)!
		next_model << val
		snaps << next_snap
		models << next_model
	}
	committed = true
	for v_idx in 0 .. snaps.len {
		assert snaps[v_idx].len() == models[v_idx].len
		for k in 0 .. models[v_idx].len {
			assert snaps[v_idx].at(k)! == models[v_idx][k]
		}
	}
}

fn test_law_persistent_vector_multi_version_history_and_reverse_teardown() ! {
	mut rng := LcgRng{
		state: u64(0x9876543210abcdef)
	}
	mut snaps := []PersistentVector[int]{cap: 30}
	mut models := [][]int{cap: 30}
	defer {
		for i in 0 .. snaps.len {
			snaps[i].destroy()
		}
		for i in 0 .. models.len {
			unsafe {
				models[i].free()
			}
		}
		models.clear()
		unsafe {
			snaps.free()
			models.free()
		}
	}

	snaps << new_vector[int](PersistentVectorConfig{
		max_entries: 256
	})!
	models << []int{cap: 64}

	for step in 0 .. 25 {
		step_vector_history_law(mut snaps, mut models, step, mut rng)!
	}

	// Reverse-order teardown: destroy oldest first, verify youngest still matches.
	for i in 0 .. snaps.len - 1 {
		snaps[i].destroy()
	}
	last_idx := snaps.len - 1
	assert snaps[last_idx].len() == models[last_idx].len
	for k in 0 .. models[last_idx].len {
		assert snaps[last_idx].at(k)! == models[last_idx][k]
	}
}

struct TeardownLawArg {
mut:
	m  PersistentMap[u64, int]
	v  PersistentVector[int]
	ok bool
}

fn run_teardown_law_worker(mut w TeardownLawArg) ! {
	mut ok := true
	for i in 0 .. 64 {
		if (w.m.get(u64(i)) or { -1 }) != i + 10 {
			ok = false
		}
		val := w.v.at(i)!
		if val != i + 20 {
			ok = false
		}
	}
	w.ok = ok
}

fn teardown_law_worker(mut w TeardownLawArg) {
	defer {
		w.m.destroy()
		w.v.destroy()
	}
	if _ := run_teardown_law_worker(mut w) {
	} else {
		errors.destroy_error(err)
	}
}

fn test_law_concurrent_refcount_teardown_tsan() ! {
	mut m := new_map[u64, int](PersistentMapConfig{
		max_entries: 128
		seed:        hash.HashSeed{
			k0: 7
			k1: 9
		}
	}, hash.hash_u64_key, hash.eq_u64)!
	mut v := new_vector[int](PersistentVectorConfig{
		max_entries: 128
	})!

	mut tm := m.as_transient()!
	mut tv := v.as_transient()!
	for i in 0 .. 64 {
		tm.set(u64(i), i + 10)!
		tv.append(i + 20)!
	}
	m.destroy()
	v.destroy()
	mut snap_m := tm.freeze()!
	mut snap_v := tv.freeze()!
	tm.destroy()
	tv.destroy()

	mut w0 := &TeardownLawArg{
		m: snap_m.clone_handle()!
		v: snap_v.clone_handle()!
	}
	mut w1 := &TeardownLawArg{
		m: snap_m.clone_handle()!
		v: snap_v.clone_handle()!
	}
	mut w2 := &TeardownLawArg{
		m: snap_m.clone_handle()!
		v: snap_v.clone_handle()!
	}
	mut w3 := &TeardownLawArg{
		m: snap_m.clone_handle()!
		v: snap_v.clone_handle()!
	}
	defer {
		unsafe {
			free(w0)
			free(w1)
			free(w2)
			free(w3)
		}
	}

	snap_m.destroy()
	snap_v.destroy()

	t0 := spawn teardown_law_worker(mut w0)
	t1 := spawn teardown_law_worker(mut w1)
	t2 := spawn teardown_law_worker(mut w2)
	t3 := spawn teardown_law_worker(mut w3)
	t0.wait()
	t1.wait()
	t2.wait()
	t3.wait()

	assert w0.ok && w1.ok && w2.ok && w3.ok
}
