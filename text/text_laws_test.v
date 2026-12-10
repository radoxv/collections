module text

import collections.hash
import base.errors

struct SplitMix64 {
mut:
	state u64
}

fn (mut rng SplitMix64) next_u64() u64 {
	rng.state += u64(0x9e3779b97f4a7c15)
	mut z := rng.state
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

fn (mut rng SplitMix64) next_int(n int) int {
	if n <= 0 {
		return 0
	}
	return int(rng.next_u64() % u64(n))
}

fn model_boundaries(model []u8) []int {
	mut b := []int{cap: model.len + 1}
	for i in 0 .. model.len {
		if (model[i] & 0xc0) != 0x80 {
			b << i
		}
	}
	b << model.len
	return b
}

fn model_count_runes(ptr &u8, len int) int {
	mut c := 0
	for i in 0 .. len {
		if (unsafe { ptr[i] } & 0xc0) != 0x80 {
			c++
		}
	}
	return c
}

fn model_count_lines(ptr &u8, len int) int {
	mut c := 1
	for i in 0 .. len {
		if unsafe { ptr[i] } == `\n` {
			c++
		}
	}
	return c
}

fn model_insert(mut model []u8, pos int, s string) {
	old_len := model.len
	unsafe { model.grow_len(s.len) }
	for i := old_len - 1; i >= pos; i-- {
		model[i + s.len] = model[i]
	}
	for j in 0 .. s.len {
		model[pos + j] = s[j]
	}
}

fn model_delete(mut model []u8, start int, end int) {
	del_len := end - start
	if del_len <= 0 {
		return
	}
	for i := end; i < model.len; i++ {
		model[i - del_len] = model[i]
	}
	model.trim(model.len - del_len)
}

fn bytes_equal(a []u8, s string) bool {
	if a.len != s.len {
		return false
	}
	for i in 0 .. a.len {
		if a[i] != s[i] {
			return false
		}
	}
	return true
}

fn check_rope_chunk_size(cs int, tokens [7]string) ! {
	mut rng := SplitMix64{
		state: u64(0x20260701) ^ u64(cs)
	}
	max_b := 256
	mut r := new_rope(RopeConfig{
		chunk_size: cs
		max_bytes:  max_b
	}, '')!
	mut model := []u8{cap: max_b}
	defer {
		unsafe { model.free() }
	}

	for step in 0 .. 180 {
		mut bounds := model_boundaries(model)
		op := rng.next_int(10)
		if op < 5 {
			tok := tokens[rng.next_int(tokens.len)]
			pos := bounds[rng.next_int(bounds.len)]
			if model.len + tok.len <= max_b {
				r.insert(pos, tok)!
				model_insert(mut model, pos, tok)
			} else {
				if _ := r.insert(pos, tok) {
					unsafe { bounds.free() }
					r.destroy()
					assert false
				} else {
					errors.destroy_error(err)
				}
			}
		} else if op < 8 {
			if bounds.len >= 2 {
				i0 := rng.next_int(bounds.len)
				i1 := rng.next_int(bounds.len)
				lo := if i0 < i1 { bounds[i0] } else { bounds[i1] }
				hi := if i0 < i1 { bounds[i1] } else { bounds[i0] }
				r.delete_range(lo, hi)!
				model_delete(mut model, lo, hi)
			}
		} else {
			// Snapshot isolation check
			mut snap := r.snapshot()!
			snap_str := snap.to_string()!
			assert bytes_equal(model, snap_str)
			unsafe { snap_str.free() }
			snap.destroy()
		}

		// Verify invariants after every step
		assert r.byte_len() == model.len
		assert r.rune_len() == model_count_runes(model.data, model.len)
		assert r.line_count() == model_count_lines(model.data, model.len)
		if step % 15 == 0 {
			got := r.to_string()!
			assert bytes_equal(model, got)
			unsafe { got.free() }
		}
		unsafe { bounds.free() }
	}

	// Final slice_into check
	mut slice_buf := []u8{len: model.len + 1}
	defer {
		unsafe { slice_buf.free() }
	}
	copied := r.slice_into(0, model.len, mut slice_buf)!
	assert copied == model.len
	for i in 0 .. model.len {
		assert slice_buf[i] == model[i]
	}
	r.destroy()
}

fn test_law_rope_refines_utf8_model() ! {
	tokens := ['a', 'é', '€', '😀', '\n', 'xy', 'a€😀\n']!
	chunk_sizes := [8, 12, 16]!
	for cs in chunk_sizes {
		check_rope_chunk_size(cs, tokens)!
	}
}

fn test_law_gap_buffer_refines_utf8_model() ! {
	tokens := ['a', 'é', '€', '😀', '\n', 'hi']!
	mut rng := SplitMix64{
		state: u64(0x20260702)
	}
	max_b := 256
	mut g := new_gap_buffer(GapBufferConfig{
		initial_cap: 8
		max_bytes:   max_b
	})!
	mut model := []u8{cap: max_b}
	defer {
		unsafe { model.free() }
	}
	mut cursor_model := 0

	for step in 0 .. 180 {
		mut bounds := model_boundaries(model)
		op := rng.next_int(10)
		if op < 3 {
			new_pos := bounds[rng.next_int(bounds.len)]
			g.move_cursor(new_pos)!
			cursor_model = new_pos
		} else if op < 7 {
			tok := tokens[rng.next_int(tokens.len)]
			if model.len + tok.len <= max_b {
				g.insert(tok)!
				model_insert(mut model, cursor_model, tok)
				cursor_model += tok.len
			} else {
				if _ := g.insert(tok) {
					unsafe { bounds.free() }
					g.destroy()
					assert false
				} else {
					errors.destroy_error(err)
				}
			}
		} else if op < 9 {
			// delete_before to an earlier boundary
			mut prev_idx := 0
			for idx, b in bounds {
				if b == cursor_model {
					prev_idx = idx
					break
				}
			}
			if prev_idx > 0 {
				target_idx := rng.next_int(prev_idx)
				del_bytes := cursor_model - bounds[target_idx]
				g.delete_before(del_bytes)!
				model_delete(mut model, bounds[target_idx], cursor_model)
				cursor_model = bounds[target_idx]
			}
		} else {
			// delete_after to a later boundary
			mut cur_idx := bounds.len - 1
			for idx, b in bounds {
				if b == cursor_model {
					cur_idx = idx
					break
				}
			}
			if cur_idx + 1 < bounds.len {
				target_idx := cur_idx + 1 + rng.next_int(bounds.len - 1 - cur_idx)
				del_bytes := bounds[target_idx] - cursor_model
				g.delete_after(del_bytes)!
				model_delete(mut model, cursor_model, bounds[target_idx])
			}
		}

		assert g.cursor() == cursor_model
		assert g.byte_len() == model.len
		if step % 15 == 0 {
			got := g.to_string()!
			assert bytes_equal(model, got)
			unsafe { got.free() }
		}
		unsafe { bounds.free() }
	}

	mut copy_buf := []u8{len: model.len}
	defer {
		unsafe { copy_buf.free() }
	}
	n_copied := g.copy_into(mut copy_buf)!
	assert n_copied == model.len
	for i in 0 .. model.len {
		assert copy_buf[i] == model[i]
	}
	g.destroy()
}

fn oracle_line_at(s string, offset int) LinePos {
	mut line := 0
	mut line_start := 0
	for i in 0 .. offset {
		if s[i] == `\n` {
			line++
			line_start = i + 1
		}
	}
	col_bytes := offset - line_start
	mut col_runes := 0
	for i in line_start .. offset {
		if (s[i] & 0xc0) != 0x80 {
			col_runes++
		}
	}
	return LinePos{
		line:      line
		col_bytes: col_bytes
		col_runes: col_runes
	}
}

fn test_law_text_index_matches_linear_scan() ! {
	samples := [
		'',
		'\n',
		'a\n',
		'a\r\nb\r\n',
		'hi\na€b\n😀é\nend',
		'no_newlines_€_😀',
	]!
	for s in samples {
		mut ti := new_text_index(s)!
		assert ti.byte_len() == s.len
		assert ti.rune_len() == count_runes(s)!
		assert ti.line_count() == model_count_lines(s.str, s.len)

		for off in 0 .. (s.len + 1) {
			if off == 0 || off == s.len || (s[off] & 0xc0) != 0x80 {
				got := ti.line_at(off)!
				exp := oracle_line_at(s, off)
				assert got.line == exp.line
				assert got.col_bytes == exp.col_bytes
				assert got.col_runes == exp.col_runes
			} else {
				if _ := ti.line_at(off) {
					ti.destroy()
					assert false
				} else {
					code := errors.code_of(err)
					errors.destroy_error(err)
					assert code == err_not_char_boundary
				}
			}
		}

		// Verify line_bounds
		mut line_idx := 0
		mut start := 0
		for i in 0 .. s.len {
			if s[i] == `\n` {
				br := ti.line_bounds(line_idx)!
				assert br.start == start && br.end == i
				line_idx++
				start = i + 1
			}
		}
		last_br := ti.line_bounds(line_idx)!
		assert last_br.start == start && last_br.end == s.len
		ti.destroy()
	}
}

fn check_interner_bijection(mut it Interner) ! {
	corpus := ['alpha', 'beta', '€', '😀', 'é', '', 'alpha', 'gamma', '€', 'delta', '😀']!
	mut ids := []SymbolId{cap: corpus.len}
	defer {
		unsafe { ids.free() }
	}
	for s in corpus {
		id := it.intern(s)!
		resolved := it.resolve(id)!
		assert resolved == s
		ids << id
	}
	for i in 0 .. corpus.len {
		for j in 0 .. corpus.len {
			if corpus[i] == corpus[j] {
				assert ids[i].equals(ids[j])
			} else {
				assert !ids[i].equals(ids[j])
			}
		}
	}
}

fn test_law_interner_bijection() ! {
	seed := hash.HashSeed{
		k0: 0x0123456789abcdef
		k1: 0xfedcba9876543210
	}
	mut it := new_interner(InternerConfig{
		max_symbols: 16
		max_bytes:   256
		seed:        seed
	})!
	check_interner_bijection(mut it)!
	it.destroy()
}
