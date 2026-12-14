module probability

import collections.hash
import base.errors
import math

fn fill_u64_key(mut buf []u8, v u64) {
	for i in 0 .. 8 {
		buf[i] = u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn check_bloom_zero_add(mut b Bloom, key []u8) int {
	if _ := b.add(key) {
		return 0
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return code
	}
}

fn check_cm_zero_add(mut cm CountMin, key []u8) int {
	if _ := cm.add(key, 1) {
		return 0
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return code
	}
}

fn check_hll_zero_add(mut h Hll, key []u8) int {
	if _ := h.add(key) {
		return 0
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return code
	}
}

fn check_cuckoo_zero_insert(mut cf CuckooFilter, key []u8) int {
	if _ := cf.try_insert(key) {
		return 0
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return code
	}
}

fn test_bloom_basic_merge_and_errors() ! {
	seed := hash.HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	if mut bad := new_bloom(BloomConfig{ bit_count: 0, hash_count: 3, seed: seed }) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	if mut bad2 := new_bloom(BloomConfig{ bit_count: 64, hash_count: 33, seed: seed }) {
		bad2.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}
	mut zero_b := Bloom{}
	fill_u64_key(mut key, 1)
	assert check_bloom_zero_add(mut zero_b, key) == err_uninitialized
	assert !zero_b.maybe_contains(key)

	mut b1 := new_bloom(BloomConfig{ bit_count: 256, hash_count: 4, seed: seed })!
	defer {
		b1.destroy()
	}
	mut b2 := new_bloom(BloomConfig{ bit_count: 256, hash_count: 4, seed: seed })!
	defer {
		b2.destroy()
	}
	assert b1.bit_count() == 256
	assert b1.hash_count() == 4
	assert b1.set_bits() == 0
	assert b1.fill_ratio() == 0.0

	for i in u64(0) .. u64(20) {
		fill_u64_key(mut key, i)
		b1.add(key)!
	}
	for i in u64(20) .. u64(40) {
		fill_u64_key(mut key, i)
		b2.add(key)!
	}
	b1.merge(&b2)!
	assert b1.set_bits() > 0
	assert b1.fill_ratio() > 0.0
	for i in u64(0) .. u64(40) {
		fill_u64_key(mut key, i)
		assert b1.maybe_contains(key)
	}

	mut diff_seed := new_bloom(BloomConfig{
		bit_count:  256
		hash_count: 4
		seed:       hash.HashSeed{
			k0: 1
			k1: 2
		}
	})!
	defer {
		diff_seed.destroy()
	}
	if _ := b1.merge(&diff_seed) {
		assert false
	} else {
		assert errors.code_of(err) == err_incompatible_params
		errors.destroy_error(err)
	}

	b1.clear()
	assert b1.set_bits() == 0
	b1.destroy()
	b1.destroy()
}

fn test_count_min_saturation_and_merge() ! {
	seed := hash.HashSeed{
		k0: 0x0102030405060708
		k1: 0x1112131415161718
	}
	if mut bad := new_count_min(CountMinConfig{ width: 0, depth: 3, seed: seed }) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}
	mut zero_cm := CountMin{}
	fill_u64_key(mut key, 7)
	assert check_cm_zero_add(mut zero_cm, key) == err_uninitialized

	mut cm1 := new_count_min(CountMinConfig{ width: 32, depth: 3, seed: seed })!
	defer {
		cm1.destroy()
	}
	mut cm2 := new_count_min(CountMinConfig{ width: 32, depth: 3, seed: seed })!
	defer {
		cm2.destroy()
	}
	assert cm1.width() == 32
	assert cm1.depth() == 3

	fill_u64_key(mut key, 42)
	cm1.add(key, max_u64 - u64(1))!
	cm1.add(key, 2)!
	assert cm1.estimate(key) == max_u64
	assert cm1.total_count() == max_u64

	cm2.add(key, 10)!
	cm1.merge(&cm2)!
	assert cm1.estimate(key) == max_u64
	assert cm1.total_count() == max_u64

	mut cm_diff := new_count_min(CountMinConfig{ width: 64, depth: 3, seed: seed })!
	defer {
		cm_diff.destroy()
	}
	if _ := cm1.merge(&cm_diff) {
		assert false
	} else {
		assert errors.code_of(err) == err_incompatible_params
		errors.destroy_error(err)
	}

	cm1.clear()
	assert cm1.total_count() == 0
	assert cm1.estimate(key) == 0
	cm1.destroy()
	cm1.destroy()
}

fn test_hll_empty_merge_and_precision_bounds() ! {
	seed := hash.HashSeed{
		k0: 0xdeadbeefcafebabe
		k1: 0x0badf00d12345678
	}
	for bad_p in [u8(3), u8(17)]! {
		if mut bad := new_hll(HllConfig{ precision: bad_p, seed: seed }) {
			bad.destroy()
			assert false
		} else {
			assert errors.code_of(err) == err_invalid_config
			errors.destroy_error(err)
		}
	}

	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}
	mut zero_h := Hll{}
	fill_u64_key(mut key, 9)
	assert check_hll_zero_add(mut zero_h, key) == err_uninitialized
	assert zero_h.estimate() == 0.0

	mut h1 := new_hll(HllConfig{ precision: 10, seed: seed })!
	defer {
		h1.destroy()
	}
	mut h2 := new_hll(HllConfig{ precision: 10, seed: seed })!
	defer {
		h2.destroy()
	}
	mut h_union := new_hll(HllConfig{ precision: 10, seed: seed })!
	defer {
		h_union.destroy()
	}

	assert h1.precision() == 10
	assert h1.register_count() == 1024
	assert h1.estimate() == 0.0

	for i in u64(0) .. u64(250) {
		fill_u64_key(mut key, i)
		h1.add(key)!
		h_union.add(key)!
	}
	for i in u64(250) .. u64(500) {
		fill_u64_key(mut key, i)
		h2.add(key)!
		h_union.add(key)!
	}
	h1.merge(&h2)!
	for i in 0 .. h1.register_count() {
		assert unsafe { h1.regs[i] == h_union.regs[i] }
	}
	est := h1.estimate()
	rel_err := math.abs(est - 500.0) / 500.0
	assert rel_err <= 4.0 * 1.04 / math.sqrt(f64(h1.register_count()))

	mut h_other := new_hll(HllConfig{ precision: 8, seed: seed })!
	defer {
		h_other.destroy()
	}
	if _ := h1.merge(&h_other) {
		assert false
	} else {
		assert errors.code_of(err) == err_incompatible_params
		errors.destroy_error(err)
	}

	h1.clear()
	assert h1.estimate() == 0.0
	h1.destroy()
	h1.destroy()
}

