module main

import drift_v
import collections.cache
import collections.hash
import base.context as bctx
import base.errors
import x.json2

struct DriftManualClock {
mut:
	now u64
}

fn drift_clock_now(user_data voidptr) u64 {
	if user_data == unsafe { nil } {
		return 0
	}
	clk := unsafe { &DriftManualClock(user_data) }
	return clk.now
}

fn decode_u64_samples(any_val json2.Any) ![]u64 {
	arr := any_val as []json2.Any
	mut out := []u64{cap: arr.len}
	for item in arr {
		match item {
			i64 { out << u64(item) }
			int { out << u64(item) }
			f64 { out << u64(item) }
			else { return error('sample item is not an integer') }
		}
	}
	return out
}

fn drift_s3_set(mut c cache.Cache[u64, int], key u64, val int, weight u64, exp cache.ExpirySpec) ! {
	admitted := c.set(key, val, weight, exp)!
	if !admitted {
		return error('s3fifo unexpectedly rejected admission')
	}
}

fn check_s3fifo_invalid_cfg(cfg cache.CacheConfig) bool {
	if mut c2 := cache.new_cache[u64, int](cfg, hash.hash_u64_key, hash.eq_u64) {
		c2.destroy()
		return false
	} else {
		matched := errors.code_of(err) == cache.err_invalid_config
		errors.destroy_error(err)
		return matched
	}
}

