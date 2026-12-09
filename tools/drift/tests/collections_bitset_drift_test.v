module main

import drift_v
import collections.bitset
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

fn run_bitset_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'bitset_bounds' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			oob := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut bs := bitset.new_bit_set(univ)!
			defer {
				bs.destroy()
			}
			for s in samples {
				bs.set(s)!
			}
			if _ := bs.set(oob) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(bs.count())
			items_out = []json2.Any{cap: int(int_out)}
			mut it := bs.iter()
			for {
				idx := it.next() or { break }
				items_out << json2.Any(i64(idx))
			}
		}
		'bitset_mismatch' {
			u1 := int(ctx.when_int(case_id, 'int_input')!)
			u2 := int(ctx.when_int(case_id, 'int_arg')!)
			mut a := bitset.new_bit_set(u1)!
			defer {
				a.destroy()
			}
			mut b := bitset.new_bit_set(u2)!
			defer {
				b.destroy()
			}
			if mut c := a.intersection(&b) {
				c.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'bitset_zero_value' {
			idx := int(ctx.when_int(case_id, 'int_input')!)
			mut bs := bitset.BitSet{}
			if _ := bs.set(idx) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'bitset_algebra' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			extra_b := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut a := bitset.new_bit_set(univ)!
			defer {
				a.destroy()
			}
			mut b := bitset.new_bit_set(univ)!
			defer {
				b.destroy()
			}
			for s in samples {
				a.set(s)!
			}
			b.set(samples[1])!
			b.set(samples[2])!
			b.set(extra_b)!
			mut inter := a.intersection(&b)!
			defer {
				inter.destroy()
			}
			mut uni := a.union_with(&b)!
			defer {
				uni.destroy()
			}
			mut diff := a.difference(&b)!
			defer {
				diff.destroy()
			}
			int_out = i64(inter.count())
			int_sec = i64(uni.count())
			int_ter = i64(diff.count())
			items_out = []json2.Any{cap: int(int_out)}
			mut it := inter.iter()
			for {
				idx := it.next() or { break }
				items_out << json2.Any(i64(idx))
			}
		}
		'bitmap_canonical' {
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			n := int(ctx.when_int(case_id, 'int_input')!)
			mut bm := bitset.new_bitmap(bitset.BitmapConfig{ max_containers: max_c })!
			defer {
				bm.destroy()
			}
			for i in 0 .. n {
				_ = bm.add(u32(i))!
			}
			int_out = i64(bm.cardinality())
			bool_out = bm.is_canonical()
			_ = bm.remove(u32(n - 1))!
			int_sec = i64(bm.cardinality())
			bool_sec = bm.is_canonical()
		}
		'bitmap_max_containers' {
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			first_id := u32(ctx.when_int(case_id, 'int_input')!)
			second_id := u32(ctx.when_int(case_id, 'int_arg')!)
			mut bm := bitset.new_bitmap(bitset.BitmapConfig{ max_containers: max_c })!
			defer {
				bm.destroy()
			}
			_ = bm.add(first_id)!
			if _ := bm.add(second_id) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(bm.cardinality())
		}
		'bitmap_set_ops' {
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			extra_b := u32(ctx.when_int(case_id, 'int_extra')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut a := bitset.new_bitmap(bitset.BitmapConfig{ max_containers: max_c })!
			defer {
				a.destroy()
			}
			mut b := bitset.new_bitmap(bitset.BitmapConfig{ max_containers: max_c })!
			defer {
				b.destroy()
			}
			for s in samples {
				_ = a.add(u32(s))!
			}
			_ = b.add(u32(samples[1]))!
			_ = b.add(u32(samples[2]))!
			_ = b.add(extra_b)!

			mut inter := a.intersection(&b)!
			defer {
				inter.destroy()
			}
			mut uni := a.union_with(&b)!
			defer {
				uni.destroy()
			}
			mut diff := a.difference(&b)!
			defer {
				diff.destroy()
			}
			int_out = i64(inter.cardinality())
			int_sec = i64(uni.cardinality())
			int_ter = i64(diff.cardinality())
			items_out = []json2.Any{cap: int(int_out)}
			mut it := inter.iter()
			for {
				val := it.next() or { break }
				items_out << json2.Any(i64(val))
			}
		}
		'rank_index_bounds' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			oob := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut bs := bitset.new_bit_set(univ)!
			defer {
				bs.destroy()
			}
			for s in samples {
				bs.set(s)!
			}
			mut rk := bitset.new_rank_index(&bs)!
			defer {
				rk.destroy()
			}
			int_out = i64(rk.rank(univ - 1)!)
			int_sec = i64(rk.rank(univ)!)
			if _ := rk.rank(oob) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'select_index' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			oob_k := int(ctx.when_int(case_id, 'int_arg')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut bs := bitset.new_bit_set(univ)!
			defer {
				bs.destroy()
			}
			for s in samples {
				bs.set(s)!
			}
			mut sel := bitset.new_select_index(&bs)!
			defer {
				sel.destroy()
			}
			int_out = i64(sel.select(1) or { return error('select(1) returned none') })
			bool_out = sel.select(oob_k) != none
			items_out = []json2.Any{cap: samples.len}
			for k in 0 .. samples.len {
				items_out << json2.Any(i64(sel.select(k) or {
					return error('select(k) returned none')
				}))
			}
		}
		'rank_select_after_destroy' {
			univ := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut bs := bitset.new_bit_set(univ)!
			for s in samples {
				bs.set(s)!
			}
			mut rk := bitset.new_rank_index(&bs)!
			defer {
				rk.destroy()
			}
			mut sel := bitset.new_select_index(&bs)!
			defer {
				sel.destroy()
			}
			bs.destroy()

			int_out = i64(rk.total_ones())
			mut all_ok := true
			for k in 0 .. samples.len {
				idx := sel.select(k) or {
					all_ok = false
					break
				}
				if idx != samples[k] || rk.rank(idx)! != k {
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

fn test_collections_bitset_contract() ! {
	cases := [
		'bitset-bounds-and-trailing-mask',
		'bitset-universe-mismatch-rejected',
		'bitset-zero-value-rejected',
		'bitset-set-algebra-exact-members',
		'bitmap-roaring-canonical-promotion-and-demotion',
		'bitmap-max-containers-rejected',
		'bitmap-set-operations-multi-container',
		'rank-index-half-open-and-oob',
		'select-index-kth-and-none',
		'rank-select-survives-source-destroy',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-bitset'
		test:     'tools.drift.tests.collections_bitset_drift_test#test_collections_bitset_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_bitset_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
