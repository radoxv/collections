module hash

import base.errors

fn test_siphash24_reference_vectors() {
	seed := HashSeed{
		k0: u64(0x0706050403020100)
		k1: u64(0x0f0e0d0c0b0a0908)
	}
	hb := new_hash_builder(seed)

	// Official 15-byte reference vector from Aumasson & Bernstein.
	mut msg15 := []u8{cap: 15}
	defer {
		unsafe { msg15.free() }
	}
	for i in 0 .. 15 {
		msg15 << u8(i)
	}
	assert hb.hash_bytes(msg15) == u64(0xa129ca6149be45e5)

	// 0-byte vector.
	empty := []u8{}
	assert hb.hash_bytes(empty) == u64(0x726fdb47dd0e0e31)

	// 8-byte vector matches hash_u64.
	mut msg8 := []u8{cap: 8}
	defer {
		unsafe { msg8.free() }
	}
	for i in 0 .. 8 {
		msg8 << u8(i)
	}
	val8 := u64(0x0706050403020100)
	assert hb.hash_bytes(msg8) == hb.hash_u64(val8)

	// Primitive helpers and string consistency.
	assert hb.hash_i64(-1) == hb.hash_u64(u64(i64(-1)))
	assert hb.hash_int(42) == hb.hash_i64(42)
	mut msg4 := []u8{cap: 4}
	defer {
		unsafe { msg4.free() }
	}
	msg4 << u8(0x78)
	msg4 << u8(0x56)
	msg4 << u8(0x34)
	msg4 << u8(0x12)
	assert hb.hash_u32(u32(0x12345678)) == hb.hash_bytes(msg4)
	hello_bytes := 'hello'.bytes()
	defer {
		unsafe { hello_bytes.free() }
	}
	assert hb.hash_string('hello') == hb.hash_bytes(hello_bytes)

	// Seed separation.
	hb2 := new_hash_builder(HashSeed{
		k0: seed.k0 ^ 1
		k1: seed.k1
	})
	assert hb2.hash_bytes(msg15) != hb.hash_bytes(msg15)
}

fn test_hash_map_basic_and_errors() ! {
	seed := HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	cfg := HashMapConfig{
		initial_cap:  8
		max_cap:      16
		max_load_num: 3
		max_load_den: 4
		seed:         seed
	}
	mut hm := new_hash_map[u64, int](cfg, hash_u64_key, eq_u64)!
	defer {
		hm.destroy()
	}
	assert hm.is_empty()
	assert hm.len() == 0
	assert hm.cap() == 8
	assert hm.max_cap() == 16

	hm.insert(42, 100)!
	assert hm.len() == 1
	assert !hm.is_empty()
	assert hm.contains(42)
	assert hm.get(42)? == 100

	// Duplicate insert fails with err_duplicate_key.
	if _ := hm.insert(42, 200) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
	}
	assert hm.get(42)? == 100

	// set upserts.
	hm.set(42, 250)!
	assert hm.get(42)? == 250
	hm.set(99, 300)!
	assert hm.len() == 2

	// replace existing vs missing.
	old := hm.replace(42, 275)!
	assert old == 250
	assert hm.get(42)? == 275
	if _ := hm.replace(777, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_not_found
		errors.destroy_error(err)
	}

	assert hm.remove(42)? == 275
	assert !hm.contains(42)
	assert hm.get(42) == none
	assert hm.remove(42) == none
	assert hm.tombstone_count() == 1

	hm.clear()
	assert hm.is_empty()
	assert hm.tombstone_count() == 0

	// Idempotent destroy.
	hm.destroy()
	hm.destroy()
}

