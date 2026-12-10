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
