module queue

import base.context as bctx
import base.errors
import base.resources
import sync.stdatomic
import time

fn assert_ring_try_push(mut r Ring[int], val int, expected bool) ! {
	got := r.try_push(val)!
	assert got == expected
}

fn assert_ring_try_push_uninit(mut r Ring[int], val int) {
	mut try_uninit := false
	if _ := r.try_push(val) {
	} else {
		assert errors.code_of(err) == err_uninitialized
		unsafe { err.free() }
		try_uninit = true
	}
	assert try_uninit
}

fn test_ring_capacities_wrap_and_full_atomicity() ! {
	caps := [1, 2, 3, 7, 8]
	defer {
		unsafe { caps.free() }
	}
	for cap in caps {
		mut r := new_ring[int](cap)!
		assert r.is_initialized()
		assert r.cap() == cap
		assert r.len() == 0
		assert r.is_empty()
		assert !r.is_full()
		assert r.peek() == none
		assert r.pop() == none

		for i in 0 .. cap {
			r.push(i + 100)!
		}
		assert r.len() == cap
		assert r.is_full()
		assert !r.is_empty()
		assert r.peek() or { -1 } == 100

		mut full_err := false
		r.push(999) or {
			assert errors.code_of(err) == err_full
			assert errors.category_of(err) == .limit_exceeded
			unsafe { err.free() }
			full_err = true
		}
		assert full_err
		assert_ring_try_push(mut r, 999, false)!
		assert r.len() == cap

		// Pop half, push again to exercise wrap-around.
		half := cap / 2
		for i in 0 .. half {
			assert r.pop() or { -1 } == 100 + i
		}
		for i in 0 .. half {
			assert_ring_try_push(mut r, 200 + i, true)!
		}
		assert r.len() == cap

		// Verify FIFO iterator without mutating.
		mut it := r.iter()
		mut iter_vals := []int{cap: cap}
		for v in it {
			iter_vals << v
		}
		assert iter_vals.len == cap
		for i in 0 .. (cap - half) {
			assert iter_vals[i] == 100 + half + i
		}
		for i in 0 .. half {
			assert iter_vals[cap - half + i] == 200 + i
		}
		unsafe { iter_vals.free() }

		// Drain via pop.
		for i in 0 .. (cap - half) {
			assert r.pop() or { -1 } == 100 + half + i
		}
		for i in 0 .. half {
			assert r.pop() or { -1 } == 200 + i
		}
		assert r.is_empty()
		assert r.pop() == none

		r.destroy()
		r.destroy() // idempotent
		assert !r.is_initialized()
	}
}

fn test_ring_clear_zero_on_clear_and_budget() ! {
	mut r_no_zero := new_ring_with_config[int](RingConfig{
		capacity:      4
		zero_on_clear: false
	})!
	r_no_zero.push(11)!
	r_no_zero.push(22)!
	r_no_zero.clear()
	assert r_no_zero.is_empty()
	assert r_no_zero.cap() == 4
	r_no_zero.push(33)!
	assert r_no_zero.pop() or { -1 } == 33
	r_no_zero.destroy()

	mut r_zero := new_ring_with_config[int](RingConfig{
		capacity:      4
		zero_on_clear: true
	})!
	r_zero.push(44)!
	r_zero.push(55)!
	r_zero.clear()
	assert r_zero.is_empty()
	assert r_zero.peek() == none
	r_zero.destroy()

	// Budget integration: enough for one ring of 4 ints, second fails with err_budget_exceeded.
	elem_bytes := u64(4) * u64(sizeof(int)) + u64(8)
	mut budget := resources.new_budget(resources.BudgetOptions{
		limits:            resources.Limits{
			soft: resources.finite_limit(elem_bytes)
			hard: resources.finite_limit(elem_bytes)
		}
		max_active_leases: 4
	})!
	mut r1 := new_ring_with_budget[int](RingConfig{
		capacity:      4
		zero_on_clear: false
	}, mut budget)!
	assert budget.active_leases() == 1

	mut budget_failed := false
	if mut r2 := new_ring_with_budget[int](RingConfig{
		capacity:      4
		zero_on_clear: false
	}, mut budget) {
		r2.destroy()
	} else {
		assert errors.code_of(err) == err_budget_exceeded
		assert errors.category_of(err) == .limit_exceeded
		unsafe { err.free() }
		budget_failed = true
	}
	assert budget_failed

	r1.destroy()
	assert budget.active_leases() == 0
	assert budget.used() == 0
	budget.close()
	budget.destroy()
}

