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
