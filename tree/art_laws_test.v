module tree

import base.errors

struct ArtLawRng {
mut:
	s u64
}

fn (mut r ArtLawRng) next() u64 {
	mut x := r.s
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	r.s = x
	return x
}

struct ArtRefEntry {
	key   string
	value int
}

fn art_cmp_bytes(a string, b string) int {
	limit := if a.len < b.len { a.len } else { b.len }
	for i in 0 .. limit {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	if a.len < b.len {
		return -1
	}
	if a.len > b.len {
		return 1
	}
	return 0
}

fn art_has_prefix(s string, pref string) bool {
	if pref.len > s.len {
		return false
	}
	for i in 0 .. pref.len {
		if s[i] != pref[i] {
			return false
		}
	}
	return true
}

fn art_verify_prefix_scan_against_map(a &Art[int], ref_keys []string, ref_present []bool, ref_vals []int, prefix string) ! {
	mut expected := []ArtRefEntry{cap: ref_keys.len}
	defer {
		unsafe { expected.free() }
	}
	mut expected_bytes := 0
	for i in 0 .. ref_keys.len {
		if ref_present[i] && art_has_prefix(ref_keys[i], prefix) {
			expected << ArtRefEntry{
				key:   ref_keys[i]
				value: ref_vals[i]
			}
			expected_bytes += ref_keys[i].len
		}
	}
	// Insertion sort expected by exact byte order.
	for i in 1 .. expected.len {
		cur := expected[i]
		mut j := i - 1
		for j >= 0 && art_cmp_bytes(expected[j].key, cur.key) > 0 {
			expected[j + 1] = expected[j]
			j--
		}
		expected[j + 1] = cur
	}
	assert a.prefix_count(prefix) == expected.len
	assert a.prefix_key_bytes(prefix)! == expected_bytes
	mut out := []ArtScanEntry[int]{len: expected.len}
	mut kbuf := []u8{len: expected_bytes}
	defer {
		unsafe {
			out.free()
			kbuf.free()
		}
	}
	got := a.prefix_scan_into(prefix, mut out, mut kbuf)!
	assert got == expected.len
	for i in 0 .. got {
		assert out[i].value == expected[i].value
		assert out[i].key_len == expected[i].key.len
		for j in 0 .. out[i].key_len {
			assert kbuf[out[i].key_offset + j] == expected[i].key[j]
		}
	}
}

fn build_art_law_key_pool() []string {
	mut pool := []string{cap: 620}
	// 1. Empty key
	pool << ''
	// 2. Binary keys with 0x00, 0x01, 0x7f, 0x80, 0xff across lengths 1..12
	pool << '\x00'
	pool << '\x00\x00'
	pool << '\x00\x00\x00'
	pool << '\x00\x01'
	pool << '\x00\xff\x00'
	pool << '\xff'
	pool << '\xff\x00'
	pool << '\xff\xff\x00\x01\x02\x03\x04\x05'
	pool << '\xff\xff\x00\x01\x02\x03\x04\x05\x06'
	pool << '\xff\xff\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09'
	// 3. Shared prefixes & URL-like keys (>8 bytes compressed edges + prefix-of-key)
	pool << '/'
	pool << '/api'
	pool << '/api/v1'
	pool << '/api/v1/users'
	pool << '/api/v1/users/1'
	pool << '/api/v1/users/10'
	pool << '/api/v1/users/2'
	pool << '/api/v1/orders'
	pool << '/api/v2'
	pool << '/api/v2/items/long_compressed_edge_123456789/a'
	pool << '/api/v2/items/long_compressed_edge_123456789/b'
	pool << '/api/v2/items/long_compressed_edge_123456789'
	// 4. Full 256-branch fanout under prefix 0x41 ('A') to force Node4->16->48->256->48->16->4
	for b in 0 .. 256 {
		mut buf := []u8{len: 2}
		buf[0] = u8(`A`)
		buf[1] = u8(b)
		s := buf.bytestr()
		unsafe { buf.free() }
		pool << s
	}
	// 5. Nested 64-branch fanout under 'A' + 0x00 + b (tests 0x00 edge + deeper Node48/256)
	for b in 0 .. 64 {
		mut buf := []u8{len: 3}
		buf[0] = u8(`A`)
		buf[1] = u8(0)
		buf[2] = u8(b * 4)
		s := buf.bytestr()
		unsafe { buf.free() }
		pool << s
	}
	// 6. Additional 256 keys under 10-byte shared prefix to exercise >8-byte prefix + full fanout
	for b in 0 .. 256 {
		mut buf := []u8{len: 11}
		pref := 'longpref10'
		for j in 0 .. 10 {
			buf[j] = pref[j]
		}
		buf[10] = u8(b)
		s := buf.bytestr()
		unsafe { buf.free() }
		pool << s
	}
	return pool
}

fn free_law_pool(mut xs []string) {
	for i in 0 .. xs.len {
		unsafe { xs[i].free() }
	}
	unsafe { (&array(&xs)).free() }
}

fn test_law_art_50k_differential_oracle_vs_radix_and_map() ! {
	mut pool := build_art_law_key_pool()
	defer {
		free_law_pool(mut pool)
	}
	n_pool := pool.len
	mut ref_present := []bool{len: n_pool, init: false}
	mut ref_vals := []int{len: n_pool, init: 0}
	defer {
		unsafe {
			ref_present.free()
			ref_vals.free()
		}
	}

	mut rt := new_radix_tree[int](RadixConfig{
		max_entries:   n_pool + 16
		max_key_bytes: 128
	})!
	defer {
		rt.destroy()
	}
	mut art := new_art[int](ArtConfig{
		max_entries:   n_pool + 16
		max_nodes:     n_pool + 16
		max_key_bytes: 128
	})!
	defer {
		art.destroy()
	}

	mut rng := ArtLawRng{
		s: 0x243f6a8885a308d3
	}
	mut ref_count := 0

	// Phase 1: 30,000 randomized insert / set / remove / get / longest_prefix / prefix_count ops.
	for step in 0 .. 30_000 {
		idx := int(rng.next() % u64(n_pool))
		k := pool[idx]
		op := int(rng.next() % 100)
		if op < 20 {
			// Strict insert (must match duplicate error parity)
			if ref_present[idx] {
				mut rt_dup := false
				rt.insert(k, step) or {
					assert errors.code_of(err) == err_duplicate_key
					errors.destroy_error(err)
					rt_dup = true
				}
				assert rt_dup
				mut art_dup := false
				art.insert(k, step) or {
					assert errors.code_of(err) == err_duplicate_key
					errors.destroy_error(err)
					art_dup = true
				}
				assert art_dup
			} else {
				rt.insert(k, step)!
				art.insert(k, step)!
				ref_present[idx] = true
				ref_vals[idx] = step
				ref_count++
			}
		} else if op < 50 {
			// Upsert set
			rt.set(k, step)!
			art.set(k, step)!
			if !ref_present[idx] {
				ref_present[idx] = true
				ref_count++
			}
			ref_vals[idx] = step
		} else if op < 75 {
			// Remove
			r_rt := rt.remove(k)
			r_art := art.remove(k)
			if ref_present[idx] {
				assert (r_rt or { -1 }) == ref_vals[idx]
				assert (r_art or { -1 }) == ref_vals[idx]
				ref_present[idx] = false
				ref_vals[idx] = 0
				ref_count--
			} else {
				assert r_rt == none
				assert r_art == none
			}
		} else if op < 88 {
			// Get & contains
			g_rt := rt.get(k)
			g_art := art.get(k)
			assert art.contains(k) == ref_present[idx]
			if ref_present[idx] {
				assert (g_rt or { -1 }) == ref_vals[idx]
				assert (g_art or { -1 }) == ref_vals[idx]
			} else {
				assert g_rt == none
				assert g_art == none
			}
		} else {
			// longest_prefix & prefix_count parity against RadixTree
			lp_rt := rt.longest_prefix(k)
			lp_art := art.longest_prefix(k)
			if mr := lp_rt {
				ma := lp_art or {
					assert false
					PrefixMatch[int]{}
				}
				assert ma.matched_len == mr.matched_len
				assert ma.value == mr.value
			} else {
				assert lp_art == none
			}
			assert art.prefix_count(k) == rt.prefix_count(k)
		}
		assert art.len() == ref_count
		assert rt.len() == ref_count
		if step % 3000 == 0 {
			art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, '')!
			art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, 'A')!
			art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, '/api')!
			art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, '\x00')!
		}
	}

	// Phase 2: 20,000 targeted grow/shrink churn ops across Node4/16/48/256 hysteresis bands.
	// Pool indices 23..278 are the 256 'A'+byte keys.
	fan_base := 23
	for step in 0 .. 20_000 {
		phase := (step / 400) % 4
		mut idx := fan_base + int(rng.next() % 256)
		if phase == 0 {
			// Grow aggressively toward 256
			rt.set(pool[idx], 100_000 + step)!
			art.set(pool[idx], 100_000 + step)!
			if !ref_present[idx] {
				ref_present[idx] = true
				ref_count++
			}
			ref_vals[idx] = 100_000 + step
		} else if phase == 1 {
			// Shrink aggressively toward 0
			r_rt := rt.remove(pool[idx])
			r_art := art.remove(pool[idx])
			if ref_present[idx] {
				assert (r_rt or { -1 }) == ref_vals[idx]
				assert (r_art or { -1 }) == ref_vals[idx]
				ref_present[idx] = false
				ref_vals[idx] = 0
				ref_count--
			} else {
				assert r_rt == none && r_art == none
			}
		} else {
			// Hover churn around 3..55 children (crosses Node4/16/48/256 hysteresis bands)
			idx = fan_base + int(rng.next() % 55)
			if (rng.next() & 1) == 0 {
				rt.set(pool[idx], 200_000 + step)!
				art.set(pool[idx], 200_000 + step)!
				if !ref_present[idx] {
					ref_present[idx] = true
					ref_count++
				}
				ref_vals[idx] = 200_000 + step
			} else {
				r_rt := rt.remove(pool[idx])
				r_art := art.remove(pool[idx])
				if ref_present[idx] {
					assert (r_rt or { -1 }) == ref_vals[idx]
					assert (r_art or { -1 }) == ref_vals[idx]
					ref_present[idx] = false
					ref_vals[idx] = 0
					ref_count--
				} else {
					assert r_rt == none && r_art == none
				}
			}
		}
		assert art.len() == ref_count && rt.len() == ref_count
	}

	// Final full prefix_scan parity check across entire tree.
	art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, '')!
	art_verify_prefix_scan_against_map(&art, pool, ref_present, ref_vals, 'longpref10')!

	// Delete every remaining live key and verify exact 0-byte cleanup!
	for i in 0 .. n_pool {
		if ref_present[i] {
			assert (art.remove(pool[i]) or { -1 }) == ref_vals[i]
			assert (rt.remove(pool[i]) or { -1 }) == ref_vals[i]
			ref_present[i] = false
			ref_count--
		}
	}
	assert ref_count == 0
	assert art.len() == 0
	assert art.node_count() == 0
	assert art.byte_len() == 0
	assert rt.len() == 0
}
