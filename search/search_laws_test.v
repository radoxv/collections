module search

import collections

struct Lcg {
mut:
	state u64
}

fn (mut r Lcg) next_u32() u32 {
	r.state = r.state * u64(6364136223846793005) + u64(1442695040888963407)
	return u32(r.state >> 32)
}

fn (mut r Lcg) next_int(bound int) int {
	return int(r.next_u32() % u32(bound))
}

fn check_static_search_layout_n(n int, block_lens []int, mut rng Lcg) ! {
	mut arr := []int{cap: n}
	defer {
		unsafe { arr.free() }
	}
	mut cur := -20
	for _ in 0 .. n {
		// Include frequent duplicates (delta 0) and gaps (delta 1..3)
		cur += rng.next_int(4)
		arr << cur
	}

	sv := new_sorted_view[int](arr, collections.compare_int)!
	mut ey := new_eytzinger[int](arr, collections.compare_int)!

	// Probe every value from min-2 to max+2 (covering below-min, present, duplicate, between, above-max)
	lo_probe := if n == 0 { -5 } else { arr[0] - 2 }
	hi_probe := if n == 0 { 5 } else { arr[n - 1] + 2 }

	for k := lo_probe; k <= hi_probe; k++ {
		sv_lb := sv.lower_bound(k)
		sv_f := sv.find(k)
		sv_c := sv.contains(k)

		assert ey.lower_bound(k) == sv_lb
		assert ey.find(k) == sv_f
		assert ey.contains(k) == sv_c
	}

	for bl in block_lens {
		mut bt := new_implicit_btree[int](arr, bl, collections.compare_int)!
		for k := lo_probe; k <= hi_probe; k++ {
			assert bt.lower_bound(k) == sv.lower_bound(k)
			assert bt.find(k) == sv.find(k)
			assert bt.contains(k) == sv.contains(k)
		}
		bt.destroy()
	}

	ey.destroy()
}

fn test_law_static_search_layout_equivalence() ! {
	mut rng := Lcg{
		state: 0x20261209_5eed_1234
	}
	block_lens := [2, 4, 8]
	defer {
		unsafe { block_lens.free() }
	}

	for n in 0 .. 101 {
		check_static_search_layout_n(n, block_lens, mut rng)!
	}
}

fn brute_prefix_range(items []string, q string, coll Collation) IndexRange {
	if items.len == 0 || q == '' {
		return IndexRange{
			start: 0
			end:   items.len
		}
	}
	mut first := -1
	mut last := -1
	for i, s in items {
		if has_prefix_bytes(s.str, s.len, q.str, q.len, coll) {
			if first == -1 {
				first = i
			}
			last = i
		}
	}
	if first == -1 {
		// Return empty range; start == end
		return IndexRange{
			start: 0
			end:   0
		}
	}
	return IndexRange{
		start: first
		end:   last + 1
	}
}

fn test_law_prefix_index_equivalence() ! {
	mut items_lex := [
		'APP',
		'APPLE',
		'a',
		'ap',
		'app',
		'app',
		'apple',
		'application',
		'apply',
		'banana',
		'band',
		'cat',
	]
	defer {
		unsafe { (&array(&items_lex)).free() }
	}
	mut items_ci := [
		'a',
		'ap',
		'APP',
		'app',
		'app',
		'APPLE',
		'apple',
		'application',
		'apply',
		'banana',
		'band',
		'cat',
	]
	defer {
		unsafe { (&array(&items_ci)).free() }
	}
	mut queries := ['', 'a', 'ap', 'app', 'APP', 'appl', 'apple', 'application', 'b', 'ban', 'c',
		'd', '0', 'z']
	defer {
		unsafe { (&array(&queries)).free() }
	}

	mut pi_lex := new_prefix_index(items_lex, .byte_lex)!
	defer {
		pi_lex.destroy()
	}
	for q in queries {
		got := pi_lex.prefix(q)!
		exp := brute_prefix_range(items_lex, q, .byte_lex)
		assert got.len() == exp.len()
		if !exp.is_empty() {
			assert got.start == exp.start
			assert got.end == exp.end
		}
	}

	mut pi_ci := new_prefix_index(items_ci, .ascii_ci)!
	defer {
		pi_ci.destroy()
	}
	for q in queries {
		got := pi_ci.prefix(q)!
		exp := brute_prefix_range(items_ci, q, .ascii_ci)
		assert got.len() == exp.len()
		if !exp.is_empty() {
			assert got.start == exp.start
			assert got.end == exp.end
		}
	}
}

fn check_elias_fano_against_sorted_view(items []u64, queries []u64) ! {
	sv := new_sorted_view[u64](items, collections.compare_u64)!
	mut ef := new_elias_fano(items)!
	defer {
		ef.destroy()
	}
	assert ef.len() == sv.len()
	for i in 0 .. items.len {
		assert ef.at(i)! == sv.at(i)!
	}
	for q in queries {
		want_lb := sv.lower_bound(q)
		assert ef.lower_bound(q) == want_lb
		assert ef.rank(q) == want_lb
		if want_lb < items.len {
			m := ef.next_geq(q) or {
				assert false
				return
			}
			assert m.index == want_lb
			assert m.value == items[want_lb]
			assert ef.contains(q) == (items[want_lb] == q)
		} else {
			assert ef.next_geq(q) == none
			assert !ef.contains(q)
		}
	}
}

fn (mut r Lcg) next_u64() u64 {
	hi := u64(r.next_u32())
	lo := u64(r.next_u32())
	return (hi << 32) | lo
}

