module main

import base.errors
import collections
import collections.hash
import collections.queue
import collections.search
import time

const bench_seed = u64(0x9e3779b97f4a7c15)
const hash_seed_k0 = u64(0x0706050403020100)
const hash_seed_k1 = u64(0x0f0e0d0c0b0a0908)
const warmup_trials = 1
const measured_trials = 7

struct BenchRow {
	suite     string
	name      string
	n         int
	ops       int
	median_ns f64
	iqr_ns    f64
	min_ns    f64
	max_ns    f64
	checksum  u64
}

struct SplitMix64 {
mut:
	state u64
}

fn (mut r SplitMix64) next() u64 {
	r.state += u64(0x9e3779b97f4a7c15)
	mut z := r.state
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

fn splitmix64_at(seed u64) u64 {
	mut r := SplitMix64{
		state: seed
	}
	return r.next()
}

fn sort_f64_inplace(mut arr []f64) {
	for i := 1; i < arr.len; i++ {
		key := arr[i]
		mut j := i - 1
		for j >= 0 && arr[j] > key {
			arr[j + 1] = arr[j]
			j--
		}
		arr[j + 1] = key
	}
}

fn compute_row(suite string, name string, n int, ops int, mut samples []f64, checksum u64) BenchRow {
	sort_f64_inplace(mut samples)
	// For 7 measured trials, s[3] is median and s[1], s[5] are lower/upper quartiles.
	q1 := samples[1]
	med := samples[3]
	q3 := samples[5]
	return BenchRow{
		suite:     suite
		name:      name
		n:         n
		ops:       ops
		median_ns: med
		iqr_ns:    q3 - q1
		min_ns:    samples[0]
		max_ns:    samples[samples.len - 1]
		checksum:  checksum
	}
}

fn print_row(r BenchRow) {
	unsafe {
		C.printf(c'%-8s | %-28s | %6d | %7d | %10.2f | %9.2f | %9.2f | %9.2f | %llu\n',
			&char(r.suite.str), &char(r.name.str), r.n, r.ops, r.median_ns, r.iqr_ns,
			r.min_ns, r.max_ns, r.checksum)
	}
}

// ============================================================================
// Suite 1: collections.hash vs native V map[u64]u64
// ============================================================================

fn build_hash_workload(n int, query_count int) ([]u64, []u64, []u64) {
	mut keys := []u64{cap: n}
	mut vals := []u64{cap: n}
	mut queries := []u64{cap: query_count}

	// SplitMix64 is a bijection on u64: single-step inputs 1..n are unique present keys,
	// and single-step inputs n+1..n+query_count are disjoint absent keys.
	for i in 0 .. n {
		k := splitmix64_at(u64(i + 1))
		v := splitmix64_at(u64(i + 1) ^ u64(0xdeadbeefcafebabe)) | u64(1)
		keys << k
		vals << v
	}

	mut rng := SplitMix64{
		state: bench_seed ^ u64(n)
	}
	half := query_count / 2
	for _ in 0 .. half {
		idx := int(rng.next() % u64(n))
		queries << keys[idx]
	}
	for i in 0 .. (query_count - half) {
		queries << splitmix64_at(u64(n + i + 1))
	}

	// Deterministic Fisher-Yates shuffle of queries.
	for i := queries.len - 1; i > 0; i-- {
		j := int(rng.next() % u64(i + 1))
		tmp := queries[i]
		queries[i] = queries[j]
		queries[j] = tmp
	}
	return keys, vals, queries
}

fn bench_hash_suite(n int, query_count int, mut rows []BenchRow) ! {
	keys, vals, queries := build_hash_workload(n, query_count)
	defer {
		unsafe {
			keys.free()
			vals.free()
			queries.free()
		}
	}

	cfg := hash.HashMapConfig{
		initial_cap:  n * 2
		max_cap:      n * 2
		max_load_num: 3
		max_load_den: 4
		seed:         hash.HashSeed{
			k0: hash_seed_k0
			k1: hash_seed_k1
		}
	}

	mut hm := hash.new_hash_map[u64, u64](cfg, hash.hash_u64_key, hash.eq_u64)!
	defer {
		hm.destroy()
	}
	mut rh := hash.new_robin_hood_map[u64, u64](cfg, hash.hash_u64_key, hash.eq_u64)!
	defer {
		rh.destroy()
	}
	mut vm := map[u64]u64{}
	defer {
		unsafe { vm.free() }
	}

	for i in 0 .. n {
		hm.insert(keys[i], vals[i])!
		rh.insert(keys[i], vals[i])!
		vm[keys[i]] = vals[i]
	}

	// Quality-equivalence check before timing.
	mut expected_sum := u64(0)
	for q in queries {
		v_vm := vm[q] or { u64(0) }
		v_hm := hm.get(q) or { u64(0) }
		v_rh := rh.get(q) or { u64(0) }
		assert v_hm == v_vm
		assert v_rh == v_vm
		expected_sum += v_vm
	}

	// 1) hash.HashMap[u64, u64]
	mut samples_hm := []f64{cap: measured_trials}
	defer {
		unsafe { samples_hm.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			if v := hm.get(q) {
				sum += v
			}
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_hm << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('hash', 'HashMap[u64,u64]', n, query_count, mut samples_hm, expected_sum)

	// 2) hash.RobinHoodMap[u64, u64]
	mut samples_rh := []f64{cap: measured_trials}
	defer {
		unsafe { samples_rh.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			if v := rh.get(q) {
				sum += v
			}
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_rh << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('hash', 'RobinHoodMap[u64,u64]', n, query_count, mut samples_rh,
		expected_sum)

	// 3) native V map[u64]u64
	mut samples_vm := []f64{cap: measured_trials}
	defer {
		unsafe { samples_vm.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			if v := vm[q] {
				sum += v
			}
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_vm << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('hash', 'V native map[u64]u64', n, query_count, mut samples_vm,
		expected_sum)
}

// ============================================================================
// Suite 2: collections.search static layouts
// ============================================================================

fn build_search_workload(n int, query_count int) ([]int, []int) {
	mut items := []int{cap: n}
	mut rng := SplitMix64{
		state: bench_seed ^ u64(n) ^ u64(0x5555)
	}
	mut cur := 10
	for _ in 0 .. n {
		// Step by 0, 1, or 2 so duplicates and gaps both appear deterministically.
		cur += int(rng.next() % 3)
		items << cur
	}

	mut queries := []int{cap: query_count}
	max_val := items[n - 1]
	for i in 0 .. query_count {
		kind := i & 3
		if kind == 0 {
			// Exact hit (may land on a duplicate run).
			idx := int(rng.next() % u64(n))
			queries << items[idx]
		} else if kind == 1 {
			// Miss or hit in [0, max_val + 20].
			queries << int(rng.next() % u64(max_val + 20))
		} else if kind == 2 {
			// Below minimum.
			queries << 0
		} else {
			// Above maximum.
			queries << max_val + 100
		}
	}
	return items, queries
}

fn bench_search_suite(n int, query_count int, mut rows []BenchRow) ! {
	items, queries := build_search_workload(n, query_count)
	defer {
		unsafe {
			items.free()
			queries.free()
		}
	}

	sv := search.new_sorted_view[int](items, collections.compare_int)!
	mut ey := search.new_eytzinger[int](items, collections.compare_int)!
	defer {
		ey.destroy()
	}
	mut bt4 := search.new_implicit_btree[int](items, 4, collections.compare_int)!
	defer {
		bt4.destroy()
	}
	mut bt8 := search.new_implicit_btree[int](items, 8, collections.compare_int)!
	defer {
		bt8.destroy()
	}
	mut bt16 := search.new_implicit_btree[int](items, 16, collections.compare_int)!
	defer {
		bt16.destroy()
	}

	// Quality-equivalence check before timing.
	mut expected_sum := u64(0)
	for q in queries {
		lb_sv := sv.lower_bound(q)
		fi_sv := sv.find(q) or { -1 }

		assert ey.lower_bound(q) == lb_sv
		assert (ey.find(q) or { -1 }) == fi_sv

		assert bt4.lower_bound(q) == lb_sv
		assert (bt4.find(q) or { -1 }) == fi_sv

		assert bt8.lower_bound(q) == lb_sv
		assert (bt8.find(q) or { -1 }) == fi_sv

		assert bt16.lower_bound(q) == lb_sv
		assert (bt16.find(q) or { -1 }) == fi_sv

		expected_sum += u64(i64(lb_sv) + i64(fi_sv + 1))
	}

	// 1) SortedView[int]
	mut samples_sv := []f64{cap: measured_trials}
	defer {
		unsafe { samples_sv.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			lb := sv.lower_bound(q)
			fi := sv.find(q) or { -1 }
			sum += u64(i64(lb) + i64(fi + 1))
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_sv << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('search', 'SortedView[int]', n, query_count, mut samples_sv, expected_sum)

	// 2) Eytzinger[int]
	mut samples_ey := []f64{cap: measured_trials}
	defer {
		unsafe { samples_ey.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			lb := ey.lower_bound(q)
			fi := ey.find(q) or { -1 }
			sum += u64(i64(lb) + i64(fi + 1))
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_ey << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('search', 'Eytzinger[int]', n, query_count, mut samples_ey, expected_sum)

	// 3) ImplicitBTree[int] block_len=4
	mut samples_bt4 := []f64{cap: measured_trials}
	defer {
		unsafe { samples_bt4.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			lb := bt4.lower_bound(q)
			fi := bt4.find(q) or { -1 }
			sum += u64(i64(lb) + i64(fi + 1))
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_bt4 << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('search', 'ImplicitBTree[int] b=4', n, query_count, mut samples_bt4,
		expected_sum)

	// 4) ImplicitBTree[int] block_len=8
	mut samples_bt8 := []f64{cap: measured_trials}
	defer {
		unsafe { samples_bt8.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			lb := bt8.lower_bound(q)
			fi := bt8.find(q) or { -1 }
			sum += u64(i64(lb) + i64(fi + 1))
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_bt8 << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('search', 'ImplicitBTree[int] b=8', n, query_count, mut samples_bt8,
		expected_sum)

	// 5) ImplicitBTree[int] block_len=16
	mut samples_bt16 := []f64{cap: measured_trials}
	defer {
		unsafe { samples_bt16.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		mut sum := u64(0)
		for q in queries {
			lb := bt16.lower_bound(q)
			fi := bt16.find(q) or { -1 }
			sum += u64(i64(lb) + i64(fi + 1))
		}
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_bt16 << f64(dt) / f64(query_count)
		}
	}
	rows << compute_row('search', 'ImplicitBTree[int] b=16', n, query_count, mut samples_bt16,
		expected_sum)
}

// ============================================================================
// Suite 3: collections.queue local & concurrent throughput
// ============================================================================

struct SpscProdArg {
mut:
	q     queue.SpscQueue[u64]
	count int
}

struct SpscConsArg {
mut:
	q   queue.SpscQueue[u64]
	sum u64
}

fn spsc_prod_worker(mut arg SpscProdArg) {
	for i := 0; i < arg.count; {
		pushed := arg.q.try_push(u64(i + 1)) or {
			errors.destroy_error(err)
			break
		}
		if pushed {
			i++
		}
	}
	arg.q.close()
	arg.q.destroy()
}

fn spsc_cons_worker(mut arg SpscConsArg) {
	for {
		val, got := arg.q.try_pop() or {
			errors.destroy_error(err)
			break
		}
		if got {
			arg.sum += val
		}
	}
	arg.q.destroy()
}

struct MpmcProdArg {
mut:
	q     queue.Queue[u64]
	count int
}

struct MpmcConsArg {
mut:
	q   queue.Queue[u64]
	sum u64
}

fn mpmc_prod_worker(mut arg MpmcProdArg) {
	for i := 0; i < arg.count; {
		pushed := arg.q.try_push(u64(i + 1)) or {
			errors.destroy_error(err)
			break
		}
		if pushed {
			i++
		}
	}
	arg.q.close()
	arg.q.destroy()
}

fn mpmc_cons_worker(mut arg MpmcConsArg) {
	for {
		val, got := arg.q.try_pop() or {
			errors.destroy_error(err)
			break
		}
		if got {
			arg.sum += val
		}
	}
	arg.q.destroy()
}

struct MpscProdArg {
mut:
	q      queue.MpscQueue[u64]
	offset u64
	count  int
}

struct MpscConsArg {
mut:
	q   queue.MpscQueue[u64]
	sum u64
}

fn mpsc_prod_worker(mut arg MpscProdArg) {
	for i := 0; i < arg.count; {
		pushed := arg.q.try_push(arg.offset + u64(i + 1)) or {
			errors.destroy_error(err)
			break
		}
		if pushed {
			i++
		}
	}
	arg.q.destroy()
}

fn mpsc_cons_worker(mut arg MpscConsArg) {
	for {
		val, got := arg.q.try_pop() or {
			errors.destroy_error(err)
			break
		}
		if got {
			arg.sum += val
		}
	}
	arg.q.destroy()
}

fn run_ring_ops(mut r queue.Ring[u64], cap int, n int) !u64 {
	half := cap / 2
	for i in 0 .. half {
		ok := r.try_push(u64(i + 1))!
		assert ok
	}
	mut sum := u64(0)
	for i in half .. n {
		v := r.pop() or { u64(0) }
		assert v != 0
		sum += v
		ok := r.try_push(u64(i + 1))!
		assert ok
	}
	for _ in 0 .. half {
		v := r.pop() or { u64(0) }
		assert v != 0
		sum += v
	}
	return sum
}

fn run_ring_once(cap int, n int) !u64 {
	mut r := queue.new_ring[u64](cap)!
	sum := run_ring_ops(mut r, cap, n)!
	r.destroy()
	return sum
}

fn run_spsc_once(cap int, n int) !u64 {
	mut q := queue.new_spsc[u64](queue.SpscConfig{
		capacity:         cap
		cache_line_bytes: 64
	})!
	mut pa := &SpscProdArg{
		q:     q.clone_handle()!
		count: n
	}
	mut ca := &SpscConsArg{
		q: q.clone_handle()!
	}
	tp := spawn spsc_prod_worker(mut pa)
	tc := spawn spsc_cons_worker(mut ca)
	tp.wait()
	tc.wait()
	sum := ca.sum
	unsafe {
		free(pa)
		free(ca)
	}
	q.destroy()
	return sum
}

fn run_queue_2t_once(cap int, n int) !u64 {
	mut q := queue.new_queue[u64](queue.QueueConfig{
		capacity: cap
	})!
	mut pa := &MpmcProdArg{
		q:     q.clone_handle()!
		count: n
	}
	mut ca := &MpmcConsArg{
		q: q.clone_handle()!
	}
	tp := spawn mpmc_prod_worker(mut pa)
	tc := spawn mpmc_cons_worker(mut ca)
	tp.wait()
	tc.wait()
	sum := ca.sum
	unsafe {
		free(pa)
		free(ca)
	}
	q.destroy()
	return sum
}

fn run_mpsc_4p1c_once(cap int, per_prod int) !u64 {
	mut q := queue.new_mpsc[u64](queue.MpscConfig{
		capacity: cap
	})!
	mut p0 := &MpscProdArg{
		q:      q.clone_handle()!
		offset: u64(0 * per_prod)
		count:  per_prod
	}
	mut p1 := &MpscProdArg{
		q:      q.clone_handle()!
		offset: u64(1 * per_prod)
		count:  per_prod
	}
	mut p2 := &MpscProdArg{
		q:      q.clone_handle()!
		offset: u64(2 * per_prod)
		count:  per_prod
	}
	mut p3 := &MpscProdArg{
		q:      q.clone_handle()!
		offset: u64(3 * per_prod)
		count:  per_prod
	}
	mut ca := &MpscConsArg{
		q: q.clone_handle()!
	}
	tp0 := spawn mpsc_prod_worker(mut p0)
	tp1 := spawn mpsc_prod_worker(mut p1)
	tp2 := spawn mpsc_prod_worker(mut p2)
	tp3 := spawn mpsc_prod_worker(mut p3)
	tc := spawn mpsc_cons_worker(mut ca)
	tp0.wait()
	tp1.wait()
	tp2.wait()
	tp3.wait()
	q.close()
	tc.wait()
	sum := ca.sum
	unsafe {
		free(p0)
		free(p1)
		free(p2)
		free(p3)
		free(ca)
	}
	q.destroy()
	return sum
}

fn bench_queue_suite(mut rows []BenchRow) ! {
	cap := 1024
	n := 65536
	expected_sum := u64(n) * u64(n + 1) / u64(2)

	// 1) Ring[u64] local FIFO wrap
	mut samples_ring := []f64{cap: measured_trials}
	defer {
		unsafe { samples_ring.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		sum := run_ring_once(cap, n)!
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_ring << f64(dt) / f64(n)
		}
	}
	rows << compute_row('queue', 'Ring[u64] local FIFO', cap, n, mut samples_ring, expected_sum)

	// 2) SpscQueue[u64] 1P1C
	mut samples_spsc := []f64{cap: measured_trials}
	defer {
		unsafe { samples_spsc.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		sum := run_spsc_once(cap, n)!
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_spsc << f64(dt) / f64(n)
		}
	}
	rows << compute_row('queue', 'SpscQueue[u64] 1P1C', cap, n, mut samples_spsc, expected_sum)

	// 3) Queue[u64] 1P1C
	mut samples_q := []f64{cap: measured_trials}
	defer {
		unsafe { samples_q.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		sum := run_queue_2t_once(cap, n)!
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_q << f64(dt) / f64(n)
		}
	}
	rows << compute_row('queue', 'Queue[u64] 1P1C', cap, n, mut samples_q, expected_sum)

	// 4) MpscQueue[u64] 4P1C
	per_prod := n / 4
	mut samples_mpsc := []f64{cap: measured_trials}
	defer {
		unsafe { samples_mpsc.free() }
	}
	for t in 0 .. (warmup_trials + measured_trials) {
		t0 := time.sys_mono_now()
		sum := run_mpsc_4p1c_once(cap, per_prod)!
		t1 := time.sys_mono_now()
		assert sum == expected_sum
		if t >= warmup_trials {
			mut dt := t1 - t0
			if dt < 0 {
				dt = 0
			}
			samples_mpsc << f64(dt) / f64(n)
		}
	}
	rows << compute_row('queue', 'MpscQueue[u64] 4P1C', cap, n, mut samples_mpsc, expected_sum)
}

fn run_all() ! {
	println('# radoxv/collections differential benchmark')
	println('# provenance: seed=0x9e3779b97f4a7c15 hash_seed=(0x0706050403020100,0x0f0e0d0c0b0a0908) warmup=1 trials=7')
	println('# sizes: hash_n={1024,16384} search_n={1024,16384,65536} queue_cap=1024 queue_ops=65536')
	$if prod {
		println('# build: -prod')
	} $else {
		println('# build: non-prod')
	}
	println('')

	mut rows := []BenchRow{cap: 32}
	defer {
		unsafe { rows.free() }
	}

	bench_hash_suite(1024, 32768, mut rows)!
	bench_hash_suite(16384, 32768, mut rows)!

	bench_search_suite(1024, 16384, mut rows)!
	bench_search_suite(16384, 16384, mut rows)!
	bench_search_suite(65536, 16384, mut rows)!

	bench_queue_suite(mut rows)!

	println('suite    | implementation               |      n |     ops |  median_ns |    iqr_ns |    min_ns |    max_ns | checksum')
	println('---------+------------------------------+--------+---------+------------+-----------+-----------+-----------+---------')
	for r in rows {
		print_row(r)
	}
}

fn main() {
	run_all() or {
		errors.destroy_error(err)
		eprintln('benchmark failed')
		exit(1)
	}
}