fn test_ring_zero_value_and_invalid_config() {
	mut bad_cfg := false
	if mut r := new_ring[int](0) {
		r.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad_cfg = true
	}
	assert bad_cfg

	mut z := Ring[int]{}
	assert !z.is_initialized()
	assert z.len() == 0
	assert z.cap() == 0
	assert z.is_empty()
	assert !z.is_full()
	assert z.pop() == none
	assert z.peek() == none
	z.clear()
	z.destroy()

	mut push_uninit := false
	z.push(1) or {
		assert errors.code_of(err) == err_uninitialized
		unsafe { err.free() }
		push_uninit = true
	}
	assert push_uninit
	assert_ring_try_push_uninit(mut z, 1)
}

fn assert_queue_try_push(mut q Queue[int], val int, expected bool) ! {
	got := q.try_push(val)!
	assert got == expected
}

fn assert_queue_try_push_err(mut q Queue[int], val int, expected_code int) {
	mut matched := false
	if _ := q.try_push(val) {
	} else {
		assert errors.code_of(err) == expected_code
		unsafe { err.free() }
		matched = true
	}
	assert matched
}

fn test_queue_try_close_drain_and_errors() ! {
	mut z := Queue[int]{}
	assert z.len() == 0
	assert z.cap() == 0
	assert !z.is_closed()
	z.close()
	z.destroy()

	assert_queue_try_push_err(mut z, 1, err_uninitialized)

	mut q := new_queue[int](QueueConfig{
		capacity:    3
		zero_on_pop: true
	})!
	assert q.cap() == 3
	assert_queue_try_push(mut q, 10, true)!
	assert_queue_try_push(mut q, 20, true)!
	assert_queue_try_push(mut q, 30, true)!
	assert_queue_try_push(mut q, 40, false)!
	assert q.len() == 3

	v1, ok1 := q.try_pop()!
	assert ok1 && v1 == 10
	assert_queue_try_push(mut q, 40, true)!
	q.close()
	assert q.is_closed()
	q.close() // idempotent

	assert_queue_try_push_err(mut q, 50, err_closed)

	// Drain remaining 3 items in FIFO order.
	v2, ok2 := q.try_pop()!
	v3, ok3 := q.try_pop()!
	v4, ok4 := q.try_pop()!
	assert ok2 && v2 == 20
	assert ok3 && v3 == 30
	assert ok4 && v4 == 40

	mut pop_closed := false
	if _, _ := q.try_pop() {
	} else {
		assert errors.code_of(err) == err_closed
		unsafe { err.free() }
		pop_closed = true
	}
	assert pop_closed
	q.destroy()
	q.destroy()
}

struct BlockingCancelArg {
mut:
	q        Queue[int]
	ctx      bctx.Context
	started  u64
	got_code int
	got_ok   bool
}

fn blocking_pop_worker(mut arg BlockingCancelArg) {
	stdatomic.store_u64(&arg.started, 1)
	_ = arg.q.pop(mut arg.ctx) or {
		arg.got_code = errors.code_of(err)
		unsafe { err.free() }
		arg.got_ok = false
		return
	}
	arg.got_ok = true
}

