module hash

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

struct OracleEntry {
	key u64
mut:
	val int
}

fn oracle_find(entries []OracleEntry, key u64) int {
	for i, e in entries {
		if e.key == key {
			return i
		}
	}
	return -1
}

fn test_hash_map_model_refinement_law() ! {
	mut rng := LawRng{
		state: 0x9e3779b97f4a7c15
	}
	mut hm := new_hash_map[u64, int](HashMapConfig{
		initial_cap:  4
		max_cap:      32
		max_load_num: 3
		max_load_den: 4
		seed:         HashSeed{
			k0: 0x123456789abcdef0
			k1: 0x0fedcba987654321
		}
	}, hash_u64_key, eq_u64)!
	defer {
		hm.destroy()
	}
	mut oracle := []OracleEntry{cap: 32}
	defer {
		unsafe { oracle.free() }
	}
	max_entries := 24 // 32 * 3 / 4

	for step in 0 .. 400 {
		op := rng.next_int(10)
		key := u64(rng.next_int(36))
		val := int(rng.next_u64() & 0xffff)
		oidx := oracle_find(oracle, key)

		if op < 3 {
			// insert
			if oidx >= 0 {
				if _ := hm.insert(key, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_duplicate_key
					errors.destroy_error(err)
				}
			} else if oracle.len >= max_entries {
				if _ := hm.insert(key, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_full
					errors.destroy_error(err)
				}
			} else {
				hm.insert(key, val)!
				oracle << OracleEntry{
					key: key
					val: val
				}
			}
		} else if op < 6 {
			// set
			if oidx >= 0 {
				hm.set(key, val)!
				oracle[oidx].val = val
			} else if oracle.len >= max_entries {
				if _ := hm.set(key, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_full
					errors.destroy_error(err)
				}
			} else {
				hm.set(key, val)!
				oracle << OracleEntry{
					key: key
					val: val
				}
			}
		} else if op < 7 {
			// replace
			if oidx >= 0 {
				old := hm.replace(key, val)!
				assert old == oracle[oidx].val
				oracle[oidx].val = val
			} else {
				if _ := hm.replace(key, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_not_found
					errors.destroy_error(err)
				}
			}
		} else if op < 9 {
			// remove
			if oidx >= 0 {
				got := hm.remove(key) or {
					assert false
					0
				}
				assert got == oracle[oidx].val
				last := oracle.len - 1
				if oidx < last {
					oracle[oidx] = oracle[last]
				}
				oracle.delete_last()
			} else {
				assert hm.remove(key) == none
			}
		} else if step % 45 == 44 {
			hm.clear()
			oracle.clear()
		}

		assert hm.len() == oracle.len
		for e in oracle {
			assert hm.contains(e.key)
			assert hm.get(e.key) or {
				assert false
				0
			} == e.val
		}
	}
}

fn law_hs_insert_expect(mut hs HashSet[u64], key u64, expected bool) ! {
	added := hs.insert(key)!
	assert added == expected
}

fn test_hash_set_model_refinement_law() ! {
	mut rng := LawRng{
		state: 0x517cc1b727220a95
	}
	mut hs := new_hash_set[u64](HashMapConfig{
		initial_cap:  4
		max_cap:      16
		max_load_num: 3
		max_load_den: 4
		seed:         HashSeed{
			k0: 42
			k1: 84
		}
	}, hash_u64_key, eq_u64)!
	defer {
		hs.destroy()
	}
	mut oracle := []OracleEntry{cap: 16}
	defer {
		unsafe { oracle.free() }
	}
	max_entries := 12

	for step in 0 .. 300 {
		op := rng.next_int(10)
		key := u64(rng.next_int(20))
		oidx := oracle_find(oracle, key)

		if op < 5 {
			if oidx >= 0 {
				law_hs_insert_expect(mut hs, key, false)!
			} else if oracle.len >= max_entries {
				if _ := hs.insert(key) {
					assert false
				} else {
					assert errors.code_of(err) == err_full
					errors.destroy_error(err)
				}
			} else {
				law_hs_insert_expect(mut hs, key, true)!
				oracle << OracleEntry{
					key: key
					val: 1
				}
			}
		} else if op < 9 {
			removed := hs.remove(key)
			if oidx >= 0 {
				assert removed
				last := oracle.len - 1
				if oidx < last {
					oracle[oidx] = oracle[last]
				}
				oracle.delete_last()
			} else {
				assert !removed
			}
		} else if step % 40 == 39 {
			hs.clear()
			oracle.clear()
		}

		assert hs.len() == oracle.len
		for k in 0 .. 20 {
			expected := oracle_find(oracle, u64(k)) >= 0
			assert hs.contains(u64(k)) == expected
		}
	}
}

fn law_const_hash(_ HashBuilder, _ u64) u64 {
	return u64(0x100000001)
}

fn run_robin_hood_law(hash_fn HasherFn[u64], seed_val u64) ! {
	mut rng := LawRng{
		state: seed_val
	}
	mut rh := new_robin_hood_map[u64, int](HashMapConfig{
		initial_cap:  4
		max_cap:      32
		max_load_num: 3
		max_load_den: 4
		seed:         HashSeed{
			k0: 7
			k1: 11
		}
	}, hash_fn, eq_u64)!
	defer {
		rh.destroy()
	}
	mut oracle := []OracleEntry{cap: 32}
	defer {
		unsafe { oracle.free() }
	}
	max_entries := 24

	for step in 0 .. 350 {
		op := rng.next_int(10)
		key := u64(rng.next_int(30))
		val := int(rng.next_u64() & 0xffff)
		oidx := oracle_find(oracle, key)

		if op < 4 {
			if oidx >= 0 {
				rh.set(key, val)!
				oracle[oidx].val = val
			} else if oracle.len >= max_entries {
				if _ := rh.set(key, val) {
					assert false
				} else {
					assert errors.code_of(err) == err_full
					errors.destroy_error(err)
				}
			} else {
				rh.set(key, val)!
				oracle << OracleEntry{
					key: key
					val: val
				}
			}
		} else if op < 8 {
			if oidx >= 0 {
				got := rh.remove(key) or {
					assert false
					0
				}
				assert got == oracle[oidx].val
				last := oracle.len - 1
				if oidx < last {
					oracle[oidx] = oracle[last]
				}
				oracle.delete_last()
			} else {
				assert rh.remove(key) == none
			}
		} else if step % 50 == 49 {
			rh.clear()
			oracle.clear()
		}

		assert rh.len() == oracle.len
		for e in oracle {
			assert rh.contains(e.key)
			assert rh.get(e.key) or {
				assert false
				0
			} == e.val
		}
	}
}

fn test_robin_hood_model_refinement_and_collision_stress_law() ! {
	run_robin_hood_law(hash_u64_key, u64(0xdeadbeefcafebabe))!
	run_robin_hood_law(law_const_hash, u64(0xabcdef0123456789))!
}
