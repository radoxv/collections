module main

import drift_v
import collections.persistent
import collections.hash
import base.errors
import x.json2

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

fn run_persistent_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		k0: 1
		k1: 2
	}

	match op {
		'pmap_with' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut m0 := persistent.new_map[u64, int](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				m0.destroy()
			}
			mut m1 := m0.with(u64(vals[0]), vals[0] * 10)!
			defer {
				m1.destroy()
			}
			mut m2 := m1.with(u64(vals[1]), vals[1] * 10)!
			defer {
				m2.destroy()
			}
			mut m3 := m2.with(u64(vals[2]), vals[2] * 10)!
			defer {
				m3.destroy()
			}
			int_out = i64(m2.len())
			int_sec = i64(m3.len())
			bool_out = m2.contains(u64(vals[2]))
			bool_sec = m3.contains(u64(vals[2]))
		}
		'pmap_without' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			rm_k := u64(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut m := persistent.new_map[u64, int](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			for x in vals {
				next := m.with(u64(x), x * 10)!
				m.destroy()
				m = next
			}
			defer {
				m.destroy()
			}
			mut m2 := m.without(rm_k)!
			defer {
				m2.destroy()
			}
			int_out = i64(m.len())
			int_sec = i64(m2.len())
			bool_out = m.contains(rm_k)
			bool_sec = m2.contains(rm_k)
		}
		'pmap_reverse_destroy' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut m0 := persistent.new_map[u64, int](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			mut m1 := m0.with(u64(vals[0]), vals[0] * 10)!
			mut m2 := m1.with(u64(vals[1]), vals[1] * 10)!
			mut m3 := m2.with(u64(vals[2]), vals[2] * 10)!
			mut m4 := m3.with(u64(vals[3]), vals[3] * 10)!
			m0.destroy()
			m1.destroy()
			m2.destroy()
			m3.destroy()
			defer {
				m4.destroy()
			}
			int_out = i64(m4.len())
			mut all_ok := true
			for x in vals {
				if (m4.get(u64(x)) or { -1 }) != x * 10 {
					all_ok = false
				}
			}
			bool_out = all_ok
		}
		'pvec_immutability' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			rep_val := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut v1 := persistent.new_vector[int](persistent.PersistentVectorConfig{
				max_entries: lim
			})!
			for x in vals {
				next := v1.append(x)!
				v1.destroy()
				v1 = next
			}
			defer {
				v1.destroy()
			}
			mut v2 := v1.with_at(1, rep_val)!
			defer {
				v2.destroy()
			}
			mut v3 := v2.pop()!
			defer {
				v3.destroy()
			}
			int_out = i64(v1.at(1)!)
			int_sec = i64(v2.at(1)!)
			int_ter = i64(v3.len())
			items_out = []json2.Any{cap: v2.len()}
			for i in 0 .. v2.len() {
				items_out << json2.Any(i64(v2.at(i)!))
			}
		}
		'pvec_oob' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			oob_idx := int(ctx.when_int(case_id, 'int_input')!)
			mut v0 := persistent.new_vector[int](persistent.PersistentVectorConfig{
				max_entries: lim
			})!
			mut v1 := v0.append(10)!
			v0.destroy()
			mut v2 := v1.append(20)!
			v1.destroy()
			defer {
				v2.destroy()
			}
			if mut v_bad := v2.with_at(oob_idx, 1) {
				v_bad.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(v2.len())
			mut zero_v := persistent.PersistentVector[int]{}
			if mut zv := zero_v.append(1) {
				zv.destroy()
			} else {
				bool_out = errors.code_of(err) == persistent.err_uninitialized
				errors.destroy_error(err)
			}
		}
		'pvec_pop_empty' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			mut v := persistent.new_vector[int](persistent.PersistentVectorConfig{
				max_entries: lim
			})!
			defer {
				v.destroy()
			}
			if mut popped := v.pop() {
				popped.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'pset_immutability' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			rm_v := u64(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut s1 := persistent.new_set[u64](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			for x in vals {
				next := s1.with(u64(x))!
				s1.destroy()
				s1 = next
			}
			defer {
				s1.destroy()
			}
			mut s2 := s1.without(rm_v)!
			defer {
				s2.destroy()
			}
			int_out = i64(s1.len())
			int_sec = i64(s2.len())
			bool_out = s1.contains(rm_v)
			bool_sec = s2.contains(rm_v)
		}
		'tvec_freeze' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut v := persistent.new_vector[int](persistent.PersistentVectorConfig{
				max_entries: lim
			})!
			defer {
				v.destroy()
			}
			mut tv := v.as_transient()!
			defer {
				tv.destroy()
			}
			for x in vals {
				tv.append(x)!
			}
			mut snap := tv.freeze()!
			defer {
				snap.destroy()
			}
			int_out = i64(snap.len())
			items_out = []json2.Any{cap: snap.len()}
			for i in 0 .. snap.len() {
				items_out << json2.Any(i64(snap.at(i)!))
			}
			if _ := tv.append(99) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'tmap_freeze' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut m := persistent.new_map[u64, int](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				m.destroy()
			}
			mut tm := m.as_transient()!
			defer {
				tm.destroy()
			}
			for x in vals {
				tm.set(u64(x), x * 10)!
			}
			mut snap := tm.freeze()!
			defer {
				snap.destroy()
			}
			int_out = i64(snap.len())
			mut all_ok := true
			for x in vals {
				if (snap.get(u64(x)) or { -1 }) != x * 10 {
					all_ok = false
				}
			}
			bool_out = all_ok
			if mut dup := tm.freeze() {
				dup.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'pmap_max_entries' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut m := persistent.new_map[u64, int](persistent.PersistentMapConfig{
				max_entries: lim
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			for i in 0 .. lim {
				next := m.with(u64(vals[i]), vals[i] * 10)!
				m.destroy()
				m = next
			}
			defer {
				m.destroy()
			}
			if mut bad := m.with(u64(vals[lim]), vals[lim] * 10) {
				bad.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(m.len())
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

fn test_collections_persistent_contract() ! {
	cases := [
		'persistent-map-with-preserves-prior-snapshot',
		'persistent-map-without-preserves-prior-snapshot',
		'persistent-map-reverse-order-destroy-safety',
		'persistent-vector-append-with-at-pop-immutability',
		'persistent-vector-oob-and-zero-value-rejected',
		'persistent-vector-pop-empty-rejected',
		'persistent-set-with-and-without-immutability',
		'transient-vector-freeze-and-post-freeze-rejected',
		'transient-map-freeze-and-post-freeze-rejected',
		'persistent-map-max-entries-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-persistent'
		test:     'tools.drift.tests.collections_persistent_drift_test#test_collections_persistent_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_persistent_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