fn test_queue_mid_wait_cancellation_and_deadline() ! {
	// 1. Mid-wait cancellation: worker blocks in pop(mut ctx), main thread cancels.
	mut q := new_queue[int](QueueConfig{
		capacity:    2
		zero_on_pop: false
	})!
	mut root := bctx.background()
	mut ctx, mut cancel := bctx.with_cancel_bounded(mut root, 4, 4)!
	mut arg := &BlockingCancelArg{
		q:   q.clone_handle()!
		ctx: ctx
	}
	t := spawn blocking_pop_worker(mut arg)
	for stdatomic.load_u64(&arg.started) == 0 {
		time.sleep(1 * time.millisecond)
	}
	time.sleep(10 * time.millisecond)
	cancel.cancel()
	t.wait()
	assert !arg.got_ok
	assert arg.got_code == err_canceled
	arg.q.destroy()
	unsafe { free(arg) }
	cancel.close()
	ctx.destroy()

	// 2. Mid-wait deadline expiry on full push.
	assert_queue_try_push(mut q, 1, true)!
	assert_queue_try_push(mut q, 2, true)!
	mut tctx, mut tcancel := bctx.with_timeout_bounded(mut root, 25 * time.millisecond,
		4, 4)!
	mut timed_out := false
	q.push(mut tctx, 3) or {
		assert errors.code_of(err) == err_deadline_exceeded
		assert errors.category_of(err) == .timeout
		unsafe { err.free() }
		timed_out = true
	}
	assert timed_out
	assert q.len() == 2
	tcancel.close()
	tctx.destroy()

	// 3. Uninitialized context (20209).
	mut bad_ctx := bctx.Context{}
	mut invalid_ctx_err := false
	q.push(mut bad_ctx, 99) or {
		assert errors.code_of(err) == err_invalid_context
		unsafe { err.free() }
		invalid_ctx_err = true
	}
	assert invalid_ctx_err

	// 4. Exhausted context callback slots (20210).
	mut full_ctx, mut full_cancel := bctx.with_cancel_bounded(mut root, 1, 1)!
	mut reg := full_ctx.on_cancel(fn (_ int, _ voidptr) {}, unsafe { nil })!
	mut cb_full_err := false
	q.push(mut full_ctx, 99) or {
		assert errors.code_of(err) == err_context_callbacks_full
		assert errors.category_of(err) == .limit_exceeded
		unsafe { err.free() }
		cb_full_err = true
	}
	assert cb_full_err
	reg.close()
	full_cancel.close()
	full_ctx.destroy()
	q.destroy()
}

struct BlockingCloseArg {
mut:
	q        Queue[int]
	ctx      bctx.Context
	started  u64
	got_code int
}

fn blocking_pop_close_worker(mut arg BlockingCloseArg) {
	stdatomic.store_u64(&arg.started, 1)
	_ = arg.q.pop(mut arg.ctx) or {
		arg.got_code = errors.code_of(err)
		unsafe { err.free() }
		return
	}
}

fn test_queue_mid_wait_close_wakeup() ! {
	mut q := new_queue[int](QueueConfig{
		capacity:    2
		zero_on_pop: false
	})!
	mut arg := &BlockingCloseArg{
		q:   q.clone_handle()!
		ctx: bctx.background()
	}
	t := spawn blocking_pop_close_worker(mut arg)
	for stdatomic.load_u64(&arg.started) == 0 {
		time.sleep(1 * time.millisecond)
	}
	time.sleep(10 * time.millisecond)
	q.close()
	t.wait()
	assert arg.got_code == err_closed
	arg.q.destroy()
	unsafe { free(arg) }
	q.destroy()
}

struct MpmcProducerArg {
mut:
	q     Queue[int]
	start int
	count int
}

struct MpmcConsumerArg {
mut:
	q   Queue[int]
	sum u64
	got int
}

fn mpmc_producer(mut arg MpmcProducerArg) {
	mut ctx := bctx.background()
	for i in 0 .. arg.count {
		arg.q.push(mut ctx, arg.start + i) or {
			unsafe { err.free() }
			return
		}
	}
	arg.q.destroy()
}

