module tree

import collections

struct LcgRng {
mut:
	state u64
}

fn (mut r LcgRng) next_u64() u64 {
	r.state = r.state * u64(6364136223846793005) + u64(1442695040888963407)
	return r.state
}

fn (mut r LcgRng) next_int(bound int) int {
	return int((r.next_u64() >> 16) % u64(bound))
}

struct BTreeModelEntry {
mut:
	key int
	val int
}

fn btree_model_find(model []BTreeModelEntry, key int) int {
	for i, e in model {
		if e.key == key {
			return i
		}
	}
	return -1
}

fn btree_model_sort(mut model []BTreeModelEntry) {
	for i := 1; i < model.len; i++ {
		cur := model[i]
		mut j := i - 1
		for j >= 0 && model[j].key > cur.key {
			model[j + 1] = model[j]
			j--
		}
		model[j + 1] = cur
	}
}

fn check_btree_order_law(ord int, mut rng LcgRng) ! {
	mut bt := new_btree[int, int](BTreeConfig{
		order:       ord
		max_entries: 128
	}, collections.compare_int)!
	mut model := []BTreeModelEntry{cap: 128}
	mut out := []TreeEntry[int, int]{len: 128}
	defer {
		unsafe {
			model.free()
			out.free()
		}
	}

	for step in 0 .. 400 {
		op := rng.next_int(4)
		key := rng.next_int(60)
		val := step * 7 + rng.next_int(13)
		if op == 0 {
			idx := btree_model_find(model, key)
			if idx < 0 {
				bt.insert(key, val)!
				model << BTreeModelEntry{
					key: key
					val: val
				}
			}
		} else if op == 1 {
			bt.set(key, val)!
			idx := btree_model_find(model, key)
			if idx < 0 {
				model << BTreeModelEntry{
					key: key
					val: val
				}
			} else {
				model[idx].val = val
			}
		} else if op == 2 {
			got := bt.remove(key)
			idx := btree_model_find(model, key)
			if idx < 0 {
				assert got == none
			} else {
				assert (got or { -1 }) == model[idx].val
				model.delete(idx)
			}
		} else {
			mut lo := rng.next_int(60)
			mut hi := rng.next_int(60)
			if lo > hi {
				tmp := lo
				lo = hi
				hi = tmp
			}
			btree_model_sort(mut model)
			mut expected_count := 0
			for e in model {
				if e.key >= lo && e.key < hi {
					expected_count++
				}
			}
			n := bt.range_into(lo, hi, mut out)!
			assert n == expected_count
			mut k := 0
			for e in model {
				if e.key >= lo && e.key < hi {
					assert out[k].key == e.key
					assert out[k].value == e.val
					k++
				}
			}
			mut it := bt.range_iter(lo, hi)!
			mut iter_idx := 0
			for {
				entry, ok := it.next()!
				if !ok {
					break
				}
				assert entry.key == out[iter_idx].key
				assert entry.value == out[iter_idx].value
				iter_idx++
			}
			assert iter_idx == n
			it.destroy()
		}
		assert bt.len() == model.len
	}
	bt.destroy()
}

fn test_btree_model_refinement_law() ! {
	seed := u64(0x5eed_b733_0001)
	mut rng := LcgRng{
		state: seed
	}
	orders := [2, 3, 4]
	defer {
		unsafe { orders.free() }
	}
	for ord in orders {
		check_btree_order_law(ord, mut rng)!
	}
}

struct RadixModelEntry {
mut:
	key string
	val int
}

fn radix_model_find(model []RadixModelEntry, key string) int {
	for i, e in model {
		if e.key == key {
			return i
		}
	}
	return -1
}

