module main

import drift_v
import collections
import collections.tree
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

fn run_tree_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false
	mut items_out := []json2.Any{}

	match op {
		'btree_range' {
			ord := int(ctx.when_int(case_id, 'int_input')!)
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			lo := int(ctx.when_int(case_id, 'int_arg')!)
			hi := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut bt := tree.new_btree[int, int](tree.BTreeConfig{
				order:       ord
				max_entries: max_e
			}, collections.compare_int)!
			defer {
				bt.destroy()
			}
			for v in vals {
				bt.insert(v, v)!
			}
			_ = bt.remove(70)
			int_out = i64(bt.len())
			mut out := []tree.TreeEntry[int, int]{len: 16}
			defer {
				unsafe { out.free() }
			}
			cnt := bt.range_into(lo, hi, mut out)!
			items_out = []json2.Any{cap: cnt}
			for i in 0 .. cnt {
				items_out << json2.Any(i64(out[i].key))
			}
		}
		'btree_range_into_small' {
			ord := int(ctx.when_int(case_id, 'int_input')!)
			out_len := int(ctx.when_int(case_id, 'int_arg')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut bt := tree.new_btree[int, int](tree.BTreeConfig{
				order:       ord
				max_entries: 16
			}, collections.compare_int)!
			defer {
				bt.destroy()
			}
			for v in vals {
				bt.insert(v, v)!
			}
			mut out := []tree.TreeEntry[int, int]{len: out_len, init: tree.TreeEntry[int, int]{
				key:   99
				value: 99
			}}
			defer {
				unsafe { out.free() }
			}
			if _ := bt.range_into(10, 40, mut out) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			items_out = []json2.Any{cap: out_len}
			for e in out {
				items_out << json2.Any(i64(e.key))
			}
		}
		'btree_iter_invalidated' {
			ord := int(ctx.when_int(case_id, 'int_input')!)
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			ins_val := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut bt := tree.new_btree[int, int](tree.BTreeConfig{
				order:       ord
				max_entries: max_e
			}, collections.compare_int)!
			defer {
				bt.destroy()
			}
			for v in vals {
				bt.insert(v, v)!
			}
			mut it := bt.range_iter(0, 100)!
			defer {
				it.destroy()
			}
			first, has_first := it.next()!
			if has_first {
				int_out = i64(first.key)
			}
			bt.insert(ins_val, ins_val)!
			if _, _ := it.next() {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'btree_invalid_range' {
			lo := int(ctx.when_int(case_id, 'int_input')!)
			hi := int(ctx.when_int(case_id, 'int_arg')!)
			mut bt := tree.new_btree[int, int](tree.BTreeConfig{
				order:       2
				max_entries: 8
			}, collections.compare_int)!
			defer {
				bt.destroy()
			}
			mut out := []tree.TreeEntry[int, int]{}
			defer {
				unsafe { out.free() }
			}
			if _ := bt.range_into(lo, hi, mut out) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut zv := tree.BTree[int, int]{}
			if _ := zv.insert(1, 1) {
			} else {
				bool_out = errors.code_of(err) == tree.err_uninitialized
				errors.destroy_error(err)
			}
		}
		'radix_longest_prefix' {
			query := ctx.when_str(case_id, 'text_arg')!
			mut rt := tree.new_radix_tree[int](tree.RadixConfig{
				max_entries:   16
				max_key_bytes: 64
			})!
			defer {
				rt.destroy()
			}
			rt.insert('/', 10)!
			rt.insert('/api/v1', 100)!
			rt.insert('/api/v1/users', 200)!
			if m := rt.longest_prefix(query) {
				int_out = i64(m.matched_len)
				int_sec = i64(m.value)
			}
			int_ter = i64(rt.len())
		}
		'radix_remove' {
			query := ctx.when_str(case_id, 'text_arg')!
			mut rt := tree.new_radix_tree[int](tree.RadixConfig{
				max_entries:   16
				max_key_bytes: 64
			})!
			defer {
				rt.destroy()
			}
			rt.insert('/', 10)!
			rt.insert('/api/v1', 100)!
			rt.insert('/api/v1/users', 200)!
			_ = rt.remove('/api/v1/users')
			if m := rt.longest_prefix(query) {
				int_out = i64(m.matched_len)
				int_sec = i64(m.value)
			}
			int_ter = i64(rt.len())
		}
		'interval_invalid' {
			s := ctx.when_int(case_id, 'int_input')!
			e := ctx.when_int(case_id, 'int_arg')!
			mut ivt := tree.new_interval_tree[int](tree.IntervalTreeConfig{
				max_entries: 8
			})!
			defer {
				ivt.destroy()
			}
			if _ := ivt.insert(tree.Interval{ start: s, end: e }, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'interval_overlap_remove' {
			qs := ctx.when_int(case_id, 'int_input')!
			qe := ctx.when_int(case_id, 'int_arg')!
			mut ivt := tree.new_interval_tree[int](tree.IntervalTreeConfig{
				max_entries: 16
			})!
			defer {
				ivt.destroy()
			}
			id1 := ivt.insert(tree.Interval{ start: 10, end: 20 }, 1)!
			_ = ivt.insert(tree.Interval{ start: 10, end: 20 }, 2)!
			_ = ivt.insert(tree.Interval{ start: 20, end: 30 }, 3)!
			q := tree.Interval{
				start: qs
				end:   qe
			}
			int_out = i64(ivt.overlap_count(q)!)
			_ = ivt.remove(id1)!
			mut out := []tree.IntervalEntry[int]{len: 4}
			defer {
				unsafe { out.free() }
			}
			cnt := ivt.overlap_into(q, mut out)!
			int_sec = i64(cnt)
			items_out = []json2.Any{cap: cnt}
			for i in 0 .. cnt {
				items_out << json2.Any(i64(out[i].value))
			}
			if _ := ivt.remove(id1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'heap_ops' {
			max_c := int(ctx.when_int(case_id, 'int_limit')!)
			rep_val := int(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_int_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut hp := tree.new_heap[int](tree.HeapConfig{
				initial_cap: 2
				max_cap:     max_c
			}, collections.compare_int)!
			defer {
				hp.destroy()
			}
			for v in vals {
				if _ := hp.push(v) {
				} else {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
				}
			}
			old_top := hp.replace_top(rep_val)!
			int_out = i64(old_top)
			items_out = []json2.Any{cap: max_c}
			for {
				v := hp.pop() or { break }
				items_out << json2.Any(i64(v))
			}
		}
		'heap_replace_empty' {
			val := int(ctx.when_int(case_id, 'int_input')!)
			mut hp := tree.new_heap[int](tree.HeapConfig{
				initial_cap: 2
				max_cap:     4
			}, collections.compare_int)!
			defer {
				hp.destroy()
			}
			if _ := hp.replace_top(val) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'radix_cursor_prune' {
			shared_pref := ctx.when_str(case_id, 'text_arg')!
			branch_tail := ctx.when_str(case_id, 'text_extra')!
			mut rt := tree.new_radix_tree[int](tree.RadixConfig{
				max_entries:   16
				max_key_bytes: 64
			})!
			defer {
				rt.destroy()
			}
			rt.insert('/api/v1', 100)!
			rt.insert('/api/v1/users', 200)!
			rt.insert('/api/v2/items', 300)!

			mut cur := rt.cursor()!
			// Step 1 byte mid-edge into '/api/v' -> not at node, no value, prefix_count == 3
			s0 := cur.step_byte(shared_pref[0])!
			assert s0.matched
			_, mid_has := cur.value()!
			bool_out = mid_has
			int_out = i64(cur.prefix_count()!)

			// Step remaining bytes to shared node '/api/v'
			for i := 1; i < shared_pref.len; i++ {
				si := cur.step_byte(shared_pref[i])!
				assert si.matched
			}
			mut c1 := cur.child_cursor(0)!
			mut c2 := cur.child_cursor(1)!
			c1.prune_subtree()!
			int_ter = i64(c1.child_count()!)
			sp1 := c1.step_prefix('/users')!
			assert !sp1.matched
			sp2 := c2.step_prefix(branch_tail)!
			assert sp2.matched
			v2, ok2 := c2.value()!
			if ok2 {
				int_sec = i64(v2)
			}
		}
		'radix_cursor_invalidated' {
			key := ctx.when_str(case_id, 'text_arg')!
			mut rt := tree.new_radix_tree[int](tree.RadixConfig{
				max_entries:   16
				max_key_bytes: 64
			})!
			defer {
				rt.destroy()
			}
			rt.insert(key, 100)!
			mut cur := rt.cursor()!
			sp := cur.step_prefix(key)!
			assert sp.matched
			v, has := cur.value()!
			if has {
				int_out = i64(v)
			}
			rt.set(key, 999)!
			if _ := cur.step_byte(u8(`/`)) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'art_grow_shrink' {
			total := int(ctx.when_int(case_id, 'int_input')!)
			del_n := int(ctx.when_int(case_id, 'int_arg')!)
			mut a := tree.new_art[int](tree.ArtConfig{
				max_entries:   total + 8
				max_nodes:     total + 8
				max_key_bytes: 16
			})!
			defer {
				a.destroy()
			}
			mut keys := []string{cap: total}
			defer {
				for i in 0 .. keys.len {
					unsafe { keys[i].free() }
				}
				unsafe { (&array(&keys)).free() }
			}
			for i in 0 .. total {
				mut buf := []u8{len: 2}
				buf[0] = u8(`K`)
				buf[1] = u8(i)
				s := buf.bytestr()
				unsafe { buf.free() }
				keys << s
			}
			mut leaf_b := u64(0)
			mut hyst_ok := true
			for i, k in keys {
				prev_b := a.byte_len()
				a.insert(k, i + 1)!
				cur_b := a.byte_len()
				cnt := i + 1
				if cnt == 1 {
					leaf_b = cur_b
				} else if cnt == 5 || cnt == 17 || cnt == 49 {
					// Growth boundaries must increase byte_len by strictly more than one leaf.
					if cur_b <= prev_b + leaf_b {
						hyst_ok = false
					}
				}
			}
			int_out = i64(a.len())
			for i in 0 .. del_n {
				prev_b := a.byte_len()
				_ = a.remove(keys[i])
				cur_b := a.byte_len()
				rem := total - 1 - i
				if rem == 38 || rem == 13 || rem == 4 {
					// Strictly above hysteresis thresholds: must NOT shrink yet (delta == 1 leaf).
					if prev_b - cur_b != leaf_b {
						hyst_ok = false
					}
				} else if rem == 37 || rem == 12 || rem == 3 {
					// Exact hysteresis shrink boundaries: must drop strictly more than 1 leaf,
					// and re-inserting 1 key must stay in the smaller node class (no oscillation).
					if prev_b <= cur_b + leaf_b {
						hyst_ok = false
					}
					a.insert(keys[i], i + 1)!
					if a.byte_len() != cur_b + leaf_b {
						hyst_ok = false
					}
					_ = a.remove(keys[i])
				}
			}
			int_sec = i64(a.len())
			mut all_ok := hyst_ok
			for i in del_n .. total {
				if (a.get(keys[i]) or { -1 }) != i + 1 {
					all_ok = false
				}
			}
			for i in del_n .. total {
				_ = a.remove(keys[i])
			}
			int_ter = i64(a.byte_len())
			bool_out = all_ok && a.len() == 0 && a.node_count() == 0
		}
		'art_binary_prefix' {
			query := ctx.when_str(case_id, 'text_arg')!
			mut a := tree.new_art[int](tree.ArtConfig{
				max_entries:   16
				max_nodes:     16
				max_key_bytes: 64
			})!
			defer {
				a.destroy()
			}
			a.insert('', 1)!
			a.insert('\x00\x01\x00', 77)!
			a.insert('/', 10)!
			a.insert('/api/v1', 100)!
			a.insert('/api/v1/users', 200)!
			if m := a.longest_prefix(query) {
				int_out = i64(m.matched_len)
				int_sec = i64(m.value)
			}
			_ = a.remove('/api/v1/users')
			if m2 := a.longest_prefix(query) {
				int_ter = i64(m2.matched_len)
			}
			bool_out = (a.get('') or { -1 }) == 1 && (a.get('\x00\x01\x00') or { -1 }) == 77
		}
		'art_prefix_scan_atomic' {
			pref := ctx.when_str(case_id, 'text_arg')!
			small_len := int(ctx.when_int(case_id, 'int_arg')!)
			mut a := tree.new_art[int](tree.ArtConfig{
				max_entries:   16
				max_nodes:     16
				max_key_bytes: 32
			})!
			defer {
				a.destroy()
			}
			a.insert('/a/2', 30)!
			a.insert('/a', 10)!
			a.insert('/a/1', 20)!
			a.insert('/b', 99)!
			mut full_out := []tree.ArtScanEntry[int]{len: 4}
			mut full_kbuf := []u8{len: 32}
			defer {
				unsafe {
					full_out.free()
					full_kbuf.free()
				}
			}
			cnt := a.prefix_scan_into(pref, mut full_out, mut full_kbuf)!
			int_output_cnt := cnt
			int_out = i64(int_output_cnt)
			items_out = []json2.Any{cap: cnt}
			for i in 0 .. cnt {
				items_out << json2.Any(i64(full_out[i].value))
			}
			mut small_out := []tree.ArtScanEntry[int]{len: small_len, init: tree.ArtScanEntry[int]{
				key_offset: 77
				key_len:    77
				value:      99
			}}
			mut big_kbuf := []u8{len: 32, init: u8(0xaa)}
			defer {
				unsafe {
					small_out.free()
					big_kbuf.free()
				}
			}
			if _ := a.prefix_scan_into(pref, mut small_out, mut big_kbuf) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut intact := true
			for e in small_out {
				if e.key_offset != 77 || e.key_len != 77 || e.value != 99 {
					intact = false
				}
			}
			for b in big_kbuf {
				if b != u8(0xaa) {
					intact = false
				}
			}
			// Also verify key_buf too small fails atomically with 20510 leaving all sentinels intact.
			mut big_out := []tree.ArtScanEntry[int]{len: 4, init: tree.ArtScanEntry[int]{
				key_offset: 66
				key_len:    66
				value:      88
			}}
			mut small_kbuf := []u8{len: 5, init: u8(0xbb)}
			defer {
				unsafe {
					big_out.free()
					small_kbuf.free()
				}
			}
			mut kbuf_rejected := false
			if _ := a.prefix_scan_into(pref, mut big_out, mut small_kbuf) {
			} else {
				kbuf_rejected = errors.code_of(err) == tree.err_buffer_too_small
				errors.destroy_error(err)
			}
			for e in big_out {
				if e.key_offset != 66 || e.key_len != 66 || e.value != 88 {
					intact = false
				}
			}
			for b in small_kbuf {
				if b != u8(0xbb) {
					intact = false
				}
			}
			bool_out = intact && kbuf_rejected
		}
		'art_limits_atomic' {
			max_n := int(ctx.when_int(case_id, 'int_limit')!)
			mut a := tree.new_art[int](tree.ArtConfig{
				max_entries:   8
				max_nodes:     max_n
				max_key_bytes: 32
			})!
			defer {
				a.destroy()
			}
			a.insert('/a', 10)!
			a.insert('/a/1', 20)!
			mut dup_ok := false
			if _ := a.insert('/a', 99) {
			} else {
				dup_ok = errors.code_of(err) == tree.err_duplicate_key
				errors.destroy_error(err)
			}
			if _ := a.insert('/b', 30) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(a.len())
			int_sec = i64(a.node_count())
			bool_out = dup_ok && (a.get('/a') or { -1 }) == 10
		}
		'art_invalid_config' {
			bad_n := int(ctx.when_int(case_id, 'int_limit')!)
			if mut a := tree.new_art[int](tree.ArtConfig{
				max_entries:   8
				max_nodes:     bad_n
				max_key_bytes: 32
			}) {
				a.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut z := tree.Art[int]{}
			if _ := z.insert('k', 1) {
			} else {
				bool_out = errors.code_of(err) == tree.err_uninitialized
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

fn test_collections_tree_contract() ! {
	cases := [
		'btree-split-merge-and-half-open-range',
		'btree-range-into-buffer-too-small-atomic',
		'btree-iterator-invalidated-after-mutation',
		'btree-invalid-range-and-zero-value-rejected',
		'radix-tree-path-split-and-longest-prefix',
		'radix-tree-remove-updates-longest-prefix',
		'interval-tree-invalid-interval-rejected',
		'interval-tree-duplicate-endpoints-and-double-remove',
		'heap-priority-order-replace-and-cap',
		'heap-replace-top-empty-rejected',
		'radix-cursor-compressed-edge-and-prune',
		'radix-cursor-invalidated-after-mutation',
		'art-adaptive-node-growth-and-hysteresis-shrink',
		'art-path-compression-empty-binary-and-longest-prefix',
		'art-prefix-scan-into-lex-order-and-buffer-atomic',
		'art-duplicate-and-max-nodes-limit-atomic',
		'art-invalid-config-and-zero-value-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-tree'
		test:     'tools.drift.tests.collections_tree_drift_test#test_collections_tree_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_tree_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