fn mpmc_consumer(mut arg MpmcConsumerArg) {
	mut ctx := bctx.background()
	for {
		val := arg.q.pop(mut ctx) or {
			unsafe { err.free() }
			break
		}
		arg.sum += u64(val)
		arg.got++
	}
	arg.q.destroy()
}

fn test_queue_mpmc_multiset_conservation() ! {
	mut q := new_queue[int](QueueConfig{
		capacity:    8
		zero_on_pop: false
	})!
	per_prod := 200
	n_prod := 3
	n_cons := 3

	mut p0 := &MpmcProducerArg{
		q:     q.clone_handle()!
		start: 1
		count: per_prod
	}
	mut p1 := &MpmcProducerArg{
		q:     q.clone_handle()!
		start: 1 + per_prod
		count: per_prod
	}
	mut p2 := &MpmcProducerArg{
		q:     q.clone_handle()!
		start: 1 + 2 * per_prod
		count: per_prod
	}
	mut c0 := &MpmcConsumerArg{
		q: q.clone_handle()!
	}
	mut c1 := &MpmcConsumerArg{
		q: q.clone_handle()!
	}
	mut c2 := &MpmcConsumerArg{
		q: q.clone_handle()!
	}

	tp0 := spawn mpmc_producer(mut p0)
	tp1 := spawn mpmc_producer(mut p1)
	tp2 := spawn mpmc_producer(mut p2)
	tc0 := spawn mpmc_consumer(mut c0)
	tc1 := spawn mpmc_consumer(mut c1)
	tc2 := spawn mpmc_consumer(mut c2)

	tp0.wait()
	tp1.wait()
	tp2.wait()
	q.close()
	tc0.wait()
	tc1.wait()
	tc2.wait()

	total := n_prod * per_prod
	assert c0.got + c1.got + c2.got == total
	expected_sum := u64(total) * u64(total + 1) / 2
	assert c0.sum + c1.sum + c2.sum == expected_sum

	unsafe {
		free(p0)
		free(p1)
		free(p2)
		free(c0)
		free(c1)
		free(c2)
	}
	_ = n_cons
	q.destroy()
}

struct SpscProdArg {
mut:
	q     SpscQueue[int]
	count int
}

struct SpscConsArg {
mut:
	q        SpscQueue[int]
	count    int
	expected int
	ok       bool
}

fn spsc_producer_fn(mut arg SpscProdArg) {
	for i := 0; i < arg.count; {
		pushed := arg.q.try_push(i + 1) or {
			unsafe { err.free() }
			break
		}
		if pushed {
			i++
		}
	}
	arg.q.close()
	arg.q.destroy()
}

fn spsc_consumer_fn(mut arg SpscConsArg) {
	arg.ok = true
	mut next_exp := 1
	for {
		val, got := arg.q.try_pop() or {
			unsafe { err.free() }
			break
		}
		if got {
			if val != next_exp {
				arg.ok = false
			}
			next_exp++
			arg.count++
		}
	}
	arg.q.destroy()
}

fn test_spsc_capacities_and_stress() ! {
	// Invalid config
	mut bad := false
	if mut s := new_spsc[int](SpscConfig{
		capacity:         4
		cache_line_bytes: 32
	}) {
		s.destroy()
	} else {
		assert errors.code_of(err) == err_invalid_config
		unsafe { err.free() }
		bad = true
	}
	assert bad

	caps := [1, 3, 8]
	defer {
		unsafe { caps.free() }
	}
	for cap in caps {
		mut q := new_spsc[int](SpscConfig{
			capacity:         cap
			cache_line_bytes: 64
		})!
		n := 500
		mut pa := &SpscProdArg{
			q:     q.clone_handle()!
			count: n
		}
		mut ca := &SpscConsArg{
			q:        q.clone_handle()!
			expected: n
		}
		tp := spawn spsc_producer_fn(mut pa)
		tc := spawn spsc_consumer_fn(mut ca)
		tp.wait()
		tc.wait()
		assert ca.ok
		assert ca.count == n
		unsafe {
			free(pa)
			free(ca)
		}
		q.destroy()
	}
}

