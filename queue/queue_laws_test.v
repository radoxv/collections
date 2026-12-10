module queue

import base.context as bctx
import base.errors
import sync.stdatomic
import time

fn lcg_next(state u64) u64 {
	return state * u64(6364136223846793005) + u64(1442695040888963407)
}

fn assert_law_ring_try_push(mut r Ring[int], val int, expected bool) ! {
	accepted := r.try_push(val)!
	assert accepted == expected
}

fn assert_law_queue_try_push_closed(mut q Queue[u64], val u64) {
	mut post_closed := false
	if _ := q.try_push(val) {
	} else {
		assert errors.code_of(err) == err_closed
		unsafe { err.free() }
		post_closed = true
	}
	assert post_closed
}

fn check_ring_model_refinement(cap int, rng_in u64) !u64 {
	mut rng_state := rng_in
	mut r := new_ring[int](cap)!
	mut model := []int{cap: 1200}
	defer {
		unsafe { model.free() }
	}
	mut model_head := 0

	for step in 0 .. 1200 {
		rng_state = lcg_next(rng_state)
		op := int((rng_state >> 32) % 10)
		model_len := model.len - model_head
		// State-aware mix: push, try_push, pop, peek, iter check, clear.
		if op < 4 {
			val := step + 1
			if model_len >= cap {
				mut failed := false
				r.push(val) or {
					assert errors.code_of(err) == err_full
					unsafe { err.free() }
					failed = true
				}
				assert failed
			} else {
				r.push(val)!
				model << val
			}
		} else if op < 6 {
			val := step + 10000
			if model_len >= cap {
				assert_law_ring_try_push(mut r, val, false)!
			} else {
				assert_law_ring_try_push(mut r, val, true)!
				model << val
			}
		} else if op < 8 {
			got := r.pop()
			if model_len == 0 {
				assert got == none
			} else {
				assert got or { -1 } == model[model_head]
				model_head++
			}
		} else if op == 8 {
			pk := r.peek()
			if model_len == 0 {
				assert pk == none
			} else {
				assert pk or { -1 } == model[model_head]
			}
			// Verify iterator matches model.
			mut it := r.iter()
			mut idx := 0
			for v in it {
				assert idx < model_len
				assert v == model[model_head + idx]
				idx++
			}
			assert idx == model_len
		} else {
			// Periodic clear and reuse.
			if step % 97 == 0 {
				r.clear()
				model.clear()
				model_head = 0
			}
		}

		cur_len := model.len - model_head
		assert r.len() == cur_len
		assert r.cap() == cap
		assert r.is_empty() == (cur_len == 0)
		assert r.is_full() == (cur_len == cap)
	}

	r.destroy()
	return rng_state
}

fn test_law_ring_model_refinement_and_error_atomicity() ! {
	caps := [1, 2, 3, 7, 8, 13]
	defer {
		unsafe { caps.free() }
	}
	mut rng := u64(0x517cc1b727220a95)

	for cap in caps {
		rng = check_ring_model_refinement(cap, rng)!
	}
}

struct LawQueueProdArg {
mut:
	q        Queue[u64]
	tid      u64
	count    int
	accepted int
}

struct LawQueueConsArg {
mut:
	q         Queue[u64]
	n_prod    int
	total_pop int
	sum       u64
}

fn law_queue_prod(mut arg LawQueueProdArg) {
	mut ctx := bctx.background()
	for i in 0 .. arg.count {
		val := (arg.tid << 32) | u64(i + 1)
		arg.q.push(mut ctx, val) or {
			unsafe { err.free() }
			break
		}
		arg.accepted++
	}
	arg.q.destroy()
}

fn law_queue_cons(mut arg LawQueueConsArg) {
	mut ctx := bctx.background()
	for {
		val := arg.q.pop(mut ctx) or {
			assert errors.code_of(err) == err_closed
			unsafe { err.free() }
			break
		}
		arg.sum += val
		arg.total_pop++
	}
	arg.q.destroy()
}

fn test_law_queue_conservation_and_close_frontier() ! {
	mut q := new_queue[u64](QueueConfig{
		capacity:    5
		zero_on_pop: true
	})!
	n_prod := 3
	per_prod := 250

	mut p0 := &LawQueueProdArg{
		q:     q.clone_handle()!
		tid:   1
		count: per_prod
	}
	mut p1 := &LawQueueProdArg{
		q:     q.clone_handle()!
		tid:   2
		count: per_prod
	}
	mut p2 := &LawQueueProdArg{
		q:     q.clone_handle()!
		tid:   3
		count: per_prod
	}
	mut c0 := &LawQueueConsArg{
		q:      q.clone_handle()!
		n_prod: n_prod
	}
	mut c1 := &LawQueueConsArg{
		q:      q.clone_handle()!
		n_prod: n_prod
	}

	tp0 := spawn law_queue_prod(mut p0)
	tp1 := spawn law_queue_prod(mut p1)
	tp2 := spawn law_queue_prod(mut p2)
	tc0 := spawn law_queue_cons(mut c0)
	tc1 := spawn law_queue_cons(mut c1)

	time.sleep(2 * time.millisecond)
	q.close()
	q.close() // idempotent

	// No push started after close() returns can succeed.
	assert_law_queue_try_push_closed(mut q, 123)

	tp0.wait()
	tp1.wait()
	tp2.wait()
	tc0.wait()
	tc1.wait()

	total_accepted := p0.accepted + p1.accepted + p2.accepted
	assert c0.total_pop + c1.total_pop == total_accepted

	mut expected_sum := u64(0)
	for i in 0 .. p0.accepted {
		expected_sum += (u64(1) << 32) | u64(i + 1)
	}
	for i in 0 .. p1.accepted {
		expected_sum += (u64(2) << 32) | u64(i + 1)
	}
	for i in 0 .. p2.accepted {
		expected_sum += (u64(3) << 32) | u64(i + 1)
	}
	assert c0.sum + c1.sum == expected_sum

	unsafe {
		free(p0)
		free(p1)
		free(p2)
		free(c0)
		free(c1)
	}
	q.destroy()
}