fn test_hash_map_tombstone_purge_rehash_and_limits() ! {
	seed := HashSeed{
		k0: 1
		k1: 2
	}
	// initial_cap = 4, max_cap = 4, max_live = 3.
	mut hm := new_hash_map[u64, int](HashMapConfig{
		initial_cap:  4
		max_cap:      4
		max_load_num: 3
		max_load_den: 4
		seed:         seed
	}, hash_u64_key, eq_u64)!
	defer {
		hm.destroy()
	}

	hm.insert(1, 10)!
	hm.insert(2, 20)!
	hm.insert(3, 30)!
	assert hm.remove(2)? == 20
	assert hm.tombstone_count() == 1

	// Reuses tombstone.
	hm.insert(4, 40)!
	assert hm.tombstone_count() == 0
	assert hm.len() == 3

	// Full at max_cap.
	if _ := hm.insert(5, 50) {
		assert false
	} else {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
	}
	assert hm.len() == 3

	// In-place tombstone purge when count + tombstones + 1 >= cap.
	assert hm.remove(1)? == 10
	assert hm.tombstone_count() == 1
	hm.insert(5, 50)!
	assert hm.len() == 3
	assert hm.tombstone_count() == 0

	// Rehash doubling from 4 -> 16.
	mut hm2 := new_hash_map[u64, int](HashMapConfig{
		initial_cap:  4
		max_cap:      16
		max_load_num: 3
		max_load_den: 4
		seed:         seed
	}, hash_u64_key, eq_u64)!
	defer {
		hm2.destroy()
	}
	for i in 1 .. 11 {
		hm2.insert(u64(i), i * 10)!
	}
	assert hm2.len() == 10
	assert hm2.cap() == 16
	for i in 1 .. 11 {
		assert hm2.get(u64(i))? == i * 10
	}
}

fn identity_hash_u64(_ HashBuilder, key u64) u64 {
	return key
}

fn check_wrapped_hash_map_probe(capacity int) ! {
	mut hm := new_hash_map[u64, int](HashMapConfig{
		initial_cap:  capacity
		max_cap:      capacity
		max_load_num: 3
		max_load_den: 4
	}, identity_hash_u64, eq_u64)!
	defer {
		hm.destroy()
	}
	home_hash := (u64(0x2a) << 57) | u64(capacity - 2)
	// All keys share a home and fingerprint. Offsets 3 and 6 wrap while
	// unrelated empty slots intervene; offset 10 is beyond the SWAR window.
	for i in 0 .. 5 {
		hm.insert(home_hash | (u64(i) << 8), 10 + i)!
	}
	for i in 0 .. 5 {
		assert hm.get(home_hash | (u64(i) << 8)) or { -1 } == 10 + i
	}
	key1 := home_hash | (u64(1) << 8)
	key2 := home_hash | (u64(2) << 8)
	key3 := home_hash | (u64(3) << 8)
	key4 := home_hash | (u64(4) << 8)
	assert hm.remove(key1) or { -1 } == 11
	assert hm.remove(key3) or { -1 } == 13
	assert hm.tombstone_count() == 2
	assert hm.get(key1) == none
	assert hm.get(key2) or { -1 } == 12
	if _ := hm.insert(key4, 99) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
	}
	assert hm.get(key4) or { -1 } == 14
	assert hm.tombstone_count() == 2

	hm.set(key2, 22)!
	assert hm.get(key2) or { -1 } == 22
	assert hm.tombstone_count() == 2
	hm.insert(key1, 21)!
	assert hm.tombstone_count() == 1
	hm.set(key3, 23)!
	assert hm.tombstone_count() == 0
	assert hm.len() == 5
	assert hm.get(key1) or { -1 } == 21
	assert hm.get(key3) or { -1 } == 23
}

fn test_hash_map_wrapped_probe_preserves_triangular_order() ! {
	check_wrapped_hash_map_probe(8)!
	check_wrapped_hash_map_probe(16)!
}