struct MpscProdArg {
mut:
	q        MpscQueue[u64]
	tid      u64
	count    int
	accepted int
}

struct MpscConsArg {
mut:
	q           MpscQueue[u64]
	n_prod      int
	per_prod_ok bool
	total_pop   int
	last_seq    []int
}

fn mpsc_producer_fn(mut arg MpscProdArg) {
	for i := 0; i < arg.count; {
		packed := (arg.tid << 32) | u64(i + 1)
		pushed := arg.q.try_push(packed) or {
			unsafe { err.free() }
			break
		}
		if pushed {
			arg.accepted++
			i++
		}
	}
	arg.q.destroy()
}

fn mpsc_consumer_fn(mut arg MpscConsArg) {
	arg.per_prod_ok = true
	for {
		val, got := arg.q.try_pop() or {
			unsafe { err.free() }
			break
		}
		if got {
			tid := int(val >> 32)
			seq := int(val & 0xffff_ffff)
			if tid < 0 || tid >= arg.n_prod || seq != arg.last_seq[tid] + 1 {
				arg.per_prod_ok = false
			} else {
				arg.last_seq[tid] = seq
			}
			arg.total_pop++
		}
	}
	arg.q.destroy()
}

fn test_mpsc_cap1_and_4_producers_overlapping_close() ! {
	caps := [1, 3, 8]
	defer {
		unsafe { caps.free() }
	}
	for cap in caps {
		mut q := new_mpsc[u64](MpscConfig{
			capacity: cap
		})!
		n_prod := 4
		per_prod := 300
		mut p0 := &MpscProdArg{
			q:     q.clone_handle()!
			tid:   0
			count: per_prod
		}
		mut p1 := &MpscProdArg{
			q:     q.clone_handle()!
			tid:   1
			count: per_prod
		}
		mut p2 := &MpscProdArg{
			q:     q.clone_handle()!
			tid:   2
			count: per_prod
		}
		mut p3 := &MpscProdArg{
			q:     q.clone_handle()!
			tid:   3
			count: per_prod
		}
		mut ca := &MpscConsArg{
			q:        q.clone_handle()!
			n_prod:   n_prod
			last_seq: []int{len: n_prod, cap: n_prod}
		}

		tp0 := spawn mpsc_producer_fn(mut p0)
		tp1 := spawn mpsc_producer_fn(mut p1)
		tp2 := spawn mpsc_producer_fn(mut p2)
		tp3 := spawn mpsc_producer_fn(mut p3)
		tc := spawn mpsc_consumer_fn(mut ca)

		// Overlap close() with active producers on cap == 1 as well.
		time.sleep(2 * time.millisecond)
		q.close()

		tp0.wait()
		tp1.wait()
		tp2.wait()
		tp3.wait()
		tc.wait()

		total_accepted := p0.accepted + p1.accepted + p2.accepted + p3.accepted
		assert ca.per_prod_ok
		assert ca.total_pop == total_accepted
		assert ca.last_seq[0] == p0.accepted
		assert ca.last_seq[1] == p1.accepted
		assert ca.last_seq[2] == p2.accepted
		assert ca.last_seq[3] == p3.accepted

		unsafe {
			ca.last_seq.free()
			free(p0)
			free(p1)
			free(p2)
			free(p3)
			free(ca)
		}
		q.destroy()
	}
}

struct LostWakeupPushArg {
mut:
	q        Queue[int]
	ctx      bctx.Context
	val      int
	started  u64
	done     u64
	got_ok   bool
	got_code int
}