fn test_law_elias_fano_sorted_view_oracle() ! {
	// 1. Dense monotone with heavy duplicates (exercises binary search inside large buckets)
	mut rng := Lcg{
		state: u64(0xe11a5f401)
	}
	mut dense := []u64{cap: 512}
	mut cur := u64(0)
	for i in 0 .. 512 {
		if i % 5 != 0 {
			cur += rng.next_u64() % u64(3)
		}
		dense << cur
	}
	mut q_dense := []u64{cap: 256}
	q_dense << 0
	q_dense << max_u64
	for i in 0 .. 254 {
		q_dense << (rng.next_u64() % (cur + 20))
	}
	defer {
		unsafe {
			dense.free()
			q_dense.free()
		}
	}
	check_elias_fano_against_sorted_view(dense, q_dense)!

	// 2. Huge sparse universe including 0, mid gaps, and max_u64
	mut sparse := [u64(0), 1, 2, 1 << 20, 1 << 20, u64(1) << 40, u64(1) << 62, max_u64 - 5, max_u64]
	mut q_sparse := [u64(0), 1, 2, 3, (u64(1) << 20) - 1, u64(1) << 20, (u64(1) << 20) + 1,
		u64(1) << 39, u64(1) << 40, (u64(1) << 62) - 1, u64(1) << 62, max_u64 - 6, max_u64 - 5,
		max_u64 - 1, max_u64]
	defer {
		unsafe {
			sparse.free()
			q_sparse.free()
		}
	}
	check_elias_fano_against_sorted_view(sparse, q_sparse)!

	// 3. Large duplicate run (200 equal non-zero values)
	mut dups := []u64{cap: 200}
	for _ in 0 .. 200 {
		dups << u64(123456789)
	}
	mut q_dups := [u64(0), 123456788, 123456789, 123456790, max_u64]
	defer {
		unsafe {
			dups.free()
			q_dups.free()
		}
	}
	check_elias_fano_against_sorted_view(dups, q_dups)!

	// 4. Clustered l > 0 with large buckets (> 8 elements per high bucket)
	// exercising the in-bucket binary search branch and end-of-bucket fall-through.
	mut clustered := []u64{cap: 302}
	clustered << u64(0)
	for cluster in 1 .. 11 {
		base := u64(cluster) << 16
		for j in 0 .. 30 {
			// Include duplicates and strictly increasing gaps within the same high bucket
			val := if j < 10 { base + u64(100) } else { base + u64(j * 37) }
			clustered << val
		}
	}
	clustered << max_u64
	mut q_clust := []u64{cap: 950}
	for v in clustered {
		if v > 0 {
			q_clust << v - 1
		}
		q_clust << v
		if v < max_u64 {
			q_clust << v + 1
		}
	}
	// Queries strictly after the last element of a bucket (same x_hi, x_lo > max bucket low)
	for cluster in 1 .. 11 {
		q_clust << (u64(cluster) << 16) + u64(60000)
	}
	defer {
		unsafe {
			clustered.free()
			q_clust.free()
		}
	}
	check_elias_fano_against_sorted_view(clustered, q_clust)!
}

fn linear_intersect_oracle_u64(a []u64, b []u64, mut out []u64) int {
	mut ia := 0
	mut ib := 0
	mut n := 0
	for ia < a.len && ib < b.len {
		if a[ia] == b[ib] {
			out[n] = a[ia]
			n++
			ia++
			ib++
		} else if a[ia] < b[ib] {
			ia++
		} else {
			ib++
		}
	}
	return n
}

fn check_sorted_view_intersect_case(sn int, ln int, mut rng Lcg) ! {
	mut a := []u64{cap: sn}
	mut b := []u64{cap: ln}
	cap_out := if sn < ln { sn } else { ln }
	mut got_ab := []u64{len: cap_out + 1}
	mut got_ba := []u64{len: cap_out + 1}
	mut exp := []u64{len: cap_out + 1}
	defer {
		unsafe {
			a.free()
			b.free()
			got_ab.free()
			got_ba.free()
			exp.free()
		}
	}
	mut cur_a := u64(0)
	for _ in 0 .. sn {
		cur_a += rng.next_u64() % u64(40)
		a << cur_a
	}
	mut cur_b := u64(0)
	for _ in 0 .. ln {
		cur_b += rng.next_u64() % u64(8)
		b << cur_b
	}
	sv_a := new_sorted_view[u64](a, collections.compare_u64)!
	sv_b := new_sorted_view[u64](b, collections.compare_u64)!
	n_ab := sv_a.intersect_into(sv_b, mut got_ab)!
	n_ba := sv_b.intersect_into(sv_a, mut got_ba)!
	n_exp := linear_intersect_oracle_u64(a, b, mut exp)
	assert n_ab == n_exp
	assert n_ba == n_exp
	for i in 0 .. n_exp {
		assert got_ab[i] == exp[i]
		assert got_ba[i] == exp[i]
	}
}

fn test_law_sorted_view_intersect_into_linear_oracle() ! {
	mut rng := Lcg{
		state: u64(0x6a110b01)
	}
	small_lens := [0, 1, 4, 16, 64, 512]
	large_lens := [0, 512, 512, 512, 512, 512]
	defer {
		unsafe {
			small_lens.free()
			large_lens.free()
		}
	}
	for idx in 0 .. small_lens.len {
		check_sorted_view_intersect_case(small_lens[idx], large_lens[idx], mut rng)!
	}
}