fn test_radix_tree_model_refinement_law() ! {
	seed := u64(0x5eed_ad10_0002)
	mut rng := LcgRng{
		state: seed
	}
	keys := [
		'',
		'/',
		'/a',
		'/ab',
		'/abc',
		'/api',
		'/api/v1',
		'/api/v1/u',
		'/api/v1/users',
		'/api/v1/users/42',
		'/api/v2',
		'/api/v2/items',
		'/other',
		'/other/path',
	]
	probes := [
		'',
		'/',
		'/a',
		'/abcd',
		'/api/v1/users/42/profile',
		'/api/v1/us',
		'/api/v2/items/9',
		'/other/path/sub',
		'/missing',
	]
	mut rt := new_radix_tree[int](RadixConfig{
		max_entries:   32
		max_key_bytes: 64
	})!
	mut model := []RadixModelEntry{cap: 32}
	defer {
		unsafe {
			model.free()
			(&array(&keys)).free()
			(&array(&probes)).free()
		}
		rt.destroy()
	}

	for step in 0 .. 300 {
		op := rng.next_int(4)
		k := keys[rng.next_int(keys.len)]
		v := step * 3 + 1
		if op == 0 {
			idx := radix_model_find(model, k)
			if idx < 0 {
				rt.insert(k, v)!
				model << RadixModelEntry{
					key: k
					val: v
				}
			}
		} else if op == 1 {
			rt.set(k, v)!
			idx := radix_model_find(model, k)
			if idx < 0 {
				model << RadixModelEntry{
					key: k
					val: v
				}
			} else {
				model[idx].val = v
			}
		} else if op == 2 {
			got := rt.remove(k)
			idx := radix_model_find(model, k)
			if idx < 0 {
				assert got == none
			} else {
				assert (got or { -1 }) == model[idx].val
				model.delete(idx)
			}
		} else {
			probe := probes[rng.next_int(probes.len)]
			// Linear oracle for longest_prefix.
			mut best_len := -1
			mut best_val := 0
			for e in model {
				if probe.len >= e.key.len && probe.starts_with(e.key) {
					if e.key.len > best_len {
						best_len = e.key.len
						best_val = e.val
					}
				}
			}
			if best_len < 0 {
				assert rt.longest_prefix(probe) == none
			} else {
				m := rt.longest_prefix(probe) or {
					assert false
					PrefixMatch[int]{}
				}
				assert m.matched_len == best_len
				assert m.value == best_val
			}
			// Linear oracle for prefix_count.
			mut pcount := 0
			for e in model {
				if e.key.starts_with(probe) {
					pcount++
				}
			}
			assert rt.prefix_count(probe) == pcount
		}
		assert rt.len() == model.len
	}
}

fn run_interval_law(mut it IntervalTree[int]) ! {
	seed := u64(0x5eed_1a7e_0003)
	mut rng := LcgRng{
		state: seed
	}
	mut model := []IntervalEntry[int]{cap: 128}
	mut out := []IntervalEntry[int]{len: 128}
	defer {
		unsafe {
			model.free()
			out.free()
		}
	}

	for step in 0 .. 300 {
		op := rng.next_int(3)
		if op == 0 && model.len < 100 {
			s := i64(rng.next_int(40))
			e := s + 1 + i64(rng.next_int(20))
			iv := Interval{
				start: s
				end:   e
			}
			id := it.insert(iv, step)!
			model << IntervalEntry[int]{
				id:       id
				interval: iv
				value:    step
			}
		} else if op == 1 && model.len > 0 {
			pick := rng.next_int(model.len)
			target := model[pick]
			rem := it.remove(target.id)!
			assert rem == target.value
			model.delete(pick)
		} else {
			qs := i64(rng.next_int(50))
			qe := qs + 1 + i64(rng.next_int(25))
			q := Interval{
				start: qs
				end:   qe
			}
			mut expected := 0
			for m in model {
				if m.interval.start < q.end && q.start < m.interval.end {
					expected++
				}
			}
			assert it.overlap_count(q)! == expected
			n := it.overlap_into(q, mut out)!
			assert n == expected
			for i in 0 .. n {
				assert out[i].interval.start < q.end && q.start < out[i].interval.end
			}
		}
		assert it.len() == model.len
	}
}

fn test_interval_tree_model_refinement_law() ! {
	mut it := new_interval_tree[int](IntervalTreeConfig{
		max_entries: 128
	})!
	run_interval_law(mut it)!
	it.destroy()
}

fn test_heap_model_refinement_law() ! {
	seed := u64(0x5eed_4ea9_0004)
	mut rng := LcgRng{
		state: seed
	}
	mut hp := new_heap[int](HeapConfig{
		initial_cap: 2
		max_cap:     128
	}, collections.compare_int)!
	mut model := []int{cap: 128}
	defer {
		unsafe { model.free() }
		hp.destroy()
	}

	for _ in 0 .. 300 {
		op := rng.next_int(3)
		if op == 0 && model.len < 128 {
			v := rng.next_int(1000)
			hp.push(v)!
			model << v
		} else if op == 1 && model.len > 0 {
			model.sort(a < b)
			assert (hp.peek() or { -1 }) == model[0]
			got := hp.pop() or { -1 }
			assert got == model[0]
			model[0] = model[model.len - 1]
			model.delete_last()
		} else if model.len > 0 {
			model.sort(a < b)
			nv := rng.next_int(1000)
			old := hp.replace_top(nv)!
			assert old == model[0]
			model[0] = nv
		}
		assert hp.len() == model.len
	}

	model.sort(a < b)
	for exp in model {
		assert (hp.pop() or { -1 }) == exp
	}
	assert hp.is_empty()
}