fn lost_wakeup_push_worker(mut arg LostWakeupPushArg) {
	stdatomic.store_u64(&arg.started, 1)
	arg.q.push(mut arg.ctx, arg.val) or {
		arg.got_code = errors.code_of(err)
		unsafe { err.free() }
		arg.got_ok = false
		stdatomic.store_u64(&arg.done, 1)
		return
	}
	arg.got_ok = true
	stdatomic.store_u64(&arg.done, 1)
}

fn test_queue_two_waiter_lost_wakeup_push() ! {
	mut canceled_trials := 0
	for _ in 0 .. 60 {
		if canceled_trials >= 20 {
			break
		}
		mut q := new_queue[int](QueueConfig{
			capacity:    1
			zero_on_pop: false
		})!
		assert_queue_try_push(mut q, 10, true)!

		mut root := bctx.background()
		mut ctx_a, mut cancel_a := bctx.with_cancel_bounded(mut root, 4, 4)!
		mut arg_a := &LostWakeupPushArg{
			q:   q.clone_handle()!
			ctx: ctx_a
			val: 20
		}
		mut arg_b := &LostWakeupPushArg{
			q:   q.clone_handle()!
			ctx: bctx.background()
			val: 30
		}

		ta := spawn lost_wakeup_push_worker(mut arg_a)
		for stdatomic.load_u64(&arg_a.started) == 0 {
			time.sleep(1 * time.millisecond)
		}
		time.sleep(2 * time.millisecond)

		tb := spawn lost_wakeup_push_worker(mut arg_b)
		for stdatomic.load_u64(&arg_b.started) == 0 {
			time.sleep(1 * time.millisecond)
		}
		time.sleep(2 * time.millisecond)

		popped, ok := q.try_pop()!
		assert ok && popped == 10
		cancel_a.cancel()

		ta.wait()
		if arg_a.got_ok {
			// A woke up and completed its push before cancel_a.cancel() took effect.
			q.close()
			tb.wait()
			arg_a.q.destroy()
			arg_b.q.destroy()
			unsafe {
				free(arg_a)
				free(arg_b)
			}
			cancel_a.close()
			ctx_a.destroy()
			q.destroy()
			continue
		}

		for _ in 0 .. 200 {
			if stdatomic.load_u64(&arg_b.done) != 0 {
				break
			}
			time.sleep(10 * time.millisecond)
		}
		b_done := stdatomic.load_u64(&arg_b.done) == 1
		if !b_done {
			q.close()
		}
		tb.wait()

		assert b_done
		assert arg_a.got_code == err_canceled
		assert arg_b.got_ok

		v2, ok2 := q.try_pop()!
		assert ok2 && v2 == 30

		canceled_trials++
		arg_a.q.destroy()
		arg_b.q.destroy()
		unsafe {
			free(arg_a)
			free(arg_b)
		}
		cancel_a.close()
		ctx_a.destroy()
		q.destroy()
	}
	assert canceled_trials == 20
}

struct LostWakeupPopArg {
mut:
	q        Queue[int]
	ctx      bctx.Context
	started  u64
	done     u64
	got_ok   bool
	got_val  int
	got_code int
}

fn lost_wakeup_pop_worker(mut arg LostWakeupPopArg) {
	stdatomic.store_u64(&arg.started, 1)
	v := arg.q.pop(mut arg.ctx) or {
		arg.got_code = errors.code_of(err)
		unsafe { err.free() }
		arg.got_ok = false
		stdatomic.store_u64(&arg.done, 1)
		return
	}
	arg.got_val = v
	arg.got_ok = true
	stdatomic.store_u64(&arg.done, 1)
}

