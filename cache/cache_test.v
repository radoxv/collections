module cache

import base.context as bctx
import base.errors
import collections.hash
import sync.stdatomic

struct ManualClock {
mut:
	now u64
}

fn manual_clock_now(user_data voidptr) u64 {
	if user_data == unsafe { nil } {
		return 0
	}
	clk := unsafe { &ManualClock(user_data) }
	return clk.now
}

fn test_lru_cache_basics_recency_peek_and_weights() ! {
	seed := hash.HashSeed{
		k0: 0x11
		k1: 0x22
	}
	// Invalid configs
	mut bad_cfg := false
	if mut c := new_lru_cache[u64, int](LruConfig{
		max_entries: 0
		max_weight:  10
		seed:        seed
	}, hash.hash_u64_key, hash.eq_u64) {
		c.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_cfg = true
	}
	assert bad_cfg

	mut bad_fn := false
	if mut c := new_lru_cache[u64, int](LruConfig{
		max_entries: 4
		max_weight:  10
		seed:        seed
	}, unsafe { nil }, hash.eq_u64) {
		c.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_fn = true
	}
	assert bad_fn

	// Zero-value LruCache
	mut zero_lru := LruCache[u64, int]{}
	assert zero_lru.is_empty()
	assert zero_lru.len() == 0
	assert zero_lru.weight() == 0
	assert zero_lru.get(1) == none
	assert zero_lru.peek(1) == none
	assert zero_lru.remove(1) == none
	mut z_err := false
	zero_lru.set(1, 10, 1) or {
		assert errors.code_of(err) == err_uninitialized
		unsafe { err.free() }
		z_err = true
	}
	assert z_err
	zero_lru.clear()
	zero_lru.destroy()

	// Recency promotion and weight eviction
	mut lru := new_lru_cache[u64, int](LruConfig{
		max_entries: 3
		max_weight:  6
		seed:        seed
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		lru.destroy()
	}

	lru.set(1, 10, 2)!
	lru.set(2, 20, 2)!
	lru.set(3, 30, 2)!
	assert lru.len() == 3
	assert lru.weight() == 6

	// get(1) promotes 1 to MRU; order MRU->LRU is [1, 3, 2]
	assert lru.get(1) or { -1 } == 10
	// peek(2) must NOT promote 2 or alter stats
	assert lru.peek(2) or { -1 } == 20
	st_before := lru.stats()
	assert st_before.hits == 1
	assert st_before.misses == 0

	// Insert 4 with weight 4: must evict 2 (w=2) and 3 (w=2), leaving {1, 4}
	lru.set(4, 40, 4)!
	assert lru.len() == 2
	assert lru.weight() == 6
	assert lru.peek(2) == none
	assert lru.peek(3) == none
	assert lru.peek(1) or { -1 } == 10
	assert lru.peek(4) or { -1 } == 40

	// Oversized weight and zero weight rejected atomically
	mut w_zero := false
	lru.set(5, 50, 0) or {
		assert errors.code_of(err) == err_invalid_weight
		unsafe { err.free() }
		w_zero = true
	}
	assert w_zero

	mut w_over := false
	lru.set(5, 50, 7) or {
		assert errors.code_of(err) == err_invalid_weight
		unsafe { err.free() }
		w_over = true
	}
	assert w_over
	assert lru.len() == 2
	assert lru.weight() == 6

	// Update existing key 1 with weight 5 -> evicts 4, keeps 1
	lru.set(1, 100, 5)!
	assert lru.len() == 1
	assert lru.weight() == 5
	assert lru.peek(4) == none
	assert lru.get(1) or { -1 } == 100

	// Remove and clear
	assert lru.remove(1) or { -1 } == 100
	assert lru.is_empty()
	assert lru.weight() == 0

	lru.set(10, 1, 2)!
	lru.set(11, 2, 2)!
	lru.clear()
	assert lru.is_empty()
	assert lru.weight() == 0
	lru.destroy()
	lru.destroy() // idempotent
}

fn test_tiny_lfu_policy_saturation_and_halving() ! {
	seed := hash.HashSeed{
		k0: 0x1234
		k1: 0x5678
	}
	// Invalid configs
	mut bad_w := false
	if mut p := new_tiny_lfu_policy(TinyLfuConfig{
		sketch_width:    12
		reset_threshold: 10
		seed:            seed
	}) {
		p.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_w = true
	}
	assert bad_w

	// Zero-value TinyLfuPolicy
	mut zp := TinyLfuPolicy{}
	assert zp.estimate(1) == 0
	assert !zp.admit(1, 2)
	mut z_err := false
	zp.record_access(1) or {
		assert errors.code_of(err) == err_uninitialized
		unsafe { err.free() }
		z_err = true
	}
	assert z_err
	zp.reset()
	zp.destroy()

	mut p := new_tiny_lfu_policy(TinyLfuConfig{
		sketch_width:    16
		reset_threshold: 30
		seed:            seed
	})!
	defer {
		p.destroy()
	}

	hot := u64(0xaaaa_bbbb_cccc_dddd)
	cold := u64(0x1111_2222_3333_4444)

	// Saturate hot at 15
	for _ in 0 .. 25 {
		p.record_access(hot)!
	}
	assert p.estimate(hot) == 15

	p.record_access(cold)!
	assert p.admit(hot, cold)
	assert !p.admit(cold, hot)

	// Trigger halving at reset_threshold = 30
	for _ in 0 .. 4 {
		p.record_access(cold)!
	}
	// 25 + 1 + 4 = 30 -> halved
	assert p.estimate(hot) < 15

	p.reset()
	assert p.estimate(hot) == 0
	p.destroy()
	p.destroy() // idempotent
}

fn expect_cache_set_err(mut c Cache[u64, int], k u64, v int, w u64, exp ExpirySpec, want_code int) {
	mut got_err := false
	if _ := c.set(k, v, w, exp) {
	} else {
		assert errors.code_of(err) == want_code
		unsafe { err.free() }
		got_err = true
	}
	assert got_err
}

fn assert_cache_set(mut c Cache[u64, int], k u64, v int, w u64, exp ExpirySpec, expected bool) ! {
	got := c.set(k, v, w, exp)!
	assert got == expected
}

fn test_cache_ttl_expiry_and_admission() ! {
	seed := hash.HashSeed{
		k0: 7
		k1: 13
	}
	mut clk := &ManualClock{
		now: 1000
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!

	// Reject unset admission & invalid clock
	mut bad_adm := false
	if mut c := new_cache[u64, int](CacheConfig{
		max_entries: 4
		max_weight:  10
		admission:   .unset
		seed:        seed
		clock:       clk_ref
	}, hash.hash_u64_key, hash.eq_u64) {
		c.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_adm = true
	}
	assert bad_adm

	mut bad_clk := false
	if mut c := new_cache[u64, int](CacheConfig{
		max_entries: 4
		max_weight:  10
		admission:   .always_admit
		seed:        seed
		clock:       bctx.MonotonicClockRef{}
	}, hash.hash_u64_key, hash.eq_u64) {
		c.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_clk = true
	}
	assert bad_clk

	// Zero-value Cache
	mut zc := Cache[u64, int]{}
	assert zc.len() == 0
	assert zc.weight() == 0
	assert zc.get(1) == none
	assert zc.peek(1) == none
	assert zc.remove(1) == none
	assert zc.expire_now() == 0
	expect_cache_set_err(mut zc, 1, 1, 1, no_expiry(), err_uninitialized)

	// ttl_expiry(0) rejected
	mut ttl0_err := false
	if _ := ttl_expiry(0) {
	} else {
		assert errors.code_of(err) == err_invalid_expiry
		unsafe { err.free() }
		ttl0_err = true
	}
	assert ttl0_err

	// TTL expiry & clock regression & overflow
	mut c := new_cache[u64, int](CacheConfig{
		max_entries: 4
		max_weight:  10
		admission:   .always_admit
		seed:        seed
		clock:       clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	// Unset expiry rejected atomically
	expect_cache_set_err(mut c, 1, 10, 1, ExpirySpec{}, err_invalid_expiry)
	assert c.len() == 0

	// TTL overflow rejected atomically
	expect_cache_set_err(mut c, 1, 10, 1, ttl_expiry(max_u64 - 500)!, err_invalid_expiry)
	assert c.len() == 0

	// Insert with TTL=500 at t=1000 -> expires at 1500
	assert_cache_set(mut c, 1, 10, 2, ttl_expiry(500)!, true)!
	assert_cache_set(mut c, 2, 20, 2, no_expiry(), true)!
	clk.now = 1499
	assert c.peek(1) or { -1 } == 10
	assert c.get(1) or { -1 } == 10

	// Exact boundary now == expiry -> lazily expired on get
	clk.now = 1500
	assert c.peek(1) == none
	assert c.get(1) == none
	assert c.len() == 1
	st1 := c.stats()
	assert st1.expirations == 1
	assert st1.misses == 1

	// Backwards clock regression rejected atomically
	mut reg_err := false
	if _ := c.expire(1499) {
	} else {
		assert errors.code_of(err) == err_clock_regression
		unsafe { err.free() }
		reg_err = true
	}
	assert reg_err
	assert c.len() == 1

	// TinyLFU cold rejection
	mut tc := new_cache[u64, int](CacheConfig{
		max_entries:     1
		max_weight:      4
		admission:       .tiny_lfu
		sketch_width:    16
		reset_threshold: 32
		seed:            seed
		clock:           clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		tc.destroy()
	}
	assert_cache_set(mut tc, 100, 1000, 2, no_expiry(), true)!
	for _ in 0 .. 6 {
		assert tc.get(100) or { -1 } == 1000
	}
	// Cold key 200 should be rejected
	assert_cache_set(mut tc, 200, 2000, 2, no_expiry(), false)!
	assert tc.peek(100) or { -1 } == 1000
	assert tc.peek(200) == none
	assert tc.stats().rejected_by_policy == 1
	tc.destroy()
	c.destroy()
	unsafe { free(clk) }
}

struct CacheWorkerArg {
mut:
	cache    Cache[u64, int]
	tid      int
	iters    int
	ok_count i64
}

fn cache_stress_worker(mut arg CacheWorkerArg) {
	mut local_ok := i64(0)
	for i in 0 .. arg.iters {
		k := u64((arg.tid * 17 + i) % 32)
		exp := if i % 3 == 0 {
			ttl_expiry(u64(50_000_000)) or {
				unsafe { err.free() }
				no_expiry()
			}
		} else {
			no_expiry()
		}
		if _ := arg.cache.set(k, i, 1, exp) {
		} else {
			unsafe { err.free() }
		}
		if _ := arg.cache.get(k) {
			local_ok++
		}
		if i % 10 == 0 {
			_ = arg.cache.expire_now()
		}
		if i % 25 == 0 {
			_ = arg.cache.stats()
		}
	}
	stdatomic.store_i64(&arg.ok_count, local_ok)
	arg.cache.destroy()
}

fn test_cache_multithreaded_tsan_stress() ! {
	seed := hash.HashSeed{
		k0: 0x99
		k1: 0xaa
	}
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:     16
		max_weight:      32
		admission:       .tiny_lfu
		sketch_width:    32
		reset_threshold: 128
		seed:            seed
		clock:           bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!

	mut w0 := &CacheWorkerArg{
		cache: c.clone_handle()!
		tid:   0
		iters: 400
	}
	mut w1 := &CacheWorkerArg{
		cache: c.clone_handle()!
		tid:   1
		iters: 400
	}
	mut w2 := &CacheWorkerArg{
		cache: c.clone_handle()!
		tid:   2
		iters: 400
	}
	mut w3 := &CacheWorkerArg{
		cache: c.clone_handle()!
		tid:   3
		iters: 400
	}

	t0 := spawn cache_stress_worker(mut w0)
	t1 := spawn cache_stress_worker(mut w1)
	t2 := spawn cache_stress_worker(mut w2)
	t3 := spawn cache_stress_worker(mut w3)

	t0.wait()
	t1.wait()
	t2.wait()
	t3.wait()

	st := c.stats()
	assert st.current_entries <= 16
	assert st.current_weight <= 32
	assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)

	unsafe {
		free(w0)
		free(w1)
		free(w2)
		free(w3)
	}
	c.destroy()
	c.destroy() // idempotent
}

fn test_weight_max_u64_overflow() ! {
	seed := hash.HashSeed{
		k0: 0x31
		k1: 0x41
	}
	mut lru := new_lru_cache[u64, int](LruConfig{
		max_entries: 2
		max_weight:  max_u64
		seed:        seed
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		lru.destroy()
	}

	lru.set(1, 10, max_u64)!
	lru.set(2, 20, 1)!
	assert lru.len() == 1
	assert lru.weight() == 1
	assert lru.peek(1) == none
	assert lru.peek(2) or { -1 } == 20

	mut clk := &ManualClock{
		now: 1000
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries: 2
		max_weight:  max_u64
		admission:   .always_admit
		seed:        seed
		clock:       clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!

	assert_cache_set(mut c, 1, 10, max_u64, no_expiry(), true)!
	assert_cache_set(mut c, 2, 20, 1, no_expiry(), true)!
	assert c.len() == 1
	assert c.weight() == 1
	assert c.peek(1) == none
	assert c.peek(2) or { -1 } == 20

	c.destroy()
	unsafe { free(clk) }
}

fn test_failed_ttl_overflow_preserves_clock_high_water_mark() ! {
	seed := hash.HashSeed{
		k0: 0x59
		k1: 0x26
	}
	mut clk := &ManualClock{
		now: 1000
	}
	defer {
		unsafe { free(clk) }
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries: 4
		max_weight:  10
		admission:   .always_admit
		seed:        seed
		clock:       clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	assert_cache_set(mut c, 1, 10, 1, no_expiry(), true)!
	clk.now = 2000

	expect_cache_set_err(mut c, 2, 20, 1, ttl_expiry(max_u64)!, err_invalid_expiry)

	// last_now_ns must remain 1000, so expire(1500) succeeds without err_clock_regression.
	removed := c.expire(1500)!
	assert removed == 0
}

fn test_tiny_lfu_rejection_preserves_expired_sibling() ! {
	seed := hash.HashSeed{
		k0: 0x27
		k1: 0x18
	}
	mut clk := &ManualClock{
		now: 1000
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:     3
		max_weight:      10
		admission:       .tiny_lfu
		sketch_width:    32
		reset_threshold: 128
		seed:            seed
		clock:           clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!

	assert_cache_set(mut c, 1, 10, 5, no_expiry(), true)!
	assert_cache_set(mut c, 2, 20, 4, no_expiry(), true)!
	for _ in 0 .. 6 {
		assert c.get(1) or { -1 } == 10
		assert c.get(2) or { -1 } == 20
	}
	assert_cache_set(mut c, 3, 30, 1, ttl_expiry(100)!, true)!

	// Expire key 3 without sweeping yet; live_weight is 9, so inserting weight 2 needs a live victim.
	clk.now = 1200
	assert_cache_set(mut c, 4, 40, 2, no_expiry(), false)!

	st := c.stats()
	assert st.rejected_by_policy == 1
	assert c.len() == 3
	assert c.weight() == 10
	assert st.expirations == 0

	c.destroy()
	unsafe { free(clk) }
}

fn expect_new_cache_err(cfg CacheConfig, want_code int) {
	mut got_err := false
	if mut c := new_cache[u64, int](cfg, hash.hash_u64_key, hash.eq_u64) {
		c.destroy()
	} else {
		assert errors.code_of(err) == want_code
		errors.destroy_error(err)
		got_err = true
	}
	assert got_err
}

fn test_s3fifo_invalid_configs() {
	seed := hash.HashSeed{
		k0: 0x101
		k1: 0x202
	}
	clk := bctx.system_monotonic_source()
	// small_max_entries == 0
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 0
		small_max_weight:  4
		ghost_max_entries: 8
		seed:              seed
		clock:             clk
	}, err_invalid_config)
	// small_max_entries > max_entries
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 9
		small_max_weight:  4
		ghost_max_entries: 8
		seed:              seed
		clock:             clk
	}, err_invalid_config)
	// small_max_weight == 0
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  0
		ghost_max_entries: 8
		seed:              seed
		clock:             clk
	}, err_invalid_config)
	// small_max_weight > max_weight
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  33
		ghost_max_entries: 8
		seed:              seed
		clock:             clk
	}, err_invalid_config)
	// ghost_max_entries == 0
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  4
		ghost_max_entries: 0
		seed:              seed
		clock:             clk
	}, err_invalid_config)
	// Table-sizing overflow on all pointer widths.
	expect_new_cache_err(CacheConfig{
		max_entries:       8
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  4
		ghost_max_entries: max_int
		seed:              seed
		clock:             clk
	}, err_overflow)
	// Explicit i32 ghost-slot range check on 64-bit targets.
	$if x64 {
		expect_new_cache_err(CacheConfig{
			max_entries:       8
			max_weight:        32
			admission:         .s3fifo
			small_max_entries: 2
			small_max_weight:  4
			ghost_max_entries: int(max_i32) + 1
			seed:              seed
			clock:             clk
		}, err_overflow)
	}
}

