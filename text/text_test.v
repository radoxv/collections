module text

import collections.hash
import memory
import base.errors

fn assert_err_code(err IError, expected int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected
}

fn check_utf8(bytes []u8) bool {
	res := is_valid_utf8(bytes)
	if bytes.cap > 0 {
		unsafe { bytes.free() }
	}
	return res
}

fn test_utf8_helpers_strict_rfc3629() ! {
	// Valid 1/2/3/4-byte sequences: 'a', 'é' (C3 A9), '€' (E2 82 AC), '😀' (F0 9F 98 80)
	assert check_utf8([]u8{})
	assert count_runes('')! == 0
	b_valid := [u8(`a`), 0xc3, 0xa9, 0xe2, 0x82, 0xac, 0xf0, 0x9f, 0x98, 0x80]
	defer {
		unsafe { b_valid.free() }
	}
	assert is_valid_utf8(b_valid)
	assert count_runes('aé€😀')! == 4

	// Boundary valid code points: U+007F, U+0080, U+07FF, U+0800, U+D7FF, U+E000, U+FFFF, U+10000, U+10FFFF
	b1 := [u8(0x7f)]
	b2 := [u8(0xc2), 0x80]
	b3 := [u8(0xdf), 0xbf]
	b4 := [u8(0xe0), 0xa0, 0x80]
	b5 := [u8(0xed), 0x9f, 0xbf]
	b6 := [u8(0xee), 0x80, 0x80]
	b7 := [u8(0xef), 0xbf, 0xbf]
	b8 := [u8(0xf0), 0x90, 0x80, 0x80]
	b9 := [u8(0xf4), 0x8f, 0xbf, 0xbf]
	defer {
		unsafe {
			b9.free()
			b8.free()
			b7.free()
			b6.free()
			b5.free()
			b4.free()
			b3.free()
			b2.free()
			b1.free()
		}
	}
	assert is_valid_utf8(b1)
	assert is_valid_utf8(b2)
	assert is_valid_utf8(b3)
	assert is_valid_utf8(b4)
	assert is_valid_utf8(b5)
	assert is_valid_utf8(b6)
	assert is_valid_utf8(b7)
	assert is_valid_utf8(b8)
	assert is_valid_utf8(b9)

	// Overlong encodings
	assert !check_utf8([u8(0xc0), 0x80])
	assert !check_utf8([u8(0xc1), 0xbf])
	assert !check_utf8([u8(0xe0), 0x9f, 0xbf])
	assert !check_utf8([u8(0xf0), 0x8f, 0xbf, 0xbf])

	// UTF-16 surrogates (U+D800..U+DFFF)
	assert !check_utf8([u8(0xed), 0xa0, 0x80])
	assert !check_utf8([u8(0xed), 0xbf, 0xbf])

	// > U+10FFFF
	assert !check_utf8([u8(0xf4), 0x90, 0x80, 0x80])
	assert !check_utf8([u8(0xf5), 0x80, 0x80, 0x80])
	assert !check_utf8([u8(0xff)])

	// Truncated sequences
	assert !check_utf8([u8(0xc2)])
	assert !check_utf8([u8(0xe2), 0x82])
	assert !check_utf8([u8(0xf0), 0x9f, 0x98])

	// Stray continuation bytes
	assert !check_utf8([u8(0x80)])
	assert !check_utf8([u8(0xbf)])
	assert !check_utf8([u8(`a`), 0x80])

	// count_runes rejects invalid UTF-8
	mut bad_bytes := [u8(0xed), 0xa0, 0x80]
	defer {
		unsafe { bad_bytes.free() }
	}
	bad_str := unsafe { tos(bad_bytes.data, bad_bytes.len) }
	if _ := count_runes(bad_str) {
		assert false
	} else {
		assert_err_code(err, err_invalid_utf8)
	}
}

