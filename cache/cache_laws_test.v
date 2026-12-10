module cache

import base.context as bctx
import base.errors
import collections.hash

struct LawRng {
mut:
	state u64
}

fn (mut r LawRng) next_u64() u64 {
	mut x := r.state
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	r.state = x
	return x
}

struct OracleEntry {
mut:
	key    u64
	value  int
	weight u64
}

struct LawClock {
mut:
	now u64
}

fn law_clock_now(user_data voidptr) u64 {
	if user_data == unsafe { nil } {
		return 0
	}
	clk := unsafe { &LawClock(user_data) }
	return clk.now
}

fn oracle_find(entries []OracleEntry, key u64) int {
	for i in 0 .. entries.len {
		if entries[i].key == key {
			return i
		}
	}
	return -1
}

fn oracle_weight(entries []OracleEntry) u64 {
	mut total := u64(0)
	for e in entries {
		total += e.weight
	}
	return total
}

fn oracle_push_front(mut entries []OracleEntry, item OracleEntry) {
	entries << item
	for i := entries.len - 1; i > 0; i-- {
		entries[i] = entries[i - 1]
	}
	entries[0] = item
}

fn oracle_remove_at(mut entries []OracleEntry, idx int) {
	for i := idx; i + 1 < entries.len; i++ {
		entries[i] = entries[i + 1]
	}
	entries.trim(entries.len - 1)
}

fn test_law_lru_cache_model_refinement() ! {
	seed := hash.HashSeed{
		k0: 0xdead
		k1: 0xbeef
	}
	max_entries := 5
	max_weight := u64(12)
	mut lru := new_lru_cache[u64, int](LruConfig{
		max_entries: max_entries
		max_weight:  max_weight
		seed:        seed
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		lru.destroy()
	}

	// Independent ordered list oracle: index 0 = MRU, index len-1 = LRU.
	mut oracle := []OracleEntry{cap: max_entries + 1}
	defer {
		unsafe { oracle.free() }
	}
	mut rng := LawRng{
		state: 0x123456789abcdef1
	}

	for step in 0 .. 500 {
		op := int(rng.next_u64() % 5)
		key := rng.next_u64() % 10
		if op == 0 || op == 1 {
			val := int(step)
			w := (rng.next_u64() % 5) + 1
			lru.set(key, val, w)!

			idx := oracle_find(oracle, key)
			if idx >= 0 {
				mut item := oracle[idx]
				oracle_remove_at(mut oracle, idx)
				item.value = val
				item.weight = w
				oracle_push_front(mut oracle, item)
				for oracle_weight(oracle) > max_weight {
					oracle.trim(oracle.len - 1)
				}
			} else {
				for oracle.len >= max_entries || oracle_weight(oracle) > max_weight - w {
					oracle.trim(oracle.len - 1)
				}
				oracle_push_front(mut oracle, OracleEntry{
					key:    key
					value:  val
					weight: w
				})
			}
		} else if op == 2 {
			got := lru.get(key)
			idx := oracle_find(oracle, key)
			if idx >= 0 {
				assert got or { -1 } == oracle[idx].value
				item := oracle[idx]
				oracle_remove_at(mut oracle, idx)
				oracle_push_front(mut oracle, item)
			} else {
				assert got == none
			}
		} else if op == 3 {
			got := lru.peek(key)
			idx := oracle_find(oracle, key)
			if idx >= 0 {
				assert got or { -1 } == oracle[idx].value
			} else {
				assert got == none
			}
		} else {
			got := lru.remove(key)
			idx := oracle_find(oracle, key)
			if idx >= 0 {
				assert got or { -1 } == oracle[idx].value
				oracle_remove_at(mut oracle, idx)
			} else {
				assert got == none
			}
		}

		assert lru.len() == oracle.len
		assert lru.weight() == oracle_weight(oracle)
		assert lru.len() <= max_entries
		assert lru.weight() <= max_weight
	}
}

fn law_cache_set(mut c Cache[u64, int], k u64, v int, w u64, exp ExpirySpec) ! {
	_ = c.set(k, v, w, exp)!
}

fn test_law_cache_bounds_monotonic_ttl_and_stats_conservation() ! {
	seed := hash.HashSeed{
		k0: 0x42
		k1: 0x99
	}
	mut clk := &LawClock{
		now: 1000
	}
	clk_ref := bctx.new_monotonic_source(law_clock_now, voidptr(clk), 1)!
	max_entries := 4
	max_weight := u64(10)

	mut c := new_cache[u64, int](CacheConfig{
		max_entries: max_entries
		max_weight:  max_weight
		admission:   .always_admit
		seed:        seed
		clock:       clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	mut rng := LawRng{
		state: 0x9e3779b97f4a7c15
	}
	for step in 0 .. 300 {
		clk.now += rng.next_u64() % 200
		k := rng.next_u64() % 12
		op := int(rng.next_u64() % 4)
		if op == 0 {
			w := (rng.next_u64() % 4) + 1
			ttl := (rng.next_u64() % 300) + 1
			law_cache_set(mut c, k, step, w, ttl_expiry(ttl)!)!
		} else if op == 1 {
			_ = c.get(k)
		} else if op == 2 {
			_ = c.peek(k)
		} else {
			_ = c.expire_now()
		}

		st := c.stats()
		assert st.current_entries >= 0 && st.current_entries <= max_entries
		assert st.current_weight <= max_weight
		assert st.inserts == st.admitted
		assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)
	}

	// Regression check
	cur := clk.now
	mut reg := false
	if _ := c.expire(cur - 1) {
	} else {
		assert errors.code_of(err) == err_clock_regression
		unsafe { err.free() }
		reg = true
	}
	assert reg
	c.destroy()
	unsafe { free(clk) }
}

struct LawStressArg {
mut:
	cache Cache[u64, int]
	tid   int
}

fn law_stress_worker(mut arg LawStressArg) {
	mut rng := LawRng{
		state: u64(arg.tid + 1) * u64(0x9e3779b97f4a7c15)
	}
	for i in 0 .. 300 {
		k := rng.next_u64() % 24
		w := (rng.next_u64() % 3) + 1
		if _ := arg.cache.set(k, i, w, no_expiry()) {
		} else {
			unsafe { err.free() }
		}
		_ = arg.cache.get(k)
		_ = arg.cache.peek(k)
		if i % 20 == 0 {
			_ = arg.cache.expire_now()
		}
	}
	arg.cache.destroy()
}

fn test_law_cache_concurrent_tsan_invariants() ! {
	seed := hash.HashSeed{
		k0: 1
		k1: 2
	}
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:     8
		max_weight:      16
		admission:       .tiny_lfu
		sketch_width:    16
		reset_threshold: 64
		seed:            seed
		clock:           bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!

	mut a0 := &LawStressArg{
		cache: c.clone_handle()!
		tid:   0
	}
	mut a1 := &LawStressArg{
		cache: c.clone_handle()!
		tid:   1
	}
	mut a2 := &LawStressArg{
		cache: c.clone_handle()!
		tid:   2
	}
	t0 := spawn law_stress_worker(mut a0)
	t1 := spawn law_stress_worker(mut a1)
	t2 := spawn law_stress_worker(mut a2)
	t0.wait()
	t1.wait()
	t2.wait()

	st := c.stats()
	assert st.current_entries >= 0 && st.current_entries <= 8
	assert st.current_weight <= 16
	assert st.inserts == st.admitted
	assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)

	unsafe {
		free(a0)
		free(a1)
		free(a2)
	}
	c.destroy()
}
