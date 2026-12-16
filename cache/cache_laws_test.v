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

// ============================================================================
// Independent S3-FIFO Model Refinement Oracle (Small / Main / Ghost + Weights + TTL)
// ============================================================================

struct S3OracleItem {
mut:
	key        u64
	value      int
	weight     u64
	hash       u64
	freq       u8
	has_expiry bool
	expiry_ns  u64
}

struct S3Oracle {
mut:
	small             []S3OracleItem
	main              []S3OracleItem
	ghost             []u64
	ghost_occ         []bool
	ghost_head        int
	max_entries       int
	max_weight        u64
	small_max_entries int
	small_max_weight  u64
	ghost_cap         int
	last_now_ns       u64
	hits              u64
	misses            u64
	inserts           u64
	updates           u64
	evictions         u64
	expirations       u64
	admitted          u64
	builder           hash.HashBuilder
}

fn new_s3_oracle(max_e int, max_w u64, small_e int, small_w u64, ghost_cap int, seed hash.HashSeed) S3Oracle {
	return S3Oracle{
		small:             []S3OracleItem{cap: max_e + 1}
		main:              []S3OracleItem{cap: max_e + 1}
		ghost:             []u64{len: ghost_cap, init: u64(0)}
		ghost_occ:         []bool{len: ghost_cap, init: false}
		ghost_head:        0
		max_entries:       max_e
		max_weight:        max_w
		small_max_entries: small_e
		small_max_weight:  small_w
		ghost_cap:         ghost_cap
		builder:           hash.new_hash_builder(seed)
	}
}

fn (mut o S3Oracle) destroy() {
	unsafe {
		o.small.free()
		o.main.free()
		o.ghost.free()
		o.ghost_occ.free()
	}
}

fn s3_list_weight(xs []S3OracleItem) u64 {
	mut w := u64(0)
	for x in xs {
		w += x.weight
	}
	return w
}

fn s3_list_find(xs []S3OracleItem, key u64) int {
	for i in 0 .. xs.len {
		if xs[i].key == key {
			return i
		}
	}
	return -1
}

fn s3_list_push_front(mut xs []S3OracleItem, item S3OracleItem) {
	xs << item
	for i := xs.len - 1; i > 0; i-- {
		xs[i] = xs[i - 1]
	}
	xs[0] = item
}

fn s3_list_remove_at(mut xs []S3OracleItem, idx int) S3OracleItem {
	item := xs[idx]
	for i := idx; i + 1 < xs.len; i++ {
		xs[i] = xs[i + 1]
	}
	xs.trim(xs.len - 1)
	return item
}

fn (mut o S3Oracle) ghost_consume(h u64) bool {
	for i in 0 .. o.ghost.len {
		if o.ghost_occ[i] && o.ghost[i] == h {
			o.ghost_occ[i] = false
			o.ghost[i] = 0
			return true
		}
	}
	return false
}

fn (mut o S3Oracle) ghost_push(h u64) {
	for i in 0 .. o.ghost.len {
		if o.ghost_occ[i] && o.ghost[i] == h {
			return
		}
	}
	o.ghost[o.ghost_head] = h
	o.ghost_occ[o.ghost_head] = true
	o.ghost_head++
	if o.ghost_head == o.ghost_cap {
		o.ghost_head = 0
	}
}

fn (o &S3Oracle) total_len() int {
	return o.small.len + o.main.len
}

fn (o &S3Oracle) total_weight() u64 {
	return s3_list_weight(o.small) + s3_list_weight(o.main)
}

fn (mut o S3Oracle) sweep_expired(now_ns u64) int {
	mut removed := 0
	mut i := 0
	for i < o.small.len {
		if o.small[i].has_expiry && o.small[i].expiry_ns <= now_ns {
			s3_list_remove_at(mut o.small, i)
			o.expirations++
			removed++
		} else {
			i++
		}
	}
	i = 0
	for i < o.main.len {
		if o.main[i].has_expiry && o.main[i].expiry_ns <= now_ns {
			s3_list_remove_at(mut o.main, i)
			o.expirations++
			removed++
		} else {
			i++
		}
	}
	return removed
}