fn test_s3fifo_ghost_hash_zero_vs_one_and_collisions() ! {
	mut g := new_s3fifo_ghost(4)!
	defer {
		g.destroy()
	}
	g.init_ptrs()!

	// Hash 0 and hash 1 must never alias.
	g.push(0)
	assert !g.consume(1)
	assert g.consume(0)
	assert !g.consume(0)

	g.push(1)
	assert !g.consume(0)
	assert g.consume(1)

	// Duplicate push must not consume extra ring slots or duplicate bucket entries.
	g.push(0x10)
	g.push(0x10)
	assert g.count == 1
	assert g.consume(0x10)
	assert g.count == 0
	assert !g.consume(0x10)

	// Wrapped collision cluster (all hash to same bucket mod 8) + backward-shift delete + consume hole.
	g.push(u64(7))
	g.push(u64(15))
	g.push(u64(23))
	g.push(u64(31))
	assert g.count == 4
	// Consume middle of collision cluster (creates hole in ring + backward-shifts buckets).
	assert g.consume(u64(15))
	assert g.count == 3
	assert g.find_bucket(u64(23)) >= 0
	assert g.find_bucket(u64(31)) >= 0
	// Pushing 39 overwrites ring slot 0 (which holds 7) and preserves 23, 31.
	g.push(u64(39))
	assert !g.consume(u64(7))
	assert g.consume(u64(23))
	assert g.consume(u64(31))
	assert g.consume(u64(39))
	assert g.count == 0
}

