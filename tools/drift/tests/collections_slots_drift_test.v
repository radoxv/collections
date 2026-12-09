module main

import drift_v
import collections.slots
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

fn run_slots_case(mut ctx drift_v.DriftContext, case_id string) ! {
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

	match op {
		'slot_map_stale' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			v1 := int(ctx.when_int(case_id, 'int_input')!)
			v2 := int(ctx.when_int(case_id, 'int_arg')!)
			mut sm := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 8
				wrap_policy:    .retire_slot
			})!
			defer {
				sm.destroy()
			}
			h1 := sm.insert(v1)!
			int_out = i64(sm.remove(h1)!)
			h2 := sm.insert(v2)!
			int_sec = i64(sm.get_checked(h2)!)
			bool_out = sm.get(h1) != none
			if _ := sm.replace(h1, 7) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'slot_map_cross_store' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			v1 := int(ctx.when_int(case_id, 'int_input')!)
			mut a := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 8
				wrap_policy:    .retire_slot
			})!
			defer {
				a.destroy()
			}
			mut b := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 8
				wrap_policy:    .retire_slot
			})!
			defer {
				b.destroy()
			}
			h_a := a.insert(v1)!
			bool_out = b.contains(h_a)
			if _ := b.replace(h_a, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'slot_map_retire' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			max_gen := u32(ctx.when_int(case_id, 'int_arg')!)
			mut sm := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: max_gen
				wrap_policy:    .retire_slot
			})!
			defer {
				sm.destroy()
			}
			h := sm.insert(10)!
			_ = sm.remove(h)!
			int_out = i64(sm.retired_count())
			int_sec = i64(sm.free_count())
			if _ := sm.insert(20) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'slot_map_wrap_nonzero' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			max_gen := u32(ctx.when_int(case_id, 'int_arg')!)
			mut sm := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: max_gen
				wrap_policy:    .wrap_nonzero
			})!
			defer {
				sm.destroy()
			}
			h1 := sm.insert(10)!
			_ = sm.remove(h1)!
			h2 := sm.insert(20)!
			_ = sm.remove(h2)!
			h3 := sm.insert(30)!
			int_out = i64(h3.generation())
			int_sec = i64(sm.retired_count())
			bool_out = h3.is_valid()
		}
		'slot_map_unset_policy' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			if mut sm := slots.new_slot_map[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 4
				wrap_policy:    .unset
			}) {
				sm.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'slot_map_zero_value' {
			v := int(ctx.when_int(case_id, 'int_input')!)
			mut sm := slots.SlotMap[int]{}
			if _ := sm.insert(v) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sparse_set_bijection' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			rem_id := u32(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut ss := slots.new_sparse_set[int](slots.SparseSetConfig{
				universe: univ
				capacity: univ
			})!
			defer {
				ss.destroy()
			}
			for id_val in samples {
				ss.insert(u32(id_val), id_val * 10)!
			}
			_ = ss.remove(rem_id)!
			int_out = i64(ss.len())
			d_ids := ss.dense_ids()!
			d_vals := ss.dense_values()!
			mut intact := !ss.contains(rem_id) && d_ids.len() == ss.len()
				&& d_vals.len() == ss.len()
			items_out = []json2.Any{cap: d_ids.len()}
			for i in 0 .. d_ids.len() {
				did := d_ids.at(i)!
				dval := d_vals.at(i)!
				items_out << json2.Any(i64(did))
				if !ss.contains(did) || (ss.get(did) or { -1 }) != dval || dval != int(did) * 10 {
					intact = false
				}
			}
			bool_out = intact
		}
		'sparse_set_oob' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			oob_id := u32(ctx.when_int(case_id, 'int_input')!)
			mut ss := slots.new_sparse_set[int](slots.SparseSetConfig{
				universe: univ
				capacity: univ
			})!
			defer {
				ss.destroy()
			}
			if _ := ss.insert(oob_id, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(ss.len())
		}
		'dense_store_swap_remove' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			rem_idx := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut ds := slots.new_dense_store[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 8
				wrap_policy:    .retire_slot
			})!
			defer {
				ds.destroy()
			}
			mut hs := []slots.Handle{cap: samples.len}
			defer {
				unsafe { hs.free() }
			}
			for v in samples {
				hs << ds.insert(v)!
			}
			rh, rv := ds.swap_remove_at(rem_idx)!
			int_out = i64(rv)
			bool_out = ds.contains(hs[0])
			int_sec = i64(ds.get_checked(hs[2])!)
			bool_sec = (ds.get_checked(hs[1])! == 200) && rh.equals(hs[0])
		}
		'dense_store_swap_remove_only' {
			cap_val := int(ctx.when_int(case_id, 'int_limit')!)
			v0 := int(ctx.when_int(case_id, 'int_input')!)
			mut ds := slots.new_dense_store[int](slots.SlotMapConfig{
				capacity:       cap_val
				max_generation: 8
				wrap_policy:    .retire_slot
			})!
			defer {
				ds.destroy()
			}
			h0 := ds.insert(v0)!
			rh, rv := ds.swap_remove_at(0)!
			int_out = i64(rv)
			int_sec = i64(ds.len())
			bool_out = ds.contains(h0)
			bool_sec = rh.equals(h0)
				&& ds.len() + ds.free_count() + ds.retired_count() == ds.cap()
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

fn test_collections_slots_contract() ! {
	cases := [
		'slot-map-insert-remove-stale-rejected',
		'slot-map-cross-store-handle-rejected',
		'slot-map-retire-slot-at-max-gen-1',
		'slot-map-wrap-nonzero-policy-reuses',
		'slot-map-unset-policy-rejected',
		'slot-map-zero-value-rejected',
		'sparse-set-swap-remove-preserves-bijection',
		'sparse-set-out-of-universe-rejected',
		'dense-store-swap-remove-first-remaps',
		'dense-store-swap-remove-only-element',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-slots'
		test:     'tools.drift.tests.collections_slots_drift_test#test_collections_slots_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_slots_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