fn test_rope_basic_multichunk_and_snapshot() ! {
	if mut r_bad := new_rope(RopeConfig{ chunk_size: 7, max_bytes: 16 }, '') {
		r_bad.destroy()
		assert false
	} else {
		assert_err_code(err, err_invalid_config)
	}
	if mut r_bad2 := new_rope(RopeConfig{ chunk_size: 16, max_bytes: 8 }, '') {
		r_bad2.destroy()
		assert false
	} else {
		assert_err_code(err, err_invalid_config)
	}

	mut r := new_rope(RopeConfig{ chunk_size: 8, max_bytes: 128 }, 'hello world!\né€😀')!
	defer {
		r.destroy()
	}
	assert r.byte_len() == 22
	assert r.rune_len() == 16
	assert r.line_count() == 2

	mut snap := r.snapshot()!
	defer {
		snap.destroy()
	}

	r.insert(6, 'V ')!
	assert r.byte_len() == 24
	assert r.rune_len() == 18
	s1 := r.to_string()!
	s_snap := snap.to_string()!
	defer {
		unsafe {
			s1.free()
			s_snap.free()
		}
	}
	assert s1 == 'hello V world!\né€😀'
	assert s_snap == 'hello world!\né€😀'

	// Delete range across multi-chunk boundaries
	r.delete_range(6, 8)!
	s2 := r.to_string()!
	defer {
		unsafe { s2.free() }
	}
	assert s2 == 'hello world!\né€😀'

	// Mid-codepoint rejection on insert, delete_range, slice_into
	// 'é' starts at 13 (2 bytes), '€' starts at 15 (3 bytes), '😀' starts at 18 (4 bytes)
	if _ := r.insert(14, 'x') {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}
	if _ := r.insert(16, 'x') {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}
	if _ := r.delete_range(15, 17) {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}

	mut out_small := []u8{len: 3, init: 7}
	defer {
		unsafe { out_small.free() }
	}
	if _ := r.slice_into(0, 5, mut out_small) {
		assert false
	} else {
		assert_err_code(err, err_buffer_too_small)
	}
	assert out_small[0] == 7 && out_small[1] == 7 && out_small[2] == 7

	mut out_exact := []u8{len: 5, init: 99}
	defer {
		unsafe { out_exact.free() }
	}
	copied := r.slice_into(0, 5, mut out_exact)!
	assert copied == 5
	assert out_exact[0] == `h` && out_exact[4] == `o`

	// max_bytes atomic rejection
	mut r_lim := new_rope(RopeConfig{ chunk_size: 8, max_bytes: 10 }, 'hello')!
	defer {
		r_lim.destroy()
	}
	if _ := r_lim.insert(5, '123456') {
		assert false
	} else {
		assert_err_code(err, err_limit_exceeded)
	}
	assert r_lim.byte_len() == 5

	// Idempotent destroy
	r_lim.destroy()
	r_lim.destroy()
}

fn test_text_index_semantics() ! {
	mut ti_empty := new_text_index('')!
	defer {
		ti_empty.destroy()
	}
	assert ti_empty.byte_len() == 0
	assert ti_empty.rune_len() == 0
	assert ti_empty.line_count() == 1
	p0 := ti_empty.line_at(0)!
	assert p0.line == 0 && p0.col_bytes == 0 && p0.col_runes == 0
	b0 := ti_empty.line_bounds(0)!
	assert b0.start == 0 && b0.end == 0

	mut ti_trail := new_text_index('a\n')!
	defer {
		ti_trail.destroy()
	}
	assert ti_trail.line_count() == 2
	pt := ti_trail.line_at(2)!
	assert pt.line == 1 && pt.col_bytes == 0 && pt.col_runes == 0
	bt0 := ti_trail.line_bounds(0)!
	bt1 := ti_trail.line_bounds(1)!
	assert bt0.start == 0 && bt0.end == 1
	assert bt1.start == 2 && bt1.end == 2

	mut ti_crlf := new_text_index('a\r\nb')!
	defer {
		ti_crlf.destroy()
	}
	bc0 := ti_crlf.line_bounds(0)!
	assert bc0.start == 0 && bc0.end == 2

	mut ti := new_text_index('hi\na€b\nend')!
	defer {
		ti.destroy()
	}
	assert ti.byte_len() == 12
	assert ti.rune_len() == 10
	assert ti.line_count() == 3

	pm := ti.line_at(7)!
	assert pm.line == 1 && pm.col_bytes == 4 && pm.col_runes == 2
	peof := ti.line_at(12)!
	assert peof.line == 2 && peof.col_bytes == 3 && peof.col_runes == 3

	// Mid-codepoint rejected
	if _ := ti.line_at(5) {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}
	if _ := ti.line_at(13) {
		assert false
	} else {
		assert_err_code(err, err_out_of_bounds)
	}
	if _ := ti.line_bounds(3) {
		assert false
	} else {
		assert_err_code(err, err_out_of_bounds)
	}

	ti.destroy()
	ti.destroy()
}