fn (mut o S3Oracle) evict_one(eff u64) {
	for o.total_len() > 0 {
		prefer_small := (o.small.len >= o.small_max_entries
			|| s3_list_weight(o.small) > o.small_max_weight) && o.small.len > 0
		if prefer_small || (o.main.len == 0 && o.small.len > 0) {
			mut item := s3_list_remove_at(mut o.small, o.small.len - 1)
			if item.has_expiry && item.expiry_ns <= eff {
				o.expirations++
				return
			}
			if item.freq > 0 {
				item.freq = 0
				s3_list_push_front(mut o.main, item)
				continue
			}
			o.ghost_push(item.hash)
			o.evictions++
			return
		} else if o.main.len > 0 {
			mut item := s3_list_remove_at(mut o.main, o.main.len - 1)
			if item.has_expiry && item.expiry_ns <= eff {
				o.expirations++
				return
			}
			if item.freq > 0 {
				item.freq--
				s3_list_push_front(mut o.main, item)
				continue
			}
			o.evictions++
			return
		}
	}
}

fn (mut o S3Oracle) get(key u64, now_ns u64) ?int {
	eff := if now_ns > o.last_now_ns { now_ns } else { o.last_now_ns }
	o.last_now_ns = eff
	si := s3_list_find(o.small, key)
	if si >= 0 {
		if o.small[si].has_expiry && o.small[si].expiry_ns <= eff {
			s3_list_remove_at(mut o.small, si)
			o.expirations++
			o.misses++
			return none
		}
		if o.small[si].freq < 3 {
			o.small[si].freq++
		}
		o.hits++
		return o.small[si].value
	}
	mi := s3_list_find(o.main, key)
	if mi >= 0 {
		if o.main[mi].has_expiry && o.main[mi].expiry_ns <= eff {
			s3_list_remove_at(mut o.main, mi)
			o.expirations++
			o.misses++
			return none
		}
		if o.main[mi].freq < 3 {
			o.main[mi].freq++
		}
		o.hits++
		return o.main[mi].value
	}
	o.misses++
	return none
}

fn (mut o S3Oracle) peek(key u64, now_ns u64) ?int {
	eff := if now_ns > o.last_now_ns { now_ns } else { o.last_now_ns }
	o.last_now_ns = eff
	si := s3_list_find(o.small, key)
	if si >= 0 {
		if o.small[si].has_expiry && o.small[si].expiry_ns <= eff {
			return none
		}
		return o.small[si].value
	}
	mi := s3_list_find(o.main, key)
	if mi >= 0 {
		if o.main[mi].has_expiry && o.main[mi].expiry_ns <= eff {
			return none
		}
		return o.main[mi].value
	}
	return none
}

fn (mut o S3Oracle) set(key u64, val int, weight u64, has_exp bool, ttl_ns u64, now_ns u64) {
	eff := if now_ns > o.last_now_ns { now_ns } else { o.last_now_ns }
	o.last_now_ns = eff
	exp_ns := if has_exp { eff + ttl_ns } else { u64(0) }
	h := hash.hash_u64_key(o.builder, key)
	si := s3_list_find(o.small, key)
	mi := if si < 0 { s3_list_find(o.main, key) } else { -1 }
	if si >= 0 || mi >= 0 {
		in_small := si >= 0
		item_cur := if in_small { o.small[si] } else { o.main[mi] }
		if !(item_cur.has_expiry && item_cur.expiry_ns <= eff) {
			mut item := if in_small {
				s3_list_remove_at(mut o.small, si)
			} else {
				s3_list_remove_at(mut o.main, mi)
			}
			if o.total_weight() > o.max_weight - weight {
				o.sweep_expired(eff)
				for o.total_weight() > o.max_weight - weight && o.total_len() > 0 {
					o.evict_one(eff)
				}
			}
			item.value = val
			item.weight = weight
			item.has_expiry = has_exp
			item.expiry_ns = exp_ns
			if item.freq < 3 {
				item.freq++
			}
			if !in_small || weight > o.small_max_weight {
				s3_list_push_front(mut o.main, item)
			} else {
				s3_list_push_front(mut o.small, item)
			}
			o.updates++
			return
		}
		if in_small {
			s3_list_remove_at(mut o.small, si)
		} else {
			s3_list_remove_at(mut o.main, mi)
		}
		o.expirations++
	}
	in_ghost := o.ghost_consume(h)
	if o.total_len() >= o.max_entries || o.total_weight() > o.max_weight - weight {
		o.sweep_expired(eff)
	}
	for (o.total_len() >= o.max_entries || o.total_weight() > o.max_weight - weight)
		&& o.total_len() > 0 {
		o.evict_one(eff)
	}
	new_item := S3OracleItem{
		key:        key
		value:      val
		weight:     weight
		hash:       h
		freq:       0
		has_expiry: has_exp
		expiry_ns:  exp_ns
	}
	if in_ghost || weight > o.small_max_weight {
		s3_list_push_front(mut o.main, new_item)
	} else {
		s3_list_push_front(mut o.small, new_item)
	}
	o.inserts++
	o.admitted++
}