fn test_s3fifo_ghost_admission_before_eviction_regression() ! {
	// Exact 6-insertion counterexample: max_entries=2, small_max_entries=1, ghost_max_entries=1.
	// Insert A, B, C (evicts A -> Ghost=[A]), then re-insert A (must consume Ghost=[A] BEFORE
	// evicting B into Ghost, so A enters Main and survives subsequent cold inserts D and E!).
	seed := hash.HashSeed{
		k0: 0x10
		k1: 0x20
	}
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       2
		max_weight:        2
		admission:         .s3fifo
		small_max_entries: 1
		small_max_weight:  1
		ghost_max_entries: 1
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	assert_cache_set(mut c, 1, 10, 1, no_expiry(), true)! // A -> S=[A]
	assert_cache_set(mut c, 2, 20, 1, no_expiry(), true)! // B -> S=[B, A]
	assert_cache_set(mut c, 3, 30, 1, no_expiry(), true)! // C -> evicts A to Ghost=[A]; S=[C, B]
	assert c.peek(1) == none

	st_before := c.stats()
	assert_cache_set(mut c, 1, 11, 1, no_expiry(), true)! // A hits Ghost BEFORE B evicts -> M=[A], S=[C], Ghost=[B]
	st_after := c.stats()
	assert st_after.inserts == st_before.inserts + 1
	assert st_after.updates == st_before.updates

	// Insert cold D and E: Small evicts C then D, while A stays safe in Main!
	assert_cache_set(mut c, 4, 40, 1, no_expiry(), true)! // D -> evicts C from S
	assert_cache_set(mut c, 5, 50, 1, no_expiry(), true)! // E -> evicts D from S
	assert c.peek(1) or { -1 } == 11
	assert c.peek(4) == none
	assert c.peek(5) or { -1 } == 50
}