fn assert_cuckoo_insert(mut cf CuckooFilter, key []u8, expected bool) ! {
	ok := cf.try_insert(key)!
	assert ok == expected
}

fn capture_cuckoo_slots(cf &CuckooFilter, mut snap []u16) ! {
	bc := cf.bucket_count()
	bs := cf.cap() / bc
	for b in 0 .. bc {
		for s in 0 .. bs {
			fp := cf.slot_fingerprint(b, s)!
			snap << fp
		}
	}
}

fn verify_cuckoo_slots(cf &CuckooFilter, snap []u16) ! {
	bc := cf.bucket_count()
	bs := cf.cap() / bc
	mut idx := 0
	for b in 0 .. bc {
		for s in 0 .. bs {
			fp := cf.slot_fingerprint(b, s)!
			assert fp == snap[idx]
			idx++
		}
	}
}

fn test_cuckoo_insert_remove_and_reverse_log_rollback() ! {
	seed := hash.HashSeed{
		k0: 0xa5a5a5a55a5a5a5a
		k1: 0x13579bdf02468ace
	}
	if mut bad := new_cuckoo_filter(CuckooConfig{
		bucket_count:     3
		bucket_size:      2
		fingerprint_bits: 8
		max_kicks:        8
		seed:             seed
	}) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}
	mut zero_cf := CuckooFilter{}
	fill_u64_key(mut key, 1)
	assert check_cuckoo_zero_insert(mut zero_cf, key) == err_uninitialized

	mut cf := new_cuckoo_filter(CuckooConfig{
		bucket_count:     2
		bucket_size:      2
		fingerprint_bits: 8
		max_kicks:        12
		seed:             seed
	})!
	defer {
		cf.destroy()
	}
	assert cf.cap() == 4
	assert cf.bucket_count() == 2

	mut inserted := 0
	for i in u64(0) .. u64(4) {
		fill_u64_key(mut key, i + 100)
		assert_cuckoo_insert(mut cf, key, true)!
		inserted++
		assert cf.maybe_contains(key)
	}
	assert cf.len() == 4

	mut snap := []u16{cap: 4}
	defer {
		unsafe { snap.free() }
	}
	capture_cuckoo_slots(&cf, mut snap)!

	fill_u64_key(mut key, 999)
	assert_cuckoo_insert(mut cf, key, false)!
	assert cf.len() == 4

	verify_cuckoo_slots(&cf, snap)!

	fill_u64_key(mut key, 101)
	assert cf.remove(key)
	assert cf.len() == 3
	assert !cf.maybe_contains(key)

	cf.clear()
	assert cf.len() == 0
	cf.destroy()
	cf.destroy()
}