fn (mut o S3Oracle) remove(key u64) ?int {
	si := s3_list_find(o.small, key)
	if si >= 0 {
		return s3_list_remove_at(mut o.small, si).value
	}
	mi := s3_list_find(o.main, key)
	if mi >= 0 {
		return s3_list_remove_at(mut o.main, mi).value
	}
	return none
}

fn (mut o S3Oracle) clear() {
	o.small.trim(0)
	o.main.trim(0)
	for i in 0 .. o.ghost.len {
		o.ghost[i] = 0
		o.ghost_occ[i] = false
	}
	o.ghost_head = 0
}

fn run_s3fifo_oracle_law(max_e int, max_w u64, small_e int, small_w u64, ghost_cap int, seed_u64 u64) ! {
	seed := hash.HashSeed{
		k0: 0xdeadbeef
		k1: 0xcafebabe
	}
	mut clk := &LawClock{
		now: 1000
	}
	defer {
		unsafe { free(clk) }
	}
	clk_ref := bctx.new_monotonic_source(law_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       max_e
		max_weight:        max_w
		admission:         .s3fifo
		small_max_entries: small_e
		small_max_weight:  small_w
		ghost_max_entries: ghost_cap
		seed:              seed
		clock:             clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}
	mut oracle := new_s3_oracle(max_e, max_w, small_e, small_w, ghost_cap, seed)
	defer {
		oracle.destroy()
	}
	mut rng := LawRng{
		state: seed_u64
	}
	for step in 0 .. 1200 {
		clk.now += rng.next_u64() % 120
		op := int(rng.next_u64() % 100)
		key := rng.next_u64() % u64(max_e * 3 + 2)
		if op < 45 {
			w := (rng.next_u64() % max_w) + 1
			use_ttl := (rng.next_u64() % 2) == 0
			ttl := (rng.next_u64() % 400) + 1
			exp := if use_ttl { ttl_expiry(ttl)! } else { no_expiry() }
			law_cache_set(mut c, key, step, w, exp)!
			oracle.set(key, step, w, use_ttl, ttl, clk.now)
		} else if op < 75 {
			got := c.get(key)
			want := oracle.get(key, clk.now)
			if wv := want {
				assert (got or { -999999 }) == wv
			} else {
				assert got == none
			}
		} else if op < 85 {
			got := c.peek(key)
			want := oracle.peek(key, clk.now)
			if wv := want {
				assert (got or { -999999 }) == wv
			} else {
				assert got == none
			}
		} else if op < 93 {
			got := c.remove(key)
			want := oracle.remove(key)
			if wv := want {
				assert (got or { -999999 }) == wv
			} else {
				assert got == none
			}
		} else if op < 98 {
			rem_c := c.expire_now()
			eff := if clk.now > oracle.last_now_ns { clk.now } else { oracle.last_now_ns }
			oracle.last_now_ns = eff
			rem_o := oracle.sweep_expired(eff)
			assert rem_c == rem_o
		} else {
			c.clear()
			oracle.clear()
		}

		st := c.stats()
		assert st.current_entries == oracle.total_len()
		assert st.current_weight == oracle.total_weight()
		assert st.current_entries <= max_e
		assert st.current_weight <= max_w
		assert st.hits == oracle.hits
		assert st.misses == oracle.misses
		assert st.inserts == oracle.inserts
		assert st.updates == oracle.updates
		assert st.evictions == oracle.evictions
		assert st.expirations == oracle.expirations
		assert st.admitted == oracle.admitted
	}
}