fn test_interner_dedup_view_stability_and_limits() ! {
	seed := hash.HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	mut it := new_interner(InternerConfig{
		max_symbols: 3
		max_bytes:   12
		seed:        seed
	})!
	defer {
		it.destroy()
	}

	id_a := it.intern('alpha')!
	id_a2 := it.intern('alpha')!
	assert id_a.is_valid()
	assert id_a.equals(id_a2)
	assert it.len() == 1
	assert it.used_bytes() == 5

	// Borrowed view must remain valid after further intern() calls!
	view_a := it.resolve(id_a)!
	assert view_a == 'alpha'

	id_b := it.intern('€')! // 3 bytes
	assert it.len() == 2
	assert it.used_bytes() == 8
	assert view_a == 'alpha'

	// Byte ceiling atomic rejection
	if _ := it.intern('12345') {
		assert false
	} else {
		assert_err_code(err, err_limit_exceeded)
	}
	assert it.len() == 2
	assert it.used_bytes() == 8

	// Symbol ceiling atomic rejection
	_ = it.intern('x')!
	if _ := it.intern('y') {
		assert false
	} else {
		assert_err_code(err, err_limit_exceeded)
	}
	assert it.len() == 3

	// Lookup & copy_into
	found := it.lookup('€') or {
		assert false
		SymbolId{}
	}
	assert found.equals(id_b)
	assert it.lookup('missing') == none

	mut small_out := []u8{len: 2, init: 55}
	defer {
		unsafe { small_out.free() }
	}
	if _ := it.copy_into(id_a, mut small_out) {
		assert false
	} else {
		assert_err_code(err, err_buffer_too_small)
	}
	assert small_out[0] == 55 && small_out[1] == 55

	mut exact_out := []u8{len: 5}
	defer {
		unsafe { exact_out.free() }
	}
	n_copied := it.copy_into(id_a, mut exact_out)!
	assert n_copied == 5
	assert exact_out[0] == `a` && exact_out[4] == `a`

	// Cross-store rejection
	mut it2 := new_interner(InternerConfig{
		max_symbols: 4
		max_bytes:   16
		seed:        seed
	})!
	defer {
		it2.destroy()
	}
	assert it.store_id() != it2.store_id()
	assert !it2.contains_id(id_a)
	if _ := it2.resolve(id_a) {
		assert false
	} else {
		assert_err_code(err, err_store_mismatch)
	}
	if _ := it2.resolve(SymbolId{}) {
		assert false
	} else {
		assert_err_code(err, err_invalid_symbol)
	}

	it.destroy()
	it.destroy()
}

fn test_interner_nul_terminated_views_and_payload_budget() ! {
	seed := hash.HashSeed{
		k0: 0x1122334455667788
		k1: 0x99aabbccddeeff00
	}
	mut it := new_interner(InternerConfig{
		max_symbols: 5
		max_bytes:   14
		seed:        seed
	})!
	defer {
		it.destroy()
	}

	id_alpha := it.intern('alpha')!
	id_beta := it.intern('beta')!
	id_empty := it.intern('')!
	id_gamma := it.intern('gamma')!

	s_alpha := it.resolve(id_alpha)!
	s_beta := it.resolve(id_beta)!
	s_empty := it.resolve(id_empty)!
	s_gamma := it.resolve(id_gamma)!

	assert s_alpha == 'alpha'
	assert unsafe { s_alpha.str[s_alpha.len] } == 0
	assert s_beta == 'beta'
	assert unsafe { s_beta.str[s_beta.len] } == 0
	assert s_empty == ''
	assert unsafe { s_empty.str[s_empty.len] } == 0
	assert s_gamma == 'gamma'
	assert unsafe { s_gamma.str[s_gamma.len] } == 0

	assert it.used_bytes() == 14

	if _ := it.intern('z') {
		assert false
	} else {
		assert_err_code(err, err_limit_exceeded)
	}
	assert it.used_bytes() == 14
	assert it.len() == 4
}

