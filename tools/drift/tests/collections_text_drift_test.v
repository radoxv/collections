module main

import drift_v
import collections.text
import collections.hash
import base.errors
import x.json2

fn decode_u8_samples(any_val json2.Any) ![]u8 {
	arr := any_val as []json2.Any
	mut out := []u8{cap: arr.len}
	for item in arr {
		match item {
			i64 { out << u8(item) }
			int { out << u8(item) }
			f64 { out << u8(item) }
			else { return error('sample item is not an integer') }
		}
	}
	return out
}

fn run_text_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
	mut owns_text_out := false
	mut items_out := []json2.Any{}

	match op {
		'rope_edit_snapshot' {
			init_str := ctx.when_str(case_id, 'text_arg')!
			ins_str := ctx.when_str(case_id, 'text_extra')!
			pos := int(ctx.when_int(case_id, 'int_input')!)
			mut r := text.new_rope(text.RopeConfig{
				chunk_size: 8
				max_bytes:  64
			}, init_str)!
			defer {
				r.destroy()
			}
			mut snap := r.snapshot()!
			defer {
				snap.destroy()
			}
			int_out = i64(snap.byte_len())
			r.insert(pos, ins_str)!
			int_sec = i64(r.byte_len())
			text_out = r.to_string()!
			owns_text_out = true
		}
		'rope_mid_utf8' {
			init_str := ctx.when_str(case_id, 'text_arg')!
			pos := int(ctx.when_int(case_id, 'int_input')!)
			mut r := text.new_rope(text.RopeConfig{
				chunk_size: 8
				max_bytes:  64
			}, init_str)!
			defer {
				r.destroy()
			}
			if _ := r.insert(pos, 'x') {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(r.byte_len())
		}
		'rope_invalid_utf8' {
			samples_any := ctx.when_any(case_id, 'samples')!
			bytes := decode_u8_samples(samples_any)!
			defer {
				unsafe { bytes.free() }
			}
			bad_str := unsafe { tos(bytes.data, bytes.len) }
			if mut r := text.new_rope(text.RopeConfig{
				chunk_size: 8
				max_bytes:  64
			}, bad_str)
			{
				r.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut zv := text.Rope{}
			if _ := zv.insert(0, 'a') {
			} else {
				zcode := errors.code_of(err)
				errors.destroy_error(err)
				bool_out = zcode == text.err_uninitialized
			}
			zv.destroy()
		}
		'rope_max_bytes' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			init_str := ctx.when_str(case_id, 'text_arg')!
			extra_str := ctx.when_str(case_id, 'text_extra')!
			mut r := text.new_rope(text.RopeConfig{
				chunk_size: 8
				max_bytes:  lim
			}, init_str)!
			defer {
				r.destroy()
			}
			if _ := r.insert(init_str.len, extra_str) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(r.byte_len())
		}
		'rope_slice_into_small' {
			init_str := ctx.when_str(case_id, 'text_arg')!
			out_len := int(ctx.when_int(case_id, 'int_input')!)
			mut r := text.new_rope(text.RopeConfig{
				chunk_size: 8
				max_bytes:  64
			}, init_str)!
			defer {
				r.destroy()
			}
			mut out := []u8{len: out_len, init: 7}
			defer {
				unsafe { out.free() }
			}
			if _ := r.slice_into(0, init_str.len, mut out) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			items_out = []json2.Any{cap: out.len}
			for b in out {
				items_out << json2.Any(i64(b))
			}
		}
		'text_index_line_at' {
			content := ctx.when_str(case_id, 'text_arg')!
			off := int(ctx.when_int(case_id, 'int_input')!)
			mut ti := text.new_text_index(content)!
			defer {
				ti.destroy()
			}
			pos := ti.line_at(off)!
			int_out = i64(pos.line)
			int_sec = i64(pos.col_bytes)
			int_ter = i64(pos.col_runes)
			br := ti.line_bounds(1)!
			bool_out = br.start == 3 && br.end == 8
			peof := ti.line_at(ti.byte_len())!
			bool_sec = peof.line == 2 && peof.col_bytes == 3 && peof.col_runes == 3
		}
		'interner_cross_store' {
			word := ctx.when_str(case_id, 'text_arg')!
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			seed := hash.HashSeed{
				k0: 11
				k1: 22
			}
			mut it_a := text.new_interner(text.InternerConfig{
				max_symbols: lim
				max_bytes:   64
				seed:        seed
			})!
			defer {
				it_a.destroy()
			}
			mut it_b := text.new_interner(text.InternerConfig{
				max_symbols: lim
				max_bytes:   64
				seed:        seed
			})!
			defer {
				it_b.destroy()
			}
			id1 := it_a.intern(word)!
			id2 := it_a.intern(word)!
			bool_out = id1.equals(id2)
			int_out = i64(it_a.len())
			if _ := it_b.resolve(id1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'interner_limit' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			w1 := ctx.when_str(case_id, 'text_arg')!
			w2 := ctx.when_str(case_id, 'text_extra')!
			seed := hash.HashSeed{
				k0: 11
				k1: 22
			}
			mut it := text.new_interner(text.InternerConfig{
				max_symbols: 8
				max_bytes:   lim
				seed:        seed
			})!
			defer {
				it.destroy()
			}
			_ = it.intern(w1)!
			if _ := it.intern(w2) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(it.len())
			int_sec = i64(it.used_bytes())
		}
		'gap_buffer_edit' {
			init_str := ctx.when_str(case_id, 'text_arg')!
			ins_str := ctx.when_str(case_id, 'text_extra')!
			cur := int(ctx.when_int(case_id, 'int_input')!)
			mut g := text.new_gap_buffer(text.GapBufferConfig{
				initial_cap: 4
				max_bytes:   32
			})!
			defer {
				g.destroy()
			}
			g.insert(init_str)!
			g.move_cursor(cur)!
			g.insert(ins_str)!
			int_out = i64(g.byte_len())
			int_sec = i64(g.cursor())
			text_out = g.to_string()!
			owns_text_out = true
		}
		'gap_buffer_delete_mid_utf8' {
			init_str := ctx.when_str(case_id, 'text_arg')!
			cur := int(ctx.when_int(case_id, 'int_input')!)
			del_cnt := int(ctx.when_int(case_id, 'int_arg')!)
			mut g := text.new_gap_buffer(text.GapBufferConfig{
				initial_cap: 4
				max_bytes:   32
			})!
			defer {
				g.destroy()
			}
			g.insert(init_str)!
			g.move_cursor(cur)!
			if _ := g.delete_before(del_cnt) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(g.byte_len())
			int_sec = i64(g.cursor())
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
			if owns_text_out && text_out != '' {
				text_out.free()
			}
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

fn test_collections_text_contract() ! {
	cases := [
		'rope-insert-and-snapshot-isolation',
		'rope-mid-codepoint-offset-rejected',
		'rope-invalid-utf8-and-zero-value-rejected',
		'rope-max-bytes-rejected-atomically',
		'rope-slice-into-buffer-too-small-atomic',
		'text-index-multibyte-line-at-and-line-bounds',
		'interner-dedup-and-cross-store-rejected',
		'interner-byte-ceiling-rejected-atomically',
		'gap-buffer-cursor-utf8-roundtrip',
		'gap-buffer-delete-mid-codepoint-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-text'
		test:     'tools.drift.tests.collections_text_drift_test#test_collections_text_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_text_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
