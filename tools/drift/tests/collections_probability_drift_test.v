module main

import drift_v
import collections.probability
import collections.hash
import base.errors
import math
import x.json2

fn decode_u64_samples(any_val json2.Any) ![]u64 {
	arr := any_val as []json2.Any
	mut out := []u64{cap: arr.len}
	for item in arr {
		match item {
			i64 { out << u64(item) }
			int { out << u64(item) }
			f64 { out << u64(item) }
			else { return error('sample item is not an integer') }
		}
	}
	return out
}

fn fill_drift_key(mut buf []u8, v u64) {
	for i in 0 .. 8 {
		buf[i] = u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn drift_cuckoo_insert(mut cf probability.CuckooFilter, key []u8) !bool {
	return cf.try_insert(key)!
}

fn drift_cuckoo_slot(cf &probability.CuckooFilter, bucket int, slot int) !u16 {
	return cf.slot_fingerprint(bucket, slot)!
}

fn run_probability_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut items_out := []json2.Any{}

	seed := hash.HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	mut key := []u8{len: 8}
	defer {
		unsafe { key.free() }
	}

	match op {
		'bloom_merge' {
			bits := int(ctx.when_int(case_id, 'int_limit')!)
			hashes := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_u64_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut a := probability.new_bloom(probability.BloomConfig{
				bit_count:  bits
				hash_count: hashes
				seed:       seed
			})!
			defer {
				a.destroy()
			}
			mut b := probability.new_bloom(probability.BloomConfig{
				bit_count:  bits
				hash_count: hashes
				seed:       seed
			})!
			defer {
				b.destroy()
			}
			half := samples.len / 2
			for i, s in samples {
				fill_drift_key(mut key, s)
				if i < half {
					a.add(key)!
				} else {
					b.add(key)!
				}
			}
			a.merge(&b)!
			mut found := 0
			for s in samples {
				fill_drift_key(mut key, s)
				if a.maybe_contains(key) {
					found++
				}
			}
			bool_out = found == samples.len
			int_out = i64(found)
		}
		'bloom_bad_merge' {
			bits := int(ctx.when_int(case_id, 'int_limit')!)
			hashes := int(ctx.when_int(case_id, 'int_arg')!)
			mut a := probability.new_bloom(probability.BloomConfig{
				bit_count:  bits
				hash_count: hashes
				seed:       seed
			})!
			defer {
				a.destroy()
			}
			mut b := probability.new_bloom(probability.BloomConfig{
				bit_count:  bits
				hash_count: hashes
				seed:       hash.HashSeed{
					k0: 1
					k1: 2
				}
			})!
			defer {
				b.destroy()
			}
			if _ := a.merge(&b) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut zero_b := probability.Bloom{}
			fill_drift_key(mut key, 1)
			if _ := zero_b.add(key) {
			} else {
				bool_out = errors.code_of(err) == probability.err_uninitialized
				errors.destroy_error(err)
			}
		}
		'count_min_bound' {
			w := int(ctx.when_int(case_id, 'int_input')!)
			d := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_u64_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut a := probability.new_count_min(probability.CountMinConfig{
				width: w
				depth: d
				seed:  seed
			})!
			defer {
				a.destroy()
			}
			mut b := probability.new_count_min(probability.CountMinConfig{
				width: w
				depth: d
				seed:  seed
			})!
			defer {
				b.destroy()
			}
			for i, cnt in samples {
				fill_drift_key(mut key, u64(i + 1))
				if i < 2 {
					a.add(key, cnt)!
				} else {
					b.add(key, cnt)!
				}
			}
			a.merge(&b)!
			mut all_ge := true
			for i, cnt in samples {
				fill_drift_key(mut key, u64(i + 1))
				if a.estimate(key) < cnt {
					all_ge = false
				}
			}
			bool_out = all_ge
			int_out = i64(a.total_count())
		}
		'count_min_saturate' {
			w := int(ctx.when_int(case_id, 'int_input')!)
			d := int(ctx.when_int(case_id, 'int_arg')!)
			mut cm := probability.new_count_min(probability.CountMinConfig{
				width: w
				depth: d
				seed:  seed
			})!
			defer {
				cm.destroy()
			}
			fill_drift_key(mut key, 77)
			cm.add(key, max_u64 - u64(1))!
			cm.add(key, 2)!
			bool_out = cm.estimate(key) == max_u64
			bool_sec = cm.total_count() == max_u64
		}
		'count_min_bad_merge' {
			w1 := int(ctx.when_int(case_id, 'int_input')!)
			w2 := int(ctx.when_int(case_id, 'int_arg')!)
			mut a := probability.new_count_min(probability.CountMinConfig{
				width: w1
				depth: 3
				seed:  seed
			})!
			defer {
				a.destroy()
			}
			mut b := probability.new_count_min(probability.CountMinConfig{
				width: w2
				depth: 3
				seed:  seed
			})!
			defer {
				b.destroy()
			}
			if _ := a.merge(&b) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'hll_invalid_precision' {
			p := u8(ctx.when_int(case_id, 'int_input')!)
			if mut h := probability.new_hll(probability.HllConfig{
				precision: p
				seed:      seed
			}) {
				h.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'hll_estimate_merge' {
			p := u8(ctx.when_int(case_id, 'int_input')!)
			n := int(ctx.when_int(case_id, 'int_limit')!)
			mut h1 := probability.new_hll(probability.HllConfig{
				precision: p
				seed:      seed
			})!
			defer {
				h1.destroy()
			}
			mut h2 := probability.new_hll(probability.HllConfig{
				precision: p
				seed:      seed
			})!
			defer {
				h2.destroy()
			}
			mut hu := probability.new_hll(probability.HllConfig{
				precision: p
				seed:      seed
			})!
			defer {
				hu.destroy()
			}
			empty_zero := h1.estimate() == 0.0
			half := n / 2
			for i in 0 .. half {
				fill_drift_key(mut key, u64(i))
				h1.add(key)!
				hu.add(key)!
			}
			for i in half .. n {
				fill_drift_key(mut key, u64(i))
				h2.add(key)!
				hu.add(key)!
			}
			h1.merge(&h2)!
			est := h1.estimate()
			bool_out = empty_zero
			envelope := 4.0 * 1.04 / math.sqrt(f64(h1.register_count()))
			bool_sec = est == hu.estimate() && math.abs(est - f64(n)) / f64(n) <= envelope
		}
		'hll_bad_merge' {
			p1 := u8(ctx.when_int(case_id, 'int_input')!)
			p2 := u8(ctx.when_int(case_id, 'int_arg')!)
			mut h1 := probability.new_hll(probability.HllConfig{
				precision: p1
				seed:      seed
			})!
			defer {
				h1.destroy()
			}
			mut h2 := probability.new_hll(probability.HllConfig{
				precision: p2
				seed:      seed
			})!
			defer {
				h2.destroy()
			}
			if _ := h1.merge(&h2) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'cuckoo_insert_remove' {
			bc := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_u64_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			rem_val := u64(ctx.when_int(case_id, 'int_arg')!)
			mut cf := probability.new_cuckoo_filter(probability.CuckooConfig{
				bucket_count:     bc
				bucket_size:      4
				fingerprint_bits: 12
				max_kicks:        16
				seed:             seed
			})!
			defer {
				cf.destroy()
			}
			for s in samples {
				fill_drift_key(mut key, s)
				_ = drift_cuckoo_insert(mut cf, key)!
			}
			fill_drift_key(mut key, rem_val)
			_ = cf.remove(key)
			int_out = i64(cf.len())
			bool_out = cf.maybe_contains(key)
			mut rest_ok := true
			for s in samples {
				if s != rem_val {
					fill_drift_key(mut key, s)
					if !cf.maybe_contains(key) {
						rest_ok = false
					}
				}
			}
			bool_sec = rest_ok
		}
		'cuckoo_saturation' {
			bc := int(ctx.when_int(case_id, 'int_limit')!)
			bs := int(ctx.when_int(case_id, 'int_arg')!)
			mut cf := probability.new_cuckoo_filter(probability.CuckooConfig{
				bucket_count:     bc
				bucket_size:      bs
				fingerprint_bits: 8
				max_kicks:        8
				seed:             seed
			})!
			defer {
				cf.destroy()
			}
			total := bc * bs
			for i in 0 .. total {
				fill_drift_key(mut key, u64(i + 1))
				_ = drift_cuckoo_insert(mut cf, key)!
			}
			mut snap := []u16{cap: total}
			defer {
				unsafe { snap.free() }
			}
			for b in 0 .. bc {
				for s in 0 .. bs {
					snap << drift_cuckoo_slot(&cf, b, s)!
				}
			}
			fill_drift_key(mut key, u64(999))
			bool_out = drift_cuckoo_insert(mut cf, key)!
			int_out = i64(cf.len())
			mut identical := true
			mut idx := 0
			for b in 0 .. bc {
				for s in 0 .. bs {
					if drift_cuckoo_slot(&cf, b, s)! != snap[idx] {
						identical = false
					}
					idx++
				}
			}
			bool_sec = identical
		}
		'binary_fuse_dedup' {
			samples := decode_u64_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut f8 := probability.new_binary_fuse8(samples, probability.BinaryFuseConfig{
				seed:              seed
				max_build_retries: 32
				duplicate_policy:  .deduplicate
			})!
			defer {
				f8.destroy()
			}
			mut f16 := probability.new_binary_fuse16(samples, probability.BinaryFuseConfig{
				seed:              seed
				max_build_retries: 32
				duplicate_policy:  .deduplicate
			})!
			defer {
				f16.destroy()
			}
			mut all8 := true
			mut all16 := true
			for s in samples {
				if !f8.maybe_contains(s) {
					all8 = false
				}
				if !f16.maybe_contains(s) {
					all16 = false
				}
			}
			bool_out = all8
			bool_sec = all16 && f8.len() == f16.len()
			int_out = i64(f8.len())
		}
		'binary_fuse_dup_reject' {
			samples := decode_u64_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			if mut bf := probability.new_binary_fuse8(samples, probability.BinaryFuseConfig{
				seed:              seed
				max_build_retries: 32
				duplicate_policy:  .reject
			})
			{
				bf.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'binary_fuse_retry_exhaust' {
			n := int(ctx.when_int(case_id, 'int_input')!)
			k0 := u64(ctx.when_int(case_id, 'int_arg')!)
			retries := int(ctx.when_int(case_id, 'int_limit')!)
			mut ckeys := []u64{cap: n}
			defer {
				unsafe { ckeys.free() }
			}
			for i in 0 .. n {
				ckeys << u64(i + 1)
			}
			cseed := hash.HashSeed{
				k0: k0
				k1: u64(0x123456789abcdef0)
			}
			if mut bf_fail := probability.new_binary_fuse8(ckeys, probability.BinaryFuseConfig{
				seed:              cseed
				max_build_retries: 1
				duplicate_policy:  .reject
			})
			{
				bf_fail.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut bf_ok := probability.new_binary_fuse8(ckeys, probability.BinaryFuseConfig{
				seed:              cseed
				max_build_retries: retries
				duplicate_policy:  .reject
			})!
			defer {
				bf_ok.destroy()
			}
			mut all_hit := true
			for k in ckeys {
				if !bf_ok.maybe_contains(k) {
					all_hit = false
				}
			}
			bool_out = all_hit
			int_out = i64(bf_ok.len())
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['int_tertiary'] = json2.Any(int_ter)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['items'] = json2.Any(items_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			if items_out.cap > 0 {
				items_out.free()
			}
			obs.free()
			if err_code != '' {
				err_code.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, []string{})
	}
}

fn test_collections_probability_contract() ! {
	cases := [
		'bloom-no-false-negatives-and-compatible-merge',
		'bloom-incompatible-seed-and-zero-value-rejected',
		'count-min-never-underestimates-and-merges',
		'count-min-u64-saturation-no-wrap',
		'count-min-incompatible-width-merge-rejected',
		'hll-invalid-precision-rejected',
		'hll-empty-zero-disjoint-merge-and-envelope',
		'hll-incompatible-precision-merge-rejected',
		'cuckoo-insert-contains-and-remove',
		'cuckoo-saturation-reverse-log-rollback',
		'binary-fuse-zero-fn-and-deduplicate',
		'binary-fuse-duplicate-rejected',
		'binary-fuse-retry-exhaustion-and-recovery',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-probability'
		test:     'tools.drift.tests.collections_probability_drift_test#test_collections_probability_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_probability_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
