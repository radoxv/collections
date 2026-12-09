module main

import drift_v
import collections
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

fn drift_try_push(mut fv collections.FixedVec[int], val int) !bool {
	return fv.try_push(val)
}

fn run_core_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut items_out := []json2.Any{}

	match op {
		'fixed_vec_full_atomic' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut fv := collections.new_fixed_vec[int](lim)!
			defer {
				fv.destroy()
			}
			for v in vals {
				if _ := fv.push(v) {
				} else {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
				}
			}
			int_out = i64(fv.len())
			items_out = []json2.Any{cap: fv.len()}
			for i in 0 .. fv.len() {
				items_out << json2.Any(i64(fv.at(i)!))
			}
		}
		'fixed_vec_try_push_swap_remove' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			idx := int(ctx.when_int(case_id, 'int_arg')!)
			extra := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut fv := collections.new_fixed_vec[int](lim)!
			defer {
				fv.destroy()
			}
			for v in vals {
				fv.push(v)!
			}
			bool_out = drift_try_push(mut fv, extra)!
			int_out = i64(fv.swap_remove(idx)!)
			items_out = []json2.Any{cap: fv.len()}
			for i in 0 .. fv.len() {
				items_out << json2.Any(i64(fv.at(i)!))
			}
		}
		'fixed_vec_zero_value' {
			val := int(ctx.when_int(case_id, 'int_input')!)
			mut fv := collections.FixedVec[int]{}
			if _ := fv.push(val) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			fv.destroy()
		}
		'small_vec_spill' {
			ic := int(ctx.when_int(case_id, 'int_input')!)
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut sv := collections.new_small_vec[int](collections.SmallVecConfig{
				inline_cap: ic
				max_cap:    mc
			})!
			defer {
				sv.destroy()
			}
			mut inline_check := false
			for i, v in vals {
				sv.push(v)!
				if i == ic - 1 {
					inline_check = sv.is_spilled()
				}
			}
			bool_out = inline_check
			int_out = i64(sv.len())
			items_out = []json2.Any{cap: sv.len()}
			for i in 0 .. sv.len() {
				items_out << json2.Any(i64(sv.at(i)!))
			}
			sv.clear()
			bool_sec = sv.is_spilled()
		}
		'small_vec_max_cap' {
			ic := int(ctx.when_int(case_id, 'int_input')!)
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut sv := collections.new_small_vec[int](collections.SmallVecConfig{
				inline_cap: ic
				max_cap:    mc
			})!
			defer {
				sv.destroy()
			}
			for v in vals {
				if _ := sv.push(v) {
				} else {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
				}
			}
			int_out = i64(sv.len())
			items_out = []json2.Any{cap: sv.len()}
			for i in 0 .. sv.len() {
				items_out << json2.Any(i64(sv.at(i)!))
			}
		}
		'small_vec_copy_into_small' {
			dst_len := int(ctx.when_int(case_id, 'int_input')!)
			fill0 := int(ctx.when_int(case_id, 'int_arg')!)
			fill1 := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut sv := collections.new_small_vec[int](collections.SmallVecConfig{
				inline_cap: 4
				max_cap:    8
			})!
			defer {
				sv.destroy()
			}
			for v in vals {
				sv.push(v)!
			}
			mut dst := []int{len: dst_len, cap: dst_len}
			defer {
				unsafe { dst.free() }
			}
			if dst_len >= 2 {
				dst[0] = fill0
				dst[1] = fill1
			}
			if _ := sv.copy_into(mut dst) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			items_out = []json2.Any{cap: dst.len}
			for v in dst {
				items_out << json2.Any(i64(v))
			}
		}
		'deque_wrap' {
			ic := int(ctx.when_int(case_id, 'int_input')!)
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			front_val := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut dq := collections.new_deque[int](collections.DequeConfig{
				initial_cap: ic
				max_cap:     mc
			})!
			defer {
				dq.destroy()
			}
			dq.push_back(vals[0])!
			dq.push_back(vals[1])!
			dq.push_back(vals[2])!
			int_out = i64(dq.pop_front() or { -1 })
			dq.push_back(vals[3])!
			dq.push_front(front_val)!
			int_sec = i64(dq.len())
			items_out = []json2.Any{cap: dq.len()}
			mut it := dq.iter()
			for {
				v := it.next() or { break }
				items_out << json2.Any(i64(v))
			}
		}
		'deque_invalid_config' {
			ic := int(ctx.when_int(case_id, 'int_input')!)
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			if mut dq := collections.new_deque[int](collections.DequeConfig{
				initial_cap: ic
				max_cap:     mc
			})
			{
				dq.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'flat_map_duplicate' {
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut fm := collections.new_flat_map[int, int](collections.FlatMapConfig{
				initial_cap: 4
				max_cap:     mc
			}, collections.compare_int)!
			defer {
				fm.destroy()
			}
			for k in vals {
				if _ := fm.insert(k, k * 10) {
				} else {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
				}
			}
			int_out = i64(fm.len())
			items_out = []json2.Any{cap: fm.len()}
			for i in 0 .. fm.len() {
				items_out << json2.Any(i64(fm.entry_at(i)!.key))
			}
		}
		'flat_map_ops' {
			mc := int(ctx.when_int(case_id, 'int_limit')!)
			target_key := int(ctx.when_int(case_id, 'int_input')!)
			new_val := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut fm := collections.new_flat_map[int, int](collections.FlatMapConfig{
				initial_cap: 4
				max_cap:     mc
			}, collections.compare_int)!
			defer {
				fm.destroy()
			}
			for k in vals {
				fm.insert(k, k * 10)!
			}
			int_out = i64(fm.replace(target_key, new_val)!)
			int_sec = i64(fm.remove(target_key) or { -1 })
			items_out = []json2.Any{cap: fm.len()}
			for i in 0 .. fm.len() {
				items_out << json2.Any(i64(fm.entry_at(i)!.key))
			}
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

fn test_collections_core_contract() ! {
	cases := [
		'fixed-vec-push-full-error-atomic',
		'fixed-vec-try-push-and-swap-remove',
		'fixed-vec-zero-value-rejected',
		'small-vec-inline-to-spill-and-clear',
		'small-vec-max-cap-rejected',
		'small-vec-copy-into-buffer-too-small-atomic',
		'deque-wrap-around-growth-and-order',
		'deque-invalid-config-rejected',
		'flat-map-sorted-and-duplicate-rejected',
		'flat-map-replace-and-remove',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-core'
		test:     'tools.drift.tests.collections_core_drift_test#test_collections_core_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_core_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
