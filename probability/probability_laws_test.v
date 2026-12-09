module probability

import collections.hash
import math

fn law_u64_key(mut buf []u8, v u64) {
	for i in 0 .. 8 {
		buf[i] = u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn step_cuckoo_law(mut cf CuckooFilter, key []u8, val u64, mut snap []u16, mut accepted []u64) ! {
	mut idx := 0
	for b in 0 .. 4 {
		for s in 0 .. 2 {
			snap[idx] = cf.slot_fingerprint(b, s)!
			idx++
		}
	}
	ok := cf.try_insert(key)!
	if ok {
		accepted << val
	} else {
		mut check_idx := 0
		for b in 0 .. 4 {
			for s in 0 .. 2 {
				assert cf.slot_fingerprint(b, s)! == snap[check_idx]
				check_idx++
			}
		}
	}
}

fn test_law_bloom_zero_fn_and_merge_algebra() ! {
	seed := hash.HashSeed{
		k0: 0x243f6a8885a308d3
		k1: 0x13198a2e03707344
	}
	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}

	mut a := new_bloom(BloomConfig{ bit_count: 512, hash_count: 5, seed: seed })!
	defer {
		a.destroy()
	}
	mut b := new_bloom(BloomConfig{ bit_count: 512, hash_count: 5, seed: seed })!
	defer {
		b.destroy()
	}
	mut ab := new_bloom(BloomConfig{ bit_count: 512, hash_count: 5, seed: seed })!
	defer {
		ab.destroy()
	}
	mut ba := new_bloom(BloomConfig{ bit_count: 512, hash_count: 5, seed: seed })!
	defer {
		ba.destroy()
	}

	for i in u64(0) .. u64(30) {
		law_u64_key(mut key, i)
		a.add(key)!
		ab.add(key)!
	}
	for i in u64(20) .. u64(50) {
		law_u64_key(mut key, i)
		b.add(key)!
		ba.add(key)!
	}

	ab.merge(&b)!
	ba.merge(&a)!
	assert ab.bits.equals(&ba.bits)

	before_idem := a.set_bits()
	a.merge(&a)!
	assert a.set_bits() == before_idem

	for i in u64(0) .. u64(50) {
		law_u64_key(mut key, i)
		assert ab.maybe_contains(key)
	}
}

fn test_law_count_min_bound_and_merge_commutativity() ! {
	seed := hash.HashSeed{
		k0: 0xa4093822299f31d0
		k1: 0x082efa98ec4e6c89
	}
	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}

	mut a := new_count_min(CountMinConfig{ width: 64, depth: 4, seed: seed })!
	defer {
		a.destroy()
	}
	mut b := new_count_min(CountMinConfig{ width: 64, depth: 4, seed: seed })!
	defer {
		b.destroy()
	}
	mut ab := new_count_min(CountMinConfig{ width: 64, depth: 4, seed: seed })!
	defer {
		ab.destroy()
	}
	mut ba := new_count_min(CountMinConfig{ width: 64, depth: 4, seed: seed })!
	defer {
		ba.destroy()
	}

	mut true_counts := []u64{len: 25}
	defer {
		unsafe { true_counts.free() }
	}
	for i in 0 .. 25 {
		c1 := u64((i * 7 + 3) % 19 + 1)
		c2 := u64((i * 11 + 5) % 23 + 1)
		true_counts[i] = c1 + c2
		law_u64_key(mut key, u64(i))
		a.add(key, c1)!
		ab.add(key, c1)!
		b.add(key, c2)!
		ba.add(key, c2)!
	}
	ab.merge(&b)!
	ba.merge(&a)!
	assert ab.total_count() == ba.total_count()

	for i in 0 .. 25 {
		law_u64_key(mut key, u64(i))
		est_ab := ab.estimate(key)
		est_ba := ba.estimate(key)
		assert est_ab == est_ba
		assert est_ab >= true_counts[i]
	}
}

fn test_law_hll_merge_algebra_and_envelope() ! {
	seed := hash.HashSeed{
		k0: 0x452821e638d01377
		k1: 0xbe5466cf34e90c6c
	}
	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}

	cardinalities := [50, 500, 5000]!
	for n in cardinalities {
		mut h := new_hll(HllConfig{ precision: 10, seed: seed })!
		for i in 0 .. n {
			law_u64_key(mut key, u64(i))
			h.add(key)!
		}
		est := h.estimate()
		envelope := 4.0 * 1.04 / math.sqrt(f64(h.register_count()))
		rel_err := math.abs(est - f64(n)) / f64(n)
		assert rel_err <= envelope
		h.destroy()
	}

	mut h1 := new_hll(HllConfig{ precision: 8, seed: seed })!
	defer {
		h1.destroy()
	}
	mut h2 := new_hll(HllConfig{ precision: 8, seed: seed })!
	defer {
		h2.destroy()
	}
	mut h12 := new_hll(HllConfig{ precision: 8, seed: seed })!
	defer {
		h12.destroy()
	}
	mut h21 := new_hll(HllConfig{ precision: 8, seed: seed })!
	defer {
		h21.destroy()
	}
	for i in u64(0) .. u64(100) {
		law_u64_key(mut key, i)
		h1.add(key)!
		h12.add(key)!
	}
	for i in u64(50) .. u64(150) {
		law_u64_key(mut key, i)
		h2.add(key)!
		h21.add(key)!
	}
	h12.merge(&h2)!
	h21.merge(&h1)!
	assert h12.estimate() == h21.estimate()
	before_idem := h1.estimate()
	h1.merge(&h1)!
	assert h1.estimate() == before_idem
}

fn test_law_cuckoo_zero_fn_and_rollback_identity() ! {
	seed := hash.HashSeed{
		k0: 0xc0ac29b7c97c50dd
		k1: 0x3f84d5b5b5470917
	}
	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}
	mut cf := new_cuckoo_filter(CuckooConfig{
		bucket_count:     4
		bucket_size:      2
		fingerprint_bits: 12
		max_kicks:        16
		seed:             seed
	})!
	defer {
		cf.destroy()
	}

	mut accepted := []u64{cap: 8}
	defer {
		unsafe { accepted.free() }
	}
	mut snap := []u16{len: 8}
	defer {
		unsafe { snap.free() }
	}

	for i in u64(0) .. u64(16) {
		law_u64_key(mut key, i)
		step_cuckoo_law(mut cf, key, i, mut snap, mut accepted)!
	}
	assert cf.len() == accepted.len
	for v in accepted {
		law_u64_key(mut key, v)
		assert cf.maybe_contains(key)
	}
}