fn test_hash_map_invalid_configs_and_zero_value() {
	seed := HashSeed{
		k0: 1
		k1: 2
	}
	bad_cfgs := [
		HashMapConfig{
			initial_cap:  2
			max_cap:      8
			max_load_num: 3
			max_load_den: 4
			seed:         seed
		},
		HashMapConfig{
			initial_cap:  6
			max_cap:      16
			max_load_num: 3
			max_load_den: 4
			seed:         seed
		},
		HashMapConfig{
			initial_cap:  8
			max_cap:      4
			max_load_num: 3
			max_load_den: 4
			seed:         seed
		},
		HashMapConfig{
			initial_cap:  8
			max_cap:      12
			max_load_num: 3
			max_load_den: 4
			seed:         seed
		},
		HashMapConfig{
			initial_cap:  4
			max_cap:      8
			max_load_num: 0
			max_load_den: 4
			seed:         seed
		},
		HashMapConfig{
			initial_cap:  4
			max_cap:      8
			max_load_num: 4
			max_load_den: 4
			seed:         seed
		},
	]
	for cfg in bad_cfgs {
		if mut hm := new_hash_map[u64, int](cfg, hash_u64_key, eq_u64) {
			hm.destroy()
			assert false
		} else {
			assert errors.code_of(err) == err_invalid_config
			errors.destroy_error(err)
		}
	}
	unsafe { bad_cfgs.free() }

	mut zero_hm := HashMap[u64, int]{}
	if _ := zero_hm.insert(1, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	assert zero_hm.get(1) == none
	assert !zero_hm.contains(1)
	assert zero_hm.remove(1) == none
	zero_hm.clear()
	zero_hm.destroy()
}

fn hs_insert_expect(mut hs HashSet[int], val int, expected bool) ! {
	added := hs.insert(val)!
	assert added == expected
}

fn test_hash_set_operations() ! {
	mut hs := new_hash_set[int](HashMapConfig{
		initial_cap:  4
		max_cap:      4
		max_load_num: 3
		max_load_den: 4
		seed:         HashSeed{
			k0: 9
			k1: 10
		}
	}, hash_int_key, eq_int)!
	defer {
		hs.destroy()
	}

	hs_insert_expect(mut hs, 5, true)!
	hs_insert_expect(mut hs, 10, true)!
	hs_insert_expect(mut hs, 10, false)!
	hs_insert_expect(mut hs, 15, true)!
	assert hs.len() == 3
	// Inserting existing element on full set returns false, not err_full.
	hs_insert_expect(mut hs, 10, false)!

	if _ := hs.insert(20) {
		assert false
	} else {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
	}

	assert hs.contains(10)
	assert hs.remove(10)
	assert !hs.contains(10)
	assert !hs.remove(10)
	assert hs.tombstone_count() == 1
	assert hs.len() == 2

	hs.clear()
	assert hs.is_empty()
	hs.destroy()
	hs.destroy()
}

struct HashProbeCalls {
mut:
	hashes int
	equals int
}

struct CountedHashKey {
	id    int
	hash  u64
	calls &HashProbeCalls
}

fn counted_hasher(_ HashBuilder, key CountedHashKey) u64 {
	unsafe { key.calls.hashes++ }
	return key.hash
}

fn counted_eq(a CountedHashKey, b CountedHashKey) bool {
	unsafe { b.calls.equals++ }
	return a.id == b.id
}

fn expect_single_set_probe(mut hs HashSet[CountedHashKey], value CountedHashKey, added bool, equals int) ! {
	actual := hs.insert(value)!
	assert actual == added
	assert value.calls.hashes == 1
	assert value.calls.equals == equals
}

fn test_hash_set_insert_probes_once() ! {
	mut calls := &HashProbeCalls{}
	defer {
		unsafe { free(calls) }
	}
	mut hs := new_hash_set[CountedHashKey](HashMapConfig{
		initial_cap:  8
		max_cap:      8
		max_load_num: 3
		max_load_den: 4
	}, counted_hasher, counted_eq)!
	defer {
		hs.destroy()
	}
	first := CountedHashKey{
		id:    1
		hash:  7
		calls: calls
	}
	second := CountedHashKey{
		id:    2
		hash:  7
		calls: calls
	}
	// Same home, adjacent H2: no equality callback may see this key.
	near := CountedHashKey{
		id:    3
		hash:  (u64(1) << 57) | 7
		calls: calls
	}
	expect_single_set_probe(mut hs, first, true, 0)!
	calls.hashes = 0
	expect_single_set_probe(mut hs, near, true, 0)!
	calls.hashes = 0
	expect_single_set_probe(mut hs, second, true, 1)!
	calls.hashes = 0
	calls.equals = 0
	expect_single_set_probe(mut hs, second, false, 2)!
	assert hs.len() == 3
}

fn const_hash_u64(_ HashBuilder, _ u64) u64 {
	return u64(0xdeadbeef)
}

fn test_robin_hood_map_and_adversarial_collisions() ! {
	mut rh := new_robin_hood_map[u64, int](HashMapConfig{
		initial_cap:  16
		max_cap:      16
		max_load_num: 3
		max_load_den: 4
		seed:         HashSeed{
			k0: 1
			k1: 2
		}
	}, const_hash_u64, eq_u64)!
	defer {
		rh.destroy()
	}

	for i in 1 .. 11 {
		rh.insert(u64(i), i * 100)!
	}
	assert rh.len() == 10
	assert rh.max_probe_distance() == 9

	// Delete from front, middle, and back of the collision chain.
	assert rh.remove(1)? == 100
	assert rh.remove(5)? == 500
	assert rh.remove(10)? == 1000
	assert rh.len() == 7
	assert !rh.contains(1)
	assert !rh.contains(5)
	assert !rh.contains(10)

	for i in 1 .. 11 {
		if i == 1 || i == 5 || i == 10 {
			assert rh.get(u64(i)) == none
		} else {
			assert rh.get(u64(i))? == i * 100
		}
	}

	// Reinsert and verify upsert/replace.
	rh.insert(1, 111)!
	assert rh.replace(2, 222)! == 200
	rh.set(3, 333)!
	assert rh.get(1)? == 111
	assert rh.get(2)? == 222
	assert rh.get(3)? == 333

	rh.clear()
	assert rh.is_empty()
	assert rh.max_probe_distance() == 0
	rh.destroy()
	rh.destroy()
}

fn test_sparse_load_multi_doubling_rehash() ! {
	seed := HashSeed{
		k0: 0x123456789abcdef0
		k1: 0x0fedcba987654321
	}
	cfg := HashMapConfig{
		initial_cap:  4
		max_cap:      256
		max_load_num: 1
		max_load_den: 100
		seed:         seed
	}

	mut hm := new_hash_map[u64, int](cfg, hash_u64_key, eq_u64)!
	defer {
		hm.destroy()
	}
	hm.insert(1, 10)!
	hm.insert(2, 20)!
	assert hm.cap() == 256
	assert hm.len() == 2
	assert hm.get(1)? == 10
	assert hm.get(2)? == 20

	mut rh := new_robin_hood_map[u64, int](cfg, hash_u64_key, eq_u64)!
	defer {
		rh.destroy()
	}
	rh.insert(1, 10)!
	rh.insert(2, 20)!
	assert rh.cap() == 256
	assert rh.len() == 2
	assert rh.get(1)? == 10
	assert rh.get(2)? == 20
}

fn test_large_load_factor_ratio_no_u64_overflow() ! {
	$if x64 {
		seed := HashSeed{
			k0: 0x3141592653589793
			k1: 0x2718281828459045
		}
		// 16 * (1 << 60) == 2^64 wraps to 0 in naive u64 multiplication; exact floor is 15.
		cfg := HashMapConfig{
			initial_cap:  16
			max_cap:      16
			max_load_num: int(u64(1) << 60)
			max_load_den: int((u64(1) << 60) + 1)
			seed:         seed
		}

		mut hm := new_hash_map[u64, int](cfg, hash_u64_key, eq_u64)!
		defer {
			hm.destroy()
		}
		for i in 1 .. 16 {
			hm.insert(u64(i), i * 10)!
		}
		assert hm.len() == 15
		if _ := hm.insert(16, 160) {
			assert false
		} else {
			assert errors.code_of(err) == err_full
			errors.destroy_error(err)
		}
		assert hm.len() == 15
		assert hm.cap() == 16
		assert !hm.contains(16)
		for i in 1 .. 16 {
			assert hm.get(u64(i)) or { -1 } == i * 10
		}

		mut rh := new_robin_hood_map[u64, int](cfg, hash_u64_key, eq_u64)!
		defer {
			rh.destroy()
		}
		for i in 1 .. 16 {
			rh.insert(u64(i), i * 10)!
		}
		assert rh.len() == 15
		if _ := rh.insert(16, 160) {
			assert false
		} else {
			assert errors.code_of(err) == err_full
			errors.destroy_error(err)
		}
		assert rh.len() == 15
		assert rh.cap() == 16
		assert !rh.contains(16)
		for i in 1 .. 16 {
			assert rh.get(u64(i)) or { -1 } == i * 10
		}

		// Extreme near-1 ratio at max_int: floor(8 * (max_int - 1) / max_int) == 7.
		cfg_max := HashMapConfig{
			initial_cap:  8
			max_cap:      8
			max_load_num: max_int - 1
			max_load_den: max_int
			seed:         seed
		}
		mut hm2 := new_hash_map[u64, int](cfg_max, hash_u64_key, eq_u64)!
		defer {
			hm2.destroy()
		}
		for i in 1 .. 8 {
			hm2.insert(u64(i), i)!
		}
		assert hm2.len() == 7
		if _ := hm2.insert(8, 8) {
			assert false
		} else {
			assert errors.code_of(err) == err_full
			errors.destroy_error(err)
		}
		assert hm2.len() == 7
		assert !hm2.contains(8)

		// Direct helper boundary checks without allocating huge tables.
		big_cap := int(u64(1) << 62)
		assert max_live_for(big_cap, max_int - 1, max_int) == big_cap - 1
		assert max_live_for(big_cap, 1, 2) == big_cap / 2
		assert mul_div_u64(u64(1) << 62, u64(max_int), u64(max_int) - 1) == (u64(1) << 62)
	}
}