fn test_s3fifo_scan_resistance_ghost_and_peek_isolation() ! {
	seed := hash.HashSeed{
		k0: 0xaa
		k1: 0xbb
	}
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       4
		max_weight:        16
		admission:         .s3fifo
		small_max_entries: 1
		small_max_weight:  4
		ghost_max_entries: 4
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	// Fill cache: keys 1..4 enter Small (cold start without premature eviction).
	assert_cache_set(mut c, 1, 10, 1, no_expiry(), true)!
	assert_cache_set(mut c, 2, 20, 1, no_expiry(), true)!
	assert_cache_set(mut c, 3, 30, 1, no_expiry(), true)!
	assert_cache_set(mut c, 4, 40, 1, no_expiry(), true)!

	// Hit key 1 via get() -> freq = 1 (will promote from Small to Main).
	// Inspect key 2 ONLY via peek() -> freq stays 0 AND stats stay untouched.
	assert c.get(1) or { -1 } == 10
	st_pre_peek := c.stats()
	assert c.peek(2) or { -1 } == 20
	st_post_peek := c.stats()
	assert st_post_peek.hits == st_pre_peek.hits && st_post_peek.misses == st_pre_peek.misses
	assert c.get(3) or { -1 } == 30

	// Insert key 5 -> Small tail is key 1 (freq=1 -> promotes to Main with freq=0),
	// next Small tail is key 2 (freq=0 -> evicted to Ghost!).
	assert_cache_set(mut c, 5, 50, 1, no_expiry(), true)!
	assert c.peek(1) or { -1 } == 10
	assert c.peek(2) == none

	// Flood with one-hit-wonder scan keys 100..115; keep hitting key 1 so it stays hot in Main.
	// After 100..115: M=[1, 3], S=[115, 114], Ghost=[110, 111, 112, 113].
	for sk := u64(100); sk < 116; sk++ {
		_ = c.get(1)
		assert_cache_set(mut c, sk, int(sk), 1, no_expiry(), true)!
	}
	assert c.peek(1) or { -1 } == 10

	// Key 113 is genuinely evicted and resident in Ghost (NOT resident in cache!).
	assert c.peek(113) == none
	st_pre_ghost := c.stats()
	assert_cache_set(mut c, 113, 1130, 1, no_expiry(), true)!
	st_post_ghost := c.stats()
	assert st_post_ghost.inserts == st_pre_ghost.inserts + 1
	assert st_post_ghost.updates == st_pre_ghost.updates

	// Insert cold scan keys 200, 201, 202: non-ghost cold key 200 is evicted from Small,
	// whereas ghost-promoted key 113 remains resident in Main!
	assert_cache_set(mut c, 200, 2000, 1, no_expiry(), true)!
	assert_cache_set(mut c, 201, 2010, 1, no_expiry(), true)!
	assert_cache_set(mut c, 202, 2020, 1, no_expiry(), true)!
	assert c.peek(200) == none
	assert c.peek(113) or { -1 } == 1130

	st := c.stats()
	assert st.current_entries == 4
	assert st.inserts == st.admitted
	assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)

	// Clear resets both queues and ghost; idempotent destroy.
	c.clear()
	assert c.len() == 0
	assert c.weight() == 0
	c.destroy()
	c.destroy()
}

