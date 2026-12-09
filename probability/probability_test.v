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