fn spawn_interner_id_worker(out_ptr &u64, offset int, count int) {
	mut p := unsafe { out_ptr }
	seed := hash.HashSeed{
		k0: 1
		k1: 2
	}
	for i in 0 .. count {
		if mut it := new_interner(InternerConfig{
			max_symbols: 2
			max_bytes:   16
			seed:        seed
		}) {
			unsafe {
				p[offset + i] = it.store_id()
			}
			it.destroy()
		} else {
			errors.destroy_error(err)
			return
		}
	}
}

fn test_concurrent_interner_store_id_uniqueness() ! {
	threads := 4
	per_thread := 32
	total := threads * per_thread
	mut buf := memory.buffer[u64](total)!
	defer {
		buf.destroy()
	}
	v := buf.as_view()!
	addr := v.address()!
	ptr := unsafe { &u64(voidptr(addr)) }

	mut handles := []thread{cap: threads}
	defer {
		unsafe { handles.free() }
	}
	for t in 0 .. threads {
		handles << spawn spawn_interner_id_worker(ptr, t * per_thread, per_thread)
	}
	for h in handles {
		h.wait()
	}

	for i in 0 .. total {
		id_i := buf.at(i)!
		assert id_i > 0
		for j in (i + 1) .. total {
			id_j := buf.at(j)!
			assert id_i != id_j
		}
	}
}

fn test_gap_buffer_operations() ! {
	if mut g_bad := new_gap_buffer(GapBufferConfig{ initial_cap: 0, max_bytes: 8 }) {
		g_bad.destroy()
		assert false
	} else {
		assert_err_code(err, err_invalid_config)
	}
	if mut g_bad2 := new_gap_buffer(GapBufferConfig{ initial_cap: 16, max_bytes: 8 }) {
		g_bad2.destroy()
		assert false
	} else {
		assert_err_code(err, err_invalid_config)
	}

	mut g := new_gap_buffer(GapBufferConfig{ initial_cap: 4, max_bytes: 16 })!
	defer {
		g.destroy()
	}
	assert g.cap() == 4
	assert g.byte_len() == 0
	assert g.cursor() == 0

	g.insert('a€c')! // 5 bytes -> forces growth
	assert g.byte_len() == 5
	assert g.cursor() == 5
	assert g.cap() >= 5

	// Mid-codepoint move_cursor rejected
	if _ := g.move_cursor(2) {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}

	g.move_cursor(1)!
	g.insert('b')!
	assert g.byte_len() == 6
	assert g.cursor() == 2

	s := g.to_string()!
	defer {
		unsafe { s.free() }
	}
	assert s == 'ab€c'

	// Move after '€' (byte 5) and test delete_before mid-codepoint rejection
	g.move_cursor(5)!
	if _ := g.delete_before(1) {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}
	assert g.byte_len() == 6 && g.cursor() == 5

	// Move before '€' (byte 2) and test delete_after mid-codepoint rejection
	g.move_cursor(2)!
	if _ := g.delete_after(1) {
		assert false
	} else {
		assert_err_code(err, err_not_char_boundary)
	}

	// Valid delete_after(3) removes '€'
	g.delete_after(3)!
	s2 := g.to_string()!
	defer {
		unsafe { s2.free() }
	}
	assert s2 == 'abc'

	// copy_into too small atomic
	mut out_small := []u8{len: 2, init: 42}
	defer {
		unsafe { out_small.free() }
	}
	if _ := g.copy_into(mut out_small) {
		assert false
	} else {
		assert_err_code(err, err_buffer_too_small)
	}
	assert out_small[0] == 42 && out_small[1] == 42

	g.clear()
	assert g.byte_len() == 0 && g.cursor() == 0

	g.destroy()
	g.destroy()
}

fn test_zero_value_rejection() {
	mut r := Rope{}
	assert r.byte_len() == 0
	assert r.rune_len() == 0
	assert r.line_count() == 0
	if _ := r.insert(0, 'a') {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	if _ := r.to_string() {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	r.destroy()

	mut ti := TextIndex{}
	assert ti.byte_len() == 0
	if _ := ti.line_at(0) {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	if _ := ti.line_bounds(0) {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	ti.destroy()

	mut it := Interner{}
	assert it.len() == 0
	if _ := it.intern('a') {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	if _ := it.resolve(SymbolId{}) {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	it.destroy()

	mut g := GapBuffer{}
	assert g.byte_len() == 0
	if _ := g.insert('a') {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	if _ := g.to_string() {
		assert false
	} else {
		assert_err_code(err, err_uninitialized)
	}
	g.destroy()
}