fn test_s3fifo_single_entry_weights_updates_and_ttl() ! {
	seed := hash.HashSeed{
		k0: 0x33
		k1: 0x44
	}
	// Edge case: max_entries == 1, small_max_entries == 1, max_weight == max_u64.
	mut c1 := new_cache[u64, int](CacheConfig{
		max_entries:       1
		max_weight:        max_u64
		admission:         .s3fifo
		small_max_entries: 1
		small_max_weight:  max_u64
		ghost_max_entries: 1
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c1.destroy()
	}
	assert_cache_set(mut c1, 1, 10, max_u64, no_expiry(), true)!
	assert c1.get(1) or { -1 } == 10
	// Key 1 has freq=1 in Small -> promotes to Main then evicts from Main cleanly.
	assert_cache_set(mut c1, 2, 20, 1, no_expiry(), true)!
	assert c1.len() == 1
	assert c1.weight() == 1
	assert c1.peek(1) == none
	assert c1.peek(2) or { -1 } == 20

	// Weighted + monotonic TTL + updates + regression safety.
	mut clk := &ManualClock{
		now: 1000
	}
	defer {
		unsafe { free(clk) }
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       4
		max_weight:        10
		admission:         .s3fifo
		small_max_entries: 2
		small_max_weight:  4
		ghost_max_entries: 4
		seed:              seed
		clock:             clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	// Heavy entry (weight 6 > small_max_weight 4) routes directly to Main.
	assert_cache_set(mut c, 1, 100, 6, no_expiry(), true)!
	assert_cache_set(mut c, 2, 200, 2, ttl_expiry(500)!, true)!
	assert_cache_set(mut c, 3, 300, 2, ttl_expiry(500)!, true)!
	assert c.len() == 3 && c.weight() == 10

	// Updating key 1 to weight 7 must evict another entry (not itself) and keep weight <= 10.
	assert_cache_set(mut c, 1, 101, 7, no_expiry(), true)!
	assert c.peek(1) or { -1 } == 101
	assert c.weight() <= 10

	// Advance past TTL and verify lazy + sweep expiration and clock regression rejection.
	clk.now = 1500
	expired := c.expire(1500)!
	assert expired >= 1
	assert c.peek(1) or { -1 } == 101
	assert c.len() == 1 && c.weight() == 7

	mut reg := false
	if _ := c.expire(1499) {
	} else {
		assert errors.code_of(err) == err_clock_regression
		errors.destroy_error(err)
		reg = true
	}
	assert reg
	assert c.len() == 1

	expect_cache_set_err(mut c, 9, 90, 0, no_expiry(), err_invalid_weight)
	expect_cache_set_err(mut c, 9, 90, 11, no_expiry(), err_invalid_weight)
	expect_cache_set_err(mut c, 9, 90, 1, ExpirySpec{}, err_invalid_expiry)
	assert c.len() == 1 && c.weight() == 7

	assert c.remove(1) or { -1 } == 101
	assert c.len() == 0 && c.weight() == 0
}

struct S3ConcurrentArg {
mut:
	cache     Cache[u64, int]
	tid       int
	use_ttl   bool
	writes_ok u64
	rejected  u64
	err_count u64
}

fn s3_concurrent_worker(mut arg S3ConcurrentArg) {
	for i in 0 .. 250 {
		k := u64((arg.tid * 37 + i * 7) % 32)
		w := u64((i % 3) + 1)
		exp := if arg.use_ttl && (i % 3 == 0) {
			ttl_expiry(u64(50_000 + (i % 5) * 10_000)) or {
				errors.destroy_error(err)
				arg.err_count++
				no_expiry()
			}
		} else {
			no_expiry()
		}
		if admitted := arg.cache.set(k, arg.tid * 1000 + i, w, exp) {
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
		if i % 25 == 0 {
			_ = arg.cache.expire_now()
		}
		if arg.use_ttl && i % 40 == 1 {
			_ = arg.cache.remove(k)
		}
	}
	arg.cache.destroy()
}

fn test_s3fifo_concurrent_tsan() ! {
	seed := hash.HashSeed{
		k0: 0x55
		k1: 0x66
	}
	// Run 1: no-remove workload verifies exact conservation and zero silent write errors.
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:       16
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 4
		small_max_weight:  8
		ghost_max_entries: 16
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!

	mut w0 := &S3ConcurrentArg{
		cache: c.clone_handle()!
		tid:   0
	}
	mut w1 := &S3ConcurrentArg{
		cache: c.clone_handle()!
		tid:   1
	}
	mut w2 := &S3ConcurrentArg{
		cache: c.clone_handle()!
		tid:   2
	}
	mut w3 := &S3ConcurrentArg{
		cache: c.clone_handle()!
		tid:   3
	}
	t0 := spawn s3_concurrent_worker(mut w0)
	t1 := spawn s3_concurrent_worker(mut w1)
	t2 := spawn s3_concurrent_worker(mut w2)
	t3 := spawn s3_concurrent_worker(mut w3)
	t0.wait()
	t1.wait()
	t2.wait()
	t3.wait()

	total_errs := w0.err_count + w1.err_count + w2.err_count + w3.err_count
	total_rej := w0.rejected + w1.rejected + w2.rejected + w3.rejected
	total_ok := w0.writes_ok + w1.writes_ok + w2.writes_ok + w3.writes_ok
	assert total_errs == 0
	assert total_rej == 0
	assert total_ok == 1000

	st := c.stats()
	assert st.current_entries <= 16
	assert st.current_weight <= 32
	assert st.inserts + st.updates == total_ok
	assert st.inserts == st.admitted
	assert st.inserts == st.evictions + st.expirations + u64(st.current_entries)

	unsafe {
		free(w0)
		free(w1)
		free(w2)
		free(w3)
	}
	c.destroy()
	c.destroy()

	// Run 2: mixed-TTL + remove + expire_now concurrent workload under TSan.
	mut ct := new_cache[u64, int](CacheConfig{
		max_entries:       16
		max_weight:        32
		admission:         .s3fifo
		small_max_entries: 4
		small_max_weight:  8
		ghost_max_entries: 16
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	mut m0 := &S3ConcurrentArg{
		cache:   ct.clone_handle()!
		tid:     0
		use_ttl: true
	}
	mut m1 := &S3ConcurrentArg{
		cache:   ct.clone_handle()!
		tid:     1
		use_ttl: true
	}
	mut m2 := &S3ConcurrentArg{
		cache:   ct.clone_handle()!
		tid:     2
		use_ttl: true
	}
	mut m3 := &S3ConcurrentArg{
		cache:   ct.clone_handle()!
		tid:     3
		use_ttl: true
	}
	mt0 := spawn s3_concurrent_worker(mut m0)
	mt1 := spawn s3_concurrent_worker(mut m1)
	mt2 := spawn s3_concurrent_worker(mut m2)
	mt3 := spawn s3_concurrent_worker(mut m3)
	mt0.wait()
	mt1.wait()
	mt2.wait()
	mt3.wait()

	assert m0.err_count + m1.err_count + m2.err_count + m3.err_count == 0
	assert m0.rejected + m1.rejected + m2.rejected + m3.rejected == 0
	m_ok := m0.writes_ok + m1.writes_ok + m2.writes_ok + m3.writes_ok
	assert m_ok == 1000
	st2 := ct.stats()
	assert st2.current_entries <= 16
	assert st2.current_weight <= 32
	assert st2.inserts + st2.updates == m_ok
	assert st2.inserts == st2.admitted
	ct.clear()
	assert ct.len() == 0 && ct.weight() == 0

	unsafe {
		free(m0)
		free(m1)
		free(m2)
		free(m3)
	}
	ct.destroy()
}

fn verify_update_weight_sweeps_expired_mode(mode AdmissionMode) ! {
	seed := hash.HashSeed{
		k0: 0x771
		k1: 0x882
	}
	mut clk := &ManualClock{
		now: 1000
	}
	defer {
		unsafe { free(clk) }
	}
	clk_ref := bctx.new_monotonic_source(manual_clock_now, voidptr(clk), 1)!
	mut c := new_cache[u64, int](CacheConfig{
		max_entries:     4
		max_weight:      10
		admission:       mode
		sketch_width:    32
		reset_threshold: 128
		seed:            seed
		clock:           clk_ref
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}

	// Order from MRU -> LRU: k2 (live, w=2, ttl=500) -> k1 (ttl=10, w=4) -> k3 (live, w=4, ttl=1000).
	assert_cache_set(mut c, 3, 30, 4, ttl_expiry(1000)!, true)!
	assert_cache_set(mut c, 1, 10, 4, ttl_expiry(10)!, true)!
	assert_cache_set(mut c, 2, 20, 2, ttl_expiry(500)!, true)!

	// Advance clock past k1's expiry (1010) while k2 (1500) and k3 (2000) remain live.
	clk.now = 1020

	// Updating k2 from weight 2 to weight 6 (TTL-to-TTL replacement) needs 4 weight reclaimed:
	// sweeping expired k1 frees 4 weight (live total = 6 + 4 = 10), so live k3 MUST survive
	// with 0 evictions and 1 expiration, and k3's later deadline (2000) remains tracked!
	assert_cache_set(mut c, 2, 21, 6, ttl_expiry(200)!, true)!
	st := c.stats()
	assert c.peek(3) or { -1 } == 30
	assert c.peek(2) or { -1 } == 21
	assert c.peek(1) == none
	assert c.len() == 2
	assert c.weight() == 10
	assert st.evictions == 0
	assert st.expirations == 1

	// Partial sweep insufficient to avoid eviction + update with weight == max_weight:
	// Expire k2 at t=1250, keep k3 (expires 2000), add k4 (no expiry, w=2) and k5 (ttl=10, w=2).
	clk.now = 1250
	assert c.expire(1250)! == 1
	assert c.len() == 1 && c.peek(3) or { -1 } == 30
	assert_cache_set(mut c, 4, 40, 2, no_expiry(), true)!
	assert_cache_set(mut c, 5, 50, 2, ttl_expiry(10)!, true)!
	clk.now = 1270 // k5 expired (w=2), k3 live (w=4), k4 live (w=2)

	// Update k4 from weight 2 to weight 10 (== max_weight): sweeps expired k5 AND evicts live k3!
	assert_cache_set(mut c, 4, 41, 10, no_expiry(), true)!
	st2 := c.stats()
	assert c.len() == 1
	assert c.weight() == 10
	assert c.peek(4) or { -1 } == 41
	assert c.peek(3) == none
	assert c.peek(5) == none
	assert st2.evictions == 1
	assert st2.expirations == 3
}

fn test_cache_update_weight_increase_sweeps_expired_before_eviction() ! {
	verify_update_weight_sweeps_expired_mode(.always_admit)!
	verify_update_weight_sweeps_expired_mode(.tiny_lfu)!
}
