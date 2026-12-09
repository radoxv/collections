module main

import drift_v
import collections
import collections.search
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

fn run_search_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false

	match op {
		'sorted_view_unsorted' {
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			if _ := search.new_sorted_view[int](vals, collections.compare_int) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sorted_view_bounds' {
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			key := int(ctx.when_int(case_id, 'int_input')!)
			sv := search.new_sorted_view[int](vals, collections.compare_int)!
			int_out = i64(sv.lower_bound(key))
			int_sec = i64(sv.upper_bound(key))
			int_ter = i64(sv.find(key) or { -1 })
		}
		'sorted_view_zero_value' {
			zv := search.SortedView[int]{}
			bool_out = zv.lower_bound(10) == 0
			if _ := zv.at(0) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'eytzinger_duplicates' {
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			key := int(ctx.when_int(case_id, 'int_input')!)
			missing := int(ctx.when_int(case_id, 'int_arg')!)
			mut ey := search.new_eytzinger[int](vals, collections.compare_int)!
			defer {
				ey.destroy()
			}
			int_out = i64(ey.find(key) or { -1 })
			int_sec = i64(ey.lower_bound(key))
			int_ter = i64(ey.lower_bound(missing))
			bool_out = ey.find(missing) != none
		}
		'implicit_btree_bad_block' {
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			bl := int(ctx.when_int(case_id, 'int_input')!)
			if mut bt := search.new_implicit_btree[int](vals, bl, collections.compare_int) {
				bt.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'implicit_btree_duplicates' {
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			bl := int(ctx.when_int(case_id, 'int_input')!)
			key := int(ctx.when_int(case_id, 'int_arg')!)
			missing := int(ctx.when_int(case_id, 'int_extra')!)
			mut bt := search.new_implicit_btree[int](vals, bl, collections.compare_int)!
			defer {
				bt.destroy()
			}
			int_out = i64(bt.find(key) or { -1 })
			int_sec = i64(bt.lower_bound(key))
			int_ter = i64(bt.lower_bound(missing))
			bool_out = bt.find(missing) != none
		}
		'prefix_unset_collation' {
			mut items := ['a', 'b']
			defer {
				unsafe { (&array(&items)).free() }
			}
			if mut pi := search.new_prefix_index(items, .unset) {
				pi.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'prefix_byte_lex' {
			q := ctx.when_str(case_id, 'text_arg')!
			mut items := ['APP', 'app', 'apple', 'boat']
			defer {
				unsafe { (&array(&items)).free() }
			}
			mut pi := search.new_prefix_index(items, .byte_lex)!
			defer {
				pi.destroy()
			}
			r := pi.prefix(q)!
			int_out = i64(r.start)
			int_sec = i64(r.end)
		}
		'prefix_ascii_ci' {
			q := ctx.when_str(case_id, 'text_arg')!
			mut items := ['APP', 'app', 'apple', 'boat']
			defer {
				unsafe { (&array(&items)).free() }
			}
			mut pi := search.new_prefix_index(items, .ascii_ci)!
			defer {
				pi.destroy()
			}
			r := pi.prefix(q)!
			int_out = i64(r.start)
			int_sec = i64(r.end)
		}
		'prefix_invalid_utf8' {
			samples_any := ctx.when_any(case_id, 'samples')!
			raw_ints := decode_int_samples(samples_any)!
			defer {
				unsafe { raw_ints.free() }
			}
			mut raw := []u8{cap: raw_ints.len}
			for v in raw_ints {
				raw << u8(v)
			}
			bad_str := unsafe { tos(raw.data, raw.len) }
			mut items := [bad_str]
			defer {
				unsafe {
					(&array(&items)).free()
					raw.free()
				}
			}
			if mut pi := search.new_prefix_index(items, .byte_lex) {
				pi.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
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
	obs_map['int_tertiary'] = json2.Any(int_ter)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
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

fn test_collections_search_contract() ! {
	cases := [
		'sorted-view-unsorted-input-rejected',
		'sorted-view-bounds-and-equal-range',
		'sorted-view-zero-value-rejected',
		'eytzinger-duplicate-first-index-parity',
		'implicit-btree-invalid-block-len-rejected',
		'implicit-btree-duplicate-first-index-parity',
		'prefix-index-unset-collation-rejected',
		'prefix-index-byte-lex-range',
		'prefix-index-ascii-ci-range',
		'prefix-index-invalid-utf8-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-search'
		test:     'tools.drift.tests.collections_search_drift_test#test_collections_search_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_search_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