fn test_queue_two_waiter_lost_wakeup_pop() ! {
	mut canceled_trials := 0
	for _ in 0 .. 60 {
		if canceled_trials >= 20 {
			break
		}
		mut q := new_queue[int](QueueConfig{
			capacity:    1
			zero_on_pop: false
		})!

		mut root := bctx.background()
		mut ctx_a, mut cancel_a := bctx.with_cancel_bounded(mut root, 4, 4)!
		mut arg_a := &LostWakeupPopArg{
			q:   q.clone_handle()!
			ctx: ctx_a
		}
		mut arg_b := &LostWakeupPopArg{
			q:   q.clone_handle()!
			ctx: bctx.background()
		}

		ta := spawn lost_wakeup_pop_worker(mut arg_a)
		for stdatomic.load_u64(&arg_a.started) == 0 {
			time.sleep(1 * time.millisecond)
		}
		time.sleep(2 * time.millisecond)

		tb := spawn lost_wakeup_pop_worker(mut arg_b)
		for stdatomic.load_u64(&arg_b.started) == 0 {
			time.sleep(1 * time.millisecond)
		}
		time.sleep(2 * time.millisecond)

		assert_queue_try_push(mut q, 77, true)!
		cancel_a.cancel()

		ta.wait()
		if arg_a.got_ok {
			// A woke up and consumed 77 before cancel_a.cancel() took effect.
			assert arg_a.got_val == 77
			q.close()
			tb.wait()
			arg_a.q.destroy()
			arg_b.q.destroy()
			unsafe {
				free(arg_a)
				free(arg_b)
			}
			cancel_a.close()
			ctx_a.destroy()
			q.destroy()
			continue
		}

		for _ in 0 .. 200 {
			if stdatomic.load_u64(&arg_b.done) != 0 {
				break
			}
			time.sleep(10 * time.millisecond)
		}
		b_done := stdatomic.load_u64(&arg_b.done) == 1
		if !b_done {
			q.close()
		}
		tb.wait()

		assert b_done
		assert arg_a.got_code == err_canceled
		assert arg_b.got_ok
		assert arg_b.got_val == 77

		canceled_trials++
		arg_a.q.destroy()
		arg_b.q.destroy()
		unsafe {
			free(arg_a)
			free(arg_b)
		}
		cancel_a.close()
		ctx_a.destroy()
		q.destroy()
	}
	assert canceled_trials == 20
}

fn test_spsc_cache_line_bytes_128() ! {
	mut q := new_spsc[int](SpscConfig{
		capacity:         4
		cache_line_bytes: 128
	})!
	enq_addr := u64(voidptr(q.state.enqueue_ptr))
	deq_addr := u64(voidptr(q.state.dequeue_ptr))
	assert (enq_addr & 127) == 0
	assert (deq_addr & 127) == 0
	assert deq_addr - enq_addr == 128

	n := 500
	mut pa := &SpscProdArg{
		q:     q.clone_handle()!
		count: n
	}
	mut ca := &SpscConsArg{
		q:        q.clone_handle()!
		expected: n
	}
	tp := spawn spsc_producer_fn(mut pa)
	tc := spawn spsc_consumer_fn(mut ca)
	tp.wait()
	tc.wait()
	assert ca.ok
	assert ca.count == n
	unsafe {
		free(pa)
		free(ca)
	}
	q.destroy()
}

fn assert_spsc_try_push(mut q SpscQueue[int], val int, expected bool) ! {
	got := q.try_push(val)!
	assert got == expected
}

fn assert_mpsc_try_push(mut q MpscQueue[int], val int, expected bool) ! {
	got := q.try_push(val)!
	assert got == expected
}