fn test_binary_fuse_validation_duplicates_and_retries() ! {
	seed := hash.HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	mut keys := [u64(10), 20, 30, 40]
	defer {
		unsafe { keys.free() }
	}

	// .unset duplicate policy rejected
	if mut bf := new_binary_fuse8(keys, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 8
		duplicate_policy:  .unset
	})
	{
		bf.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// max_build_retries <= 0 rejected
	if mut bf := new_binary_fuse16(keys, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 0
		duplicate_policy:  .reject
	})
	{
		bf.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Zero-value safety
	mut z8 := BinaryFuse8{}
	assert !z8.is_valid()
	assert !z8.maybe_contains(10)
	assert z8.len() == 0
	assert z8.byte_len() == 0
	assert z8.bits_per_key() == 0.0
	z8.destroy()

	mut z16 := BinaryFuse16{}
	assert !z16.is_valid()
	assert !z16.maybe_contains(10)
	assert z16.len() == 0
	z16.destroy()

	// Empty input is valid (0 FN, 0 FP)
	mut empty := []u64{}
	mut ef8 := new_binary_fuse8(empty, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 8
		duplicate_policy:  .reject
	})!
	defer {
		ef8.destroy()
	}
	assert ef8.is_valid()
	assert ef8.len() == 0
	assert !ef8.maybe_contains(0)
	assert !ef8.maybe_contains(max_u64)

	mut ef16 := new_binary_fuse16(empty, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 8
		duplicate_policy:  .reject
	})!
	defer {
		ef16.destroy()
	}
	assert ef16.is_valid()
	assert ef16.len() == 0
	assert !ef16.maybe_contains(42)

	// Duplicate handling: .reject fails closed; .deduplicate succeeds without mutating input
	mut dup_keys := [u64(50), 10, 50, 20, 10]
	defer {
		unsafe { dup_keys.free() }
	}
	if mut bad := new_binary_fuse8(dup_keys, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 16
		duplicate_policy:  .reject
	})
	{
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_key
		assert errors.category_of(err) == .conflict
		errors.destroy_error(err)
	}
	// Caller slice untouched
	assert dup_keys[0] == 50 && dup_keys[1] == 10 && dup_keys[2] == 50

	mut dedup8 := new_binary_fuse8(dup_keys, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 16
		duplicate_policy:  .deduplicate
	})!
	defer {
		dedup8.destroy()
	}
	assert dedup8.len() == 3
	assert dedup8.maybe_contains(10)
	assert dedup8.maybe_contains(20)
	assert dedup8.maybe_contains(50)

	mut dedup16 := new_binary_fuse16(dup_keys, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 16
		duplicate_policy:  .deduplicate
	})!
	defer {
		dedup16.destroy()
	}
	assert dedup16.len() == 3
	assert dedup16.maybe_contains(10)
	assert dedup16.maybe_contains(20)
	assert dedup16.maybe_contains(50)

	// Deterministic peeling cycle on attempt 0: max_build_retries=1 -> err_build_failed,
	// max_build_retries=16 -> succeeds with 0 false negatives.
	mut cycle_keys := []u64{cap: 12}
	defer {
		unsafe { cycle_keys.free() }
	}
	for i in 0 .. 12 {
		cycle_keys << u64(i + 1)
	}
	cycle_seed := hash.HashSeed{
		k0: 5
		k1: u64(0x123456789abcdef0)
	}
	if mut bf_fail := new_binary_fuse8(cycle_keys, BinaryFuseConfig{
		seed:              cycle_seed
		max_build_retries: 1
		duplicate_policy:  .reject
	})
	{
		bf_fail.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_build_failed
		assert errors.category_of(err) == .limit_exceeded
		errors.destroy_error(err)
	}
	mut bf_retry := new_binary_fuse8(cycle_keys, BinaryFuseConfig{
		seed:              cycle_seed
		max_build_retries: 16
		duplicate_policy:  .reject
	})!
	defer {
		bf_retry.destroy()
	}
	assert bf_retry.len() == 12
	for k in cycle_keys {
		assert bf_retry.maybe_contains(k)
	}

	// Idempotent destroy
	bf_retry.destroy()
	bf_retry.destroy()
	assert !bf_retry.is_valid()
	assert !bf_retry.maybe_contains(1)

	// Determinism: two builds with identical keys & seed yield identical layouts and decisions,
	// and deduplicate over > 32 keys exercises the internal radix sort path with heavy duplicates.
	mut many_dups := []u64{cap: 150}
	defer {
		unsafe { many_dups.free() }
	}
	for i in 0 .. 150 {
		many_dups << u64((i % 50) * 1009 + 7)
	}
	mut det_a := new_binary_fuse8(many_dups, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 32
		duplicate_policy:  .deduplicate
	})!
	defer {
		det_a.destroy()
	}
	mut det_b := new_binary_fuse8(many_dups, BinaryFuseConfig{
		seed:              seed
		max_build_retries: 32
		duplicate_policy:  .deduplicate
	})!
	defer {
		det_b.destroy()
	}
	assert det_a.len() == 50
	assert det_b.len() == 50
	assert det_a.capacity() == det_b.capacity()
	assert det_a.byte_len() == det_b.byte_len()
	for x in u64(0) .. u64(1000) {
		assert det_a.maybe_contains(x) == det_b.maybe_contains(x)
	}
	for k in many_dups {
		assert det_a.maybe_contains(k)
	}
}