fn test_law_s3fifo_independent_oracle_refinement() ! {
	run_s3fifo_oracle_law(6, 15, 2, 5, 5, 0x1122334455667788)!
	run_s3fifo_oracle_law(1, 4, 1, 4, 2, 0x99aabbccddeeff01)!
	run_s3fifo_oracle_law(2, 2, 1, 1, 1, 0x5555666677778889)!
	run_s3fifo_oracle_law(10, 20, 1, 3, 10, 0xfedcba9876543211)!
}

// Policy-level S3-FIFO law independent of internal queue mechanics:
// hot keys repeatedly hit survive an arbitrarily large one-hit-wonder scan burst,
// while never-read cold keys are evicted within max_entries subsequent cold inserts.
fn test_law_s3fifo_policy_scan_resistance_and_cold_eviction() ! {
	seed := hash.HashSeed{
		k0: 0x77
		k1: 0x88
	}
	cap := 16
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       cap
		max_weight:        u64(cap)
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  2
		ghost_max_entries: cap
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}
	// Establish 8 hot keys.
	for k := u64(1); k <= 8; k++ {
		law_cache_set(mut c, k, int(k * 10), 1, no_expiry())!
		assert c.get(k) or { -1 } == int(k * 10)
	}
	// Insert a never-read cold probe key 999 and then flood with 100 unique one-hit wonders.
	law_cache_set(mut c, 999, 9990, 1, no_expiry())!
	for sk := u64(10_000); sk < 10_100; sk++ {
		for k := u64(1); k <= 8; k++ {
			_ = c.get(k)
		}
		law_cache_set(mut c, sk, int(sk), 1, no_expiry())!
	}
	// Never-read probe key must be evicted; all 8 hot keys must survive.
	assert c.peek(999) == none
	for k := u64(1); k <= 8; k++ {
		assert c.peek(k) or { -1 } == int(k * 10)
	}
}

struct S3LawStressArg {
mut:
	cache     Cache[u64, int]
	tid       int
	writes_ok u64
	rejected  u64
	err_count u64
}

fn s3_law_stress_worker(mut arg S3LawStressArg) {
	mut rng := LawRng{
		state: u64(arg.tid + 1) * u64(0x9e3779b97f4a7c15)
	}
	for i in 0 .. 300 {
		k := rng.next_u64() % 24
		w := (rng.next_u64() % 3) + 1
		if admitted := arg.cache.set(k, i, w, no_expiry()) {
			if admitted {
				arg.writes_ok++
			} else {
				arg.rejected++
			}
		} else {
			arg.err_count++
			errors.destroy_error(err)
		}
		_ = arg.cache.get(k)
		_ = arg.cache.peek(k)
		if i % 20 == 0 {
			_ = arg.cache.expire_now()
		}
	}
	arg.cache.destroy()
}

fn test_law_s3fifo_concurrent_tsan_invariants() ! {
	seed := hash.HashSeed{
		k0: 7
		k1: 8
	}
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       8
		max_weight:        16
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  4
		ghost_max_entries: 8
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!

	mut a0 := &S3LawStressArg{
		cache: c.clone_handle()!
		tid:   0
	}
	mut a1 := &S3LawStressArg{
		cache: c.clone_handle()!
		tid:   1
	}
	mut a2 := &S3LawStressArg{
		cache: c.clone_handle()!
		tid:   2
	}
	t0 := spawn s3_law_stress_worker(mut a0)
	t1 := spawn s3_law_stress_worker(mut a1)
	t2 := spawn s3_law_stress_worker(mut a2)
	t0.wait()
	t1.wait()
	t2.wait()

	assert a0.err_count + a1.err_count + a2.err_count == 0
	assert a0.rejected + a1.rejected + a2.rejected == 0
	total_ok := a0.writes_ok + a1.writes_ok + a2.writes_ok
	assert total_ok == 900

	st := c.stats()
	assert st.current_entries >= 0 && st.current_entries <= 8
	assert st.current_weight <= 16
	assert st.inserts + st.updates == total_ok
	assert st.inserts == st.admitted
	assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)

	unsafe {
		free(a0)
		free(a1)
		free(a2)
	}
	c.destroy()
}