struct LawSpscProdArg {
mut:
	q        SpscQueue[int]
	count    int
	accepted int
}

struct LawSpscConsArg {
mut:
	q         SpscQueue[int]
	total_pop int
	fifo_ok   bool
	closed_ok bool
}

fn law_spsc_prod(mut arg LawSpscProdArg) {
	for i := 0; i < arg.count; {
		pushed := arg.q.try_push(i + 1) or {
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

fn law_spsc_cons(mut arg LawSpscConsArg) {
	arg.fifo_ok = true
	mut next_exp := 1
	for {
		val, got := arg.q.try_pop() or {
			arg.closed_ok = errors.code_of(err) == err_closed
			unsafe { err.free() }
			break
		}
		if got {
			if val != next_exp {
				arg.fifo_ok = false
			}
			next_exp++
			arg.total_pop++
		}
	}
	arg.q.destroy()
}

fn test_law_spsc_cap1_close_frontier_and_fifo() ! {
	mut q := new_spsc[int](SpscConfig{
		capacity:         1
		cache_line_bytes: 64
	})!
	mut pa := &LawSpscProdArg{
		q:     q.clone_handle()!
		count: 400
	}
	mut ca := &LawSpscConsArg{
		q: q.clone_handle()!
	}
	tp := spawn law_spsc_prod(mut pa)
	tc := spawn law_spsc_cons(mut ca)
	time.sleep(2 * time.millisecond)
	q.close()
	tp.wait()
	tc.wait()

	assert ca.fifo_ok
	assert ca.closed_ok
	assert ca.total_pop == pa.accepted

	unsafe {
		free(pa)
		free(ca)
	}
	q.destroy()
}

struct LawMpscProdArg {
mut:
	q        MpscQueue[u64]
	tid      u64
	count    int
	accepted int
	ready    &u64 = unsafe { nil }
	go_flag  &u64 = unsafe { nil }
}

struct LawMpscConsArg {
mut:
	q         MpscQueue[u64]
	n_prod    int
	fifo_ok   bool
	closed_ok bool
	total_pop int
	last_seq  []int
}

fn law_mpsc_prod(mut arg LawMpscProdArg) {
	stdatomic.fetch_add_u64(arg.ready, 1)
	for stdatomic.load_u64(arg.go_flag) == 0 {
		time.sleep(100 * time.microsecond)
	}
	for i := 0; i < arg.count; {
		val := (arg.tid << 32) | u64(i + 1)
		pushed := arg.q.try_push(val) or {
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

fn law_mpsc_cons(mut arg LawMpscConsArg) {
	arg.fifo_ok = true
	for {
		val, got := arg.q.try_pop() or {
			arg.closed_ok = errors.code_of(err) == err_closed
			unsafe { err.free() }
			break
		}
		if got {
			tid := int(val >> 32)
			seq := int(val & 0xffff_ffff)
			if tid < 0 || tid >= arg.n_prod || seq != arg.last_seq[tid] + 1 {
				arg.fifo_ok = false
			} else {
				arg.last_seq[tid] = seq
			}
			arg.total_pop++
		}
	}
	arg.q.destroy()
}

fn test_law_mpsc_cap1_barrier_close_and_per_producer_fifo() ! {
	mut q := new_mpsc[u64](MpscConfig{
		capacity: 1
	})!
	n_prod := 4
	per_prod := 300
	mut ready := u64(0)
	mut go_flag := u64(0)

	mut p0 := &LawMpscProdArg{
		q:       q.clone_handle()!
		tid:     0
		count:   per_prod
		ready:   &ready
		go_flag: &go_flag
	}
	mut p1 := &LawMpscProdArg{
		q:       q.clone_handle()!
		tid:     1
		count:   per_prod
		ready:   &ready
		go_flag: &go_flag
	}
	mut p2 := &LawMpscProdArg{
		q:       q.clone_handle()!
		tid:     2
		count:   per_prod
		ready:   &ready
		go_flag: &go_flag
	}
	mut p3 := &LawMpscProdArg{
		q:       q.clone_handle()!
		tid:     3
		count:   per_prod
		ready:   &ready
		go_flag: &go_flag
	}
	mut ca := &LawMpscConsArg{
		q:        q.clone_handle()!
		n_prod:   n_prod
		last_seq: []int{len: n_prod, cap: n_prod}
	}

	tp0 := spawn law_mpsc_prod(mut p0)
	tp1 := spawn law_mpsc_prod(mut p1)
	tp2 := spawn law_mpsc_prod(mut p2)
	tp3 := spawn law_mpsc_prod(mut p3)
	tc := spawn law_mpsc_cons(mut ca)

	for stdatomic.load_u64(&ready) < u64(n_prod) {
		time.sleep(100 * time.microsecond)
	}
	stdatomic.store_u64(&go_flag, 1)
	time.sleep(2 * time.millisecond)
	q.close()

	tp0.wait()
	tp1.wait()
	tp2.wait()
	tp3.wait()
	tc.wait()

	total_accepted := p0.accepted + p1.accepted + p2.accepted + p3.accepted
	assert ca.fifo_ok
	assert ca.closed_ok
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