fn verify_spsc_mpsc_sequence_boundary_for_cap(cap int) ! {
	last_safe := queue_pos_mask - u64(cap)

	mut sq := new_spsc[int](SpscConfig{
		capacity:         cap
		cache_line_bytes: 64
	})!
	defer {
		sq.close()
		sq.destroy()
	}
	stdatomic.store_u64(sq.state.enqueue_ptr, last_safe)
	stdatomic.store_u64(sq.state.dequeue_ptr, last_safe)
	for i in 0 .. cap {
		pos_i := last_safe + u64(i)
		idx_i := int(pos_i % u64(cap))
		stdatomic.store_u64(unsafe { &sq.state.slots[idx_i].seq }, pos_i * 2)
	}
	assert_spsc_try_push(mut sq, 42, true)!
	v_s, ok_s := sq.try_pop()!
	assert ok_s && v_s == 42
	released_idx := int(last_safe % u64(cap))
	assert stdatomic.load_u64(unsafe { &sq.state.slots[released_idx].seq }) == queue_pos_mask * 2

	// Snapshot full queue state before rejection and verify error atomicity across retries.
	enq_before := stdatomic.load_u64(sq.state.enqueue_ptr)
	deq_before := stdatomic.load_u64(sq.state.dequeue_ptr)
	mut seqs_before := []u64{cap: cap}
	defer {
		unsafe { seqs_before.free() }
	}
	for i in 0 .. cap {
		seqs_before << stdatomic.load_u64(unsafe { &sq.state.slots[i].seq })
	}
	for _ in 0 .. 2 {
		mut spsc_ovf := false
		if _ := sq.try_push(43) {
		} else {
			assert errors.code_of(err) == err_overflow
			errors.destroy_error(err)
			spsc_ovf = true
		}
		assert spsc_ovf
		assert stdatomic.load_u64(sq.state.enqueue_ptr) == enq_before
		assert stdatomic.load_u64(sq.state.dequeue_ptr) == deq_before
		for i in 0 .. cap {
			assert stdatomic.load_u64(unsafe { &sq.state.slots[i].seq }) == seqs_before[i]
		}
	}
	sq.close()
	mut sq_closed := false
	if _, _ := sq.try_pop() {
	} else {
		assert errors.code_of(err) == err_closed
		errors.destroy_error(err)
		sq_closed = true
	}
	assert sq_closed

	mut mq := new_mpsc[int](MpscConfig{
		capacity: cap
	})!
	defer {
		mq.close()
		mq.destroy()
	}
	stdatomic.store_u64(&mq.state.enqueue_pos, last_safe)
	stdatomic.store_u64(&mq.state.dequeue_pos, last_safe)
	for i in 0 .. cap {
		pos_i := last_safe + u64(i)
		idx_i := int(pos_i % u64(cap))
		stdatomic.store_u64(unsafe { &mq.state.slots[idx_i].seq }, pos_i * 2)
	}
	assert_mpsc_try_push(mut mq, 77, true)!
	v_m, ok_m := mq.try_pop()!
	assert ok_m && v_m == 77
	assert stdatomic.load_u64(unsafe { &mq.state.slots[released_idx].seq }) == queue_pos_mask * 2

	m_enq_before := stdatomic.load_u64(&mq.state.enqueue_pos)
	m_deq_before := stdatomic.load_u64(&mq.state.dequeue_pos)
	for _ in 0 .. 2 {
		mut mpsc_ovf := false
		if _ := mq.try_push(78) {
		} else {
			assert errors.code_of(err) == err_overflow
			errors.destroy_error(err)
			mpsc_ovf = true
		}
		assert mpsc_ovf
		assert stdatomic.load_u64(&mq.state.enqueue_pos) == m_enq_before
		assert stdatomic.load_u64(&mq.state.dequeue_pos) == m_deq_before
		for i in 0 .. cap {
			assert stdatomic.load_u64(unsafe { &mq.state.slots[i].seq }) == seqs_before[i]
		}
	}
	mq.close()
	mut mq_closed := false
	if _, _ := mq.try_pop() {
	} else {
		assert errors.code_of(err) == err_closed
		errors.destroy_error(err)
		mq_closed = true
	}
	assert mq_closed
}

fn test_spsc_and_mpsc_sequence_wraparound_boundary() ! {
	verify_spsc_mpsc_sequence_boundary_for_cap(1)!
	verify_spsc_mpsc_sequence_boundary_for_cap(3)!
	verify_spsc_mpsc_sequence_boundary_for_cap(4)!
}