fn radix_cursor_dfs_collect(cur RadixCursor[int], mut path []u8, mut count_out []int, mut sum_out []i64) ! {
	v, ok := cur.value()!
	if ok {
		count_out[0]++
		sum_out[0] += i64(v)
	}
	cc := cur.child_count()!
	for i in 0 .. cc {
		b := cur.child_byte(i)!
		path << b
		child := cur.child_cursor(i)!
		radix_cursor_dfs_collect(child, mut path, mut count_out, mut sum_out)!
		path.delete_last()
	}
}

fn verify_radix_cursor_probe(rt &RadixTree[int], p string) ! {
	mut c := rt.cursor()!
	mut best_len := -1
	mut best_val := 0
	rv, rok := c.value()!
	if rok {
		best_len = 0
		best_val = rv
	}
	mut matched_all := true
	for i in 0 .. p.len {
		stepped := c.step_byte(p[i])!
		if !stepped.matched {
			matched_all = false
			break
		}
		val, has := c.value()!
		if has {
			best_len = i + 1
			best_val = val
		}
	}
	// Compare longest_prefix tracked via cursor against RadixTree.longest_prefix
	lp := rt.longest_prefix(p)
	if best_len >= 0 {
		m := lp or {
			assert false
			return
		}
		assert m.matched_len == best_len
		assert m.value == best_val
	} else {
		assert lp == none
	}
	// Compare exact get and prefix_count
	expected_pc := rt.prefix_count(p)
	if matched_all {
		assert c.prefix_count()! == expected_pc
		got_v, got_ok := c.value()!
		if exp_v := rt.get(p) {
			assert got_ok && got_v == exp_v
		} else {
			assert !got_ok
		}
	} else {
		assert expected_pc == 0
		assert rt.get(p) == none
	}
	// Also verify step_prefix reaches identical state
	mut c2 := rt.cursor()!
	sp := c2.step_prefix(p)!
	assert sp.matched == matched_all
	if matched_all {
		assert sp.advanced == p.len
		assert c2.depth() == p.len
		assert c2.prefix_count()! == expected_pc
	} else {
		assert sp.advanced == 0
		assert c2.depth() == 0
	}
}

fn test_law_radix_cursor_exhaustive_oracle() ! {
	mut rt := new_radix_tree[int](RadixConfig{
		max_entries:   64
		max_key_bytes: 32
	})!
	defer {
		rt.destroy()
	}
	keys := ['', 'a', 'ab', 'abc', 'abcdef', 'abd', 'abx', 'b', 'ba', 'bar', 'baz', 'bazaar', 'z']
	defer {
		unsafe { (&array(&keys)).free() }
	}
	mut total_sum := i64(0)
	for i, k in keys {
		val := (i + 1) * 17
		rt.insert(k, val)!
		total_sum += i64(val)
	}

	// Verify byte-by-byte cursor parity against RadixTree.get, longest_prefix, and prefix_count
	// across EVERY prefix (including mid-edge positions and non-existent extensions).
	probes := ['', 'a', 'ab', 'abc', 'abcd', 'abcde', 'abcdef', 'abcdefg', 'abd', 'abx', 'aby',
		'b', 'ba', 'bar', 'baz', 'baza', 'bazaa', 'bazaar', 'bazaars', 'z', 'zz', 'x']
	defer {
		unsafe { (&array(&probes)).free() }
	}
	for p in probes {
		verify_radix_cursor_probe(&rt, p)!
	}

	// Exhaustive zero-alloc DFS via child_cursor collects exact count & sum of all keys
	root_cur := rt.cursor()!
	mut path := []u8{cap: 32}
	mut cnt := [0]
	mut sum := [i64(0)]
	defer {
		unsafe {
			path.free()
			cnt.free()
			sum.free()
		}
	}
	radix_cursor_dfs_collect(root_cur, mut path, mut cnt, mut sum)!
	assert cnt[0] == keys.len
	assert sum[0] == total_sum
}