fn run_cache_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false
	mut bool_sec := false

	seed := hash.HashSeed{
		k0: 1
		k1: 2
	}

	match op {
		'lru_eviction' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			samples_any := ctx.when_any(case_id, 'samples')!
			vals := decode_u64_samples(samples_any)!
			defer {
				unsafe { vals.free() }
			}
			mut lru := cache.new_lru_cache[u64, int](cache.LruConfig{
				max_entries: max_e
				max_weight:  max_w
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				lru.destroy()
			}
			lru.set(vals[0], 10, 2)!
			lru.set(vals[1], 20, 2)!
			lru.set(vals[2], 30, 2)!
			_ = lru.get(vals[0])
			lru.set(vals[3], 40, 4)!
			int_out = i64(lru.len())
			int_sec = i64(lru.weight())
			bool_out = lru.peek(vals[1]) != none
			bool_sec = lru.peek(vals[0]) != none
		}
		'lru_peek_no_promote' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			mut lru := cache.new_lru_cache[u64, int](cache.LruConfig{
				max_entries: max_e
				max_weight:  max_w
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				lru.destroy()
			}
			lru.set(1, 10, 2)!
			lru.set(2, 20, 2)!
			int_out = i64(lru.peek(1) or { -1 })
			lru.set(3, 30, 2)!
			bool_out = lru.peek(1) != none
			bool_sec = lru.peek(2) != none
		}
		'lru_oversized' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			bad_w := u64(ctx.when_int(case_id, 'int_input')!)
			mut lru := cache.new_lru_cache[u64, int](cache.LruConfig{
				max_entries: max_e
				max_weight:  max_w
				seed:        seed
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				lru.destroy()
			}
			lru.set(1, 10, 4)!
			if _ := lru.set(2, 20, bad_w) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				unsafe { err.free() }
			}
			int_out = i64(lru.len())
			int_sec = i64(lru.weight())
		}
		'tiny_lfu_admit' {
			width := int(ctx.when_int(case_id, 'int_input')!)
			reset_th := u64(ctx.when_int(case_id, 'int_limit')!)
			mut p := cache.new_tiny_lfu_policy(cache.TinyLfuConfig{
				sketch_width:    width
				reset_threshold: reset_th
				seed:            seed
			})!
			defer {
				p.destroy()
			}
			hot := u64(1001)
			cold := u64(2002)
			for _ in 0 .. 5 {
				p.record_access(hot)!
			}
			p.record_access(cold)!
			bool_out = p.admit(hot, cold)
			bool_sec = p.admit(cold, hot)
		}
		'cache_tiny_lfu_reject' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries:     max_e
				max_weight:      max_w
				admission:       .tiny_lfu
				sketch_width:    16
				reset_threshold: 32
				seed:            seed
				clock:           bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			_ = c.set(1, 10, 2, cache.no_expiry())!
			for _ in 0 .. 5 {
				_ = c.get(1)
			}
			bool_out = c.set(2, 20, 2, cache.no_expiry())!
			bool_sec = c.peek(1) != none
			int_out = i64(c.stats().rejected_by_policy)
		}
		'cache_unset_admission' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			if mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries: max_e
				max_weight:  16
				admission:   .unset
				seed:        seed
				clock:       bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64) {
				c.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				unsafe { err.free() }
			}
			mut zc := cache.Cache[u64, int]{}
			_ = zc.set(1, 10, 1, cache.no_expiry()) or {
				bool_out = errors.code_of(err) == cache.err_uninitialized
				unsafe { err.free() }
				false
			}
		}
		'cache_ttl_expiry' {
			t0 := u64(ctx.when_int(case_id, 'int_input')!)
			ttl := u64(ctx.when_int(case_id, 'int_arg')!)
			t_exp := u64(ctx.when_int(case_id, 'int_limit')!)
			mut clk := &DriftManualClock{
				now: t0
			}
			defer {
				unsafe { free(clk) }
			}
			clk_ref := bctx.new_monotonic_source(drift_clock_now, voidptr(clk), 1)!
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries: 4
				max_weight:  16
				admission:   .always_admit
				seed:        seed
				clock:       clk_ref
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			_ = c.set(1, 10, 2, cache.ttl_expiry(ttl)!)!
			clk.now = t_exp - 1
			bool_out = c.get(1) != none
			clk.now = t_exp
			bool_sec = c.get(1) != none
			int_out = i64(c.stats().expirations)
			int_sec = i64(c.len())
		}
		'cache_clock_regression' {
			t_obs := u64(ctx.when_int(case_id, 'int_input')!)
			t_bad := u64(ctx.when_int(case_id, 'int_arg')!)
			mut clk := &DriftManualClock{
				now: t_obs
			}
			defer {
				unsafe { free(clk) }
			}
			clk_ref := bctx.new_monotonic_source(drift_clock_now, voidptr(clk), 1)!
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries: 4
				max_weight:  16
				admission:   .always_admit
				seed:        seed
				clock:       clk_ref
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			_ = c.set(1, 10, 2, cache.ttl_expiry(500)!)!
			if _ := c.expire(t_bad) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				unsafe { err.free() }
			}
			int_out = i64(c.len())
		}
		'cache_unset_expiry' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries: max_e
				max_weight:  16
				admission:   .always_admit
				seed:        seed
				clock:       bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			if _ := c.set(1, 10, 2, cache.ExpirySpec{}) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				unsafe { err.free() }
			}
			int_out = i64(c.len())
		}
		'cache_stats_conservation' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries: max_e
				max_weight:  max_w
				admission:   .always_admit
				seed:        seed
				clock:       bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			_ = c.set(1, 10, 1, cache.no_expiry())!
			_ = c.set(2, 20, 1, cache.no_expiry())!
			_ = c.set(3, 30, 1, cache.no_expiry())!
			_ = c.get(2)
			_ = c.get(3)
			_ = c.get(99)
			st := c.stats()
			int_out = i64(st.hits)
			int_sec = i64(st.misses)
			int_ter = i64(st.evictions)
			bool_out = st.current_entries == max_e && st.inserts == st.evictions + st.expirations + u64(st.current_entries)
		}
		's3fifo_scan_ghost' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			small_e := int(ctx.when_int(case_id, 'int_arg')!)
			ghost_e := int(ctx.when_int(case_id, 'int_extra')!)
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries:       max_e
				max_weight:        u64(max_e * 4)
				admission:         .s3fifo
				small_max_entries: small_e
				small_max_weight:  u64(small_e * 4)
				ghost_max_entries: ghost_e
				seed:              seed
				clock:             bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			drift_s3_set(mut c, 1, 10, 1, cache.no_expiry())!
			drift_s3_set(mut c, 2, 20, 1, cache.no_expiry())!
			drift_s3_set(mut c, 3, 30, 1, cache.no_expiry())!
			drift_s3_set(mut c, 4, 40, 1, cache.no_expiry())!
			_ = c.get(1)
			// Flood with 12 one-hit-wonder scan keys (100..111) while keeping key 1 hot.
			// After scan: Main=[1], Small=[111,110,109], Ghost=[105,106,107,108].
			for sk := u64(100); sk < 112; sk++ {
				_ = c.get(1)
				drift_s3_set(mut c, sk, int(sk), 1, cache.no_expiry())!
			}
			bool_out = c.peek(1) != none
			// Key 108 is genuinely evicted (absent from cache) and present in Ghost.
			was_absent := c.peek(108) == none
			st_pre := c.stats()
			drift_s3_set(mut c, 108, 1080, 1, cache.no_expiry())!
			st_post := c.stats()
			was_fresh_insert := st_post.inserts == st_pre.inserts + 1
				&& st_post.updates == st_pre.updates
			// Insert 4 cold keys (200..203): non-ghost key 200 is evicted from Small,
			// whereas ghost-promoted key 108 survives in Main.
			drift_s3_set(mut c, 200, 2000, 1, cache.no_expiry())!
			drift_s3_set(mut c, 201, 2010, 1, cache.no_expiry())!
			drift_s3_set(mut c, 202, 2020, 1, cache.no_expiry())!
			drift_s3_set(mut c, 203, 2030, 1, cache.no_expiry())!
			bool_sec = was_absent && was_fresh_insert && c.peek(200) == none
				&& (c.peek(108) or { -1 }) == 1080
			st := c.stats()
			int_out = i64(st.current_entries)
			int_sec = if st.inserts == st.evictions + st.expirations + u64(st.current_entries) {
				i64(1)
			} else {
				i64(0)
			}
		}
		's3fifo_invalid_config' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			if mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries:       max_e
				max_weight:        16
				admission:         .s3fifo
				small_max_entries: 0
				small_max_weight:  4
				ghost_max_entries: 4
				seed:              seed
				clock:             bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64) {
				c.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut all_rejected := true
			all_rejected = all_rejected && check_s3fifo_invalid_cfg(cache.CacheConfig{
				max_entries:       max_e
				max_weight:        16
				admission:         .s3fifo
				small_max_entries: max_e + 1
				small_max_weight:  4
				ghost_max_entries: 4
				seed:              seed
				clock:             bctx.system_monotonic_source()
			})
			all_rejected = all_rejected && check_s3fifo_invalid_cfg(cache.CacheConfig{
				max_entries:       max_e
				max_weight:        16
				admission:         .s3fifo
				small_max_entries: 1
				small_max_weight:  0
				ghost_max_entries: 4
				seed:              seed
				clock:             bctx.system_monotonic_source()
			})
			all_rejected = all_rejected && check_s3fifo_invalid_cfg(cache.CacheConfig{
				max_entries:       max_e
				max_weight:        16
				admission:         .s3fifo
				small_max_entries: 1
				small_max_weight:  17
				ghost_max_entries: 4
				seed:              seed
				clock:             bctx.system_monotonic_source()
			})
			all_rejected = all_rejected && check_s3fifo_invalid_cfg(cache.CacheConfig{
				max_entries:       max_e
				max_weight:        16
				admission:         .s3fifo
				small_max_entries: 1
				small_max_weight:  4
				ghost_max_entries: 0
				seed:              seed
				clock:             bctx.system_monotonic_source()
			})
			bool_out = all_rejected
		}
		's3fifo_weighted_ttl' {
			t0 := u64(ctx.when_int(case_id, 'int_input')!)
			ttl := u64(ctx.when_int(case_id, 'int_arg')!)
			t_exp := u64(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			mut clk := &DriftManualClock{
				now: t0
			}
			defer {
				unsafe { free(clk) }
			}
			clk_ref := bctx.new_monotonic_source(drift_clock_now, voidptr(clk), 1)!
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries:       4
				max_weight:        max_w
				admission:         .s3fifo
				small_max_entries: 1
				small_max_weight:  4
				ghost_max_entries: 4
				seed:              seed
				clock:             clk_ref
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			// Fill weight budget 6 + 2 + 2 = 10; then insert weight 4 with TTL -> triggers
			// weighted eviction of Small keys 2 and 3 (evictions == 2) while keeping Main key 1.
			drift_s3_set(mut c, 1, 100, 6, cache.no_expiry())!
			drift_s3_set(mut c, 2, 200, 2, cache.no_expiry())!
			drift_s3_set(mut c, 3, 300, 2, cache.ttl_expiry(ttl)!)!
			drift_s3_set(mut c, 4, 400, 4, cache.ttl_expiry(ttl)!)!
			evicted_victims := c.peek(2) == none && c.peek(3) == none
			clk.now = t_exp
			_ = c.expire(t_exp)!
			st := c.stats()
			int_out = i64(st.evictions)
			int_sec = i64(st.expirations)
			int_ter = i64(st.current_weight)
			bool_out = evicted_victims && (c.peek(1) or { -1 }) == 100 && st.current_entries == 1
			bool_sec = st.inserts == st.evictions + st.expirations + u64(st.current_entries)
		}
		's3fifo_peek_no_freq' {
			max_e := int(ctx.when_int(case_id, 'int_limit')!)
			max_w := u64(ctx.when_int(case_id, 'int_extra')!)
			mut c := cache.new_cache[u64, int](cache.CacheConfig{
				max_entries:       max_e
				max_weight:        max_w
				admission:         .s3fifo
				small_max_entries: 1
				small_max_weight:  2
				ghost_max_entries: max_e
				seed:              seed
				clock:             bctx.system_monotonic_source()
			}, hash.hash_u64_key, hash.eq_u64)!
			defer {
				c.destroy()
			}
			drift_s3_set(mut c, 1, 10, 2, cache.no_expiry())!
			drift_s3_set(mut c, 2, 20, 2, cache.no_expiry())!
			drift_s3_set(mut c, 3, 30, 2, cache.no_expiry())!
			// Peek key 1 (must NOT increment freq OR alter stats) and get key 2 (increments freq=1).
			st_pre_peek := c.stats()
			int_out = i64(c.peek(1) or { -1 })
			st_post_peek := c.stats()
			peek_stats_unchanged := st_post_peek.hits == st_pre_peek.hits
				&& st_post_peek.misses == st_pre_peek.misses
				&& st_post_peek.evictions == st_pre_peek.evictions
				&& st_post_peek.inserts == st_pre_peek.inserts
			_ = c.get(2)
			// Insert keys 4 and 5 -> evicts Small tail key 1 (freq=0), promotes key 2 to Main.
			drift_s3_set(mut c, 4, 40, 2, cache.no_expiry())!
			drift_s3_set(mut c, 5, 50, 2, cache.no_expiry())!
			st_final := c.stats()
			conserved := st_final.inserts == st_final.evictions + st_final.expirations +
				u64(st_final.current_entries) && st_final.current_entries == max_e
			int_sec = if peek_stats_unchanged && conserved { i64(1) } else { i64(0) }
			bool_out = c.peek(1) != none
			bool_sec = c.peek(2) != none
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['int_tertiary'] = json2.Any(int_ter)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, []string{})
	}
}

fn test_collections_cache_contract() ! {
	cases := [
		'lru-recency-promotion-and-weight-eviction',
		'lru-peek-preserves-recency',
		'lru-oversized-weight-rejected-atomically',
		'tiny-lfu-frequency-admission-and-halving',
		'cache-tiny-lfu-rejects-cold-candidate',
		'cache-unset-admission-and-zero-value-rejected',
		'cache-monotonic-ttl-lazy-and-sweep-expiry',
		'cache-backwards-clock-expire-rejected',
		'cache-unset-expiry-mode-rejected',
		'cache-stats-accounting-conservation',
		's3fifo-scan-resistance-and-ghost-promotion',
		's3fifo-invalid-config-rejected',
		's3fifo-weighted-eviction-and-ttl-expiry',
		's3fifo-peek-preserves-freq-and-stats-conservation',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-cache'
		test:     'tools.drift.tests.collections_cache_drift_test#test_collections_cache_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_cache_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
