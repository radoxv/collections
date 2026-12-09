module main

import drift_v
import collections.hash
import base.errors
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

fn decode_int_samples(any_val json2.Any) ![]int {
	arr := any_val as []json2.Any
	mut out := []int{cap: arr.len}
	for item in arr {
		match item {
			i64 { out << int(item) }
			int { out << item }
			f64 { out << int(item) }
			else { return error('sample item is not an integer') }
		}
	}
	return out
}

fn const_drift_hash(_ hash.HashBuilder, _ u64) u64 {
	return u64(0x12345678)
}

fn format_hex_u64(v u64) string {
	digits := '0123456789abcdef'
	mut buf := []u8{len: 16}
	for i in 0 .. 16 {
		shift := u64((15 - i) * 4)
		buf[i] = digits[int((v >> shift) & u64(0xf))]
	}
	return buf.bytestr()
}

fn run_hash_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut text_out := ''
	mut items_out := []json2.Any{}

	seed := hash.HashSeed{
		k0: 1
		k1: 2
	}

	match op {
		'hash_builder_siphash_vector' {
			n := int(ctx.when_int(case_id, 'int_input')!)
			hb := hash.new_hash_builder(hash.HashSeed{
				k0: u64(0x0706050403020100)
				k1: u64(0x0f0e0d0c0b0a0908)
			})
			mut msg := []u8{cap: n}
			defer {
				unsafe { msg.free() }
			}
			for i in 0 .. n {
				msg << u8(i)
			}
			digest := hb.hash_bytes(msg)
			text_out = format_hex_u64(digest)
			bool_out = digest == u64(0xa129ca6149be45e5)
			hb2 := hash.new_hash_builder(hash.HashSeed{
				k0: u64(0x0706050403020101)
				k1: u64(0x0f0e0d0c0b0a0908)
			})
			bool_sec = hb2.hash_bytes(msg) != digest
		}
		'hash_map_duplicate' {
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			key := u64(ctx.when_int(case_id, 'int_input')!)
			v1 := int(ctx.when_int(case_id, 'int_arg')!)
			v2 := int(ctx.when_int(case_id, 'int_extra')!)
			mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  8
				max_cap:      max_c
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				hm.destroy()
			}
			hm.insert(key, v1)!
			if _ := hm.insert(key, v2) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(hm.get(key) or { -1 })
			int_sec = i64(hm.len())
		}
		'hash_map_replace_missing' {
			cap_c := int(ctx.when_int(case_id, 'int_limit')!)
			key := u64(ctx.when_int(case_id, 'int_input')!)
			missing_key := u64(ctx.when_int(case_id, 'int_arg')!)
			v2 := int(ctx.when_int(case_id, 'int_extra')!)
			mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  cap_c
				max_cap:      cap_c
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				hm.destroy()
			}
			hm.set(key, 100)!
			hm.set(key, v2)!
			if _ := hm.replace(missing_key, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(hm.get(key) or { -1 })
			int_sec = i64(hm.len())
		}
		'hash_map_tombstone_cap' {
			cap_c := int(ctx.when_int(case_id, 'int_limit')!)
			load_n := int(ctx.when_int(case_id, 'int_input')!)
			load_d := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_u64_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  cap_c
				max_cap:      cap_c
				max_load_num: load_n
				max_load_den: load_d
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				hm.destroy()
			}
			hm.insert(vals[0], 10)!
			hm.insert(vals[1], 20)!
			hm.insert(vals[2], 30)!
			_ = hm.remove(vals[1])
			hm.insert(vals[3], 40)!
			bool_out = hm.tombstone_count() == 0
			if _ := hm.insert(vals[4], 50) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(hm.len())
		}
		'hash_map_invalid_config' {
			bad_cap := int(ctx.when_int(case_id, 'int_input')!)
			bad_load := int(ctx.when_int(case_id, 'int_arg')!)
			if mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  bad_cap
				max_cap:      16
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64) {
				hm.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			if mut hm2 := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  4
				max_cap:      8
				max_load_num: bad_load
				max_load_den: bad_load
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64) {
				hm2.destroy()
			} else {
				bool_out = errors.code_of(err) == hash.err_invalid_config
				errors.destroy_error(err)
			}
		}
		'hash_map_zero_value' {
			key := u64(ctx.when_int(case_id, 'int_input')!)
			mut hm := hash.HashMap[u64, int]{}
			if _ := hm.insert(key, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'hash_set_ops' {
			cap_c := int(ctx.when_int(case_id, 'int_limit')!)
			rem_v := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut hs := hash.new_hash_set[int](hash.HashMapConfig{
				initial_cap:  cap_c
				max_cap:      cap_c
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, hash.hash_int_key, hash.eq_int)!
			defer {
				hs.destroy()
			}
			_ = hs.insert(vals[0])!
			_ = hs.insert(vals[1])!
			_ = hs.insert(vals[2])!
			bool_out = hs.insert(vals[3])!
			bool_sec = hs.remove(rem_v)
			int_out = i64(hs.len())
		}
		'robin_hood_collision_delete' {
			cap_c := int(ctx.when_int(case_id, 'int_limit')!)
			rem_k := u64(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_u64_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut rh := hash.new_robin_hood_map[u64, int](hash.HashMapConfig{
				initial_cap:  cap_c
				max_cap:      cap_c
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, const_drift_hash, hash.eq_u64)!
			defer {
				rh.destroy()
			}
			for v in vals {
				rh.insert(v, int(v * 10))!
			}
			_ = rh.remove(rem_k)
			int_out = i64(rh.len())
			bool_out = rh.contains(rem_k)
			mut all_ok := true
			for v in vals {
				if v != rem_k && !rh.contains(v) {
					all_ok = false
				}
			}
			bool_sec = all_ok
		}
		'robin_hood_full' {
			cap_c := int(ctx.when_int(case_id, 'int_limit')!)
			load_n := int(ctx.when_int(case_id, 'int_input')!)
			load_d := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_u64_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut rh := hash.new_robin_hood_map[u64, int](hash.HashMapConfig{
				initial_cap:  cap_c
				max_cap:      cap_c
				max_load_num: load_n
				max_load_den: load_d
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				rh.destroy()
			}
			for i in 0 .. vals.len - 1 {
				rh.insert(vals[i], int(vals[i]))!
			}
			if _ := rh.insert(vals[vals.len - 1], int(vals[vals.len - 1])) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(rh.len())
		}
		'hash_map_rehash' {
			init_c := int(ctx.when_int(case_id, 'int_input')!)
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_u64_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
				initial_cap:  init_c
				max_cap:      max_c
				max_load_num: 3
				max_load_den: 4
				seed:         seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				hm.destroy()
			}
			for v in vals {
				hm.insert(v, int(v * 10))!
			}
			int_out = i64(hm.len())
			int_sec = i64(hm.cap())
			mut all_ok := true
			for v in vals {
				if (hm.get(v) or { -1 }) != int(v * 10) {
					all_ok = false
				}
			}
			bool_out = all_ok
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
	obs_map['text_output'] = json2.Any(text_out)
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
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, []string{})
	}
}

fn test_collections_hash_contract() ! {
	cases := [
		'hash-builder-siphash24-reference-vector',
		'hash-map-insert-duplicate-rejected',
		'hash-map-set-upsert-and-replace-missing',
		'hash-map-tombstone-reuse-and-max-cap',
		'hash-map-non-power-of-two-and-bad-load-rejected',
		'hash-map-zero-value-rejected',
		'hash-set-insert-contains-remove',
		'robin-hood-constant-hash-backward-shift-delete',
		'robin-hood-full-rejected-atomically',
		'hash-map-rehash-preserves-all-entries',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-hash'
		test:     'tools.drift.tests.collections_hash_drift_test#test_collections_hash_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_hash_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
