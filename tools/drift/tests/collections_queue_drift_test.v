module main

import drift_v
import collections.queue
import base.context as bctx
import base.errors
import time
import x.json2

fn decode_int_samples(any_val json2.Any) ![]int {
	arr := any_val as []json2.Any
	mut out := []int{cap: arr.len}
	for item in arr {
		match item {
			i64 { out << int(item) }
			int { out << item }
			f64 { out << int(item) }
			else { return error('sample item is not an integer') }
		}
	}
	return out
}

fn expect_queue_closed_pop(mut q queue.Queue[int]) bool {
	_, _ := q.try_pop() or {
		is_closed := errors.code_of(err) == queue.err_closed
		errors.destroy_error(err)
		return is_closed
	}
	return false
}

fn expect_mpsc_closed_pop(mut q queue.MpscQueue[int]) bool {
	_, _ := q.try_pop() or {
		is_closed := errors.code_of(err) == queue.err_closed
		errors.destroy_error(err)
		return is_closed
	}
	return false
}

fn drain_spsc_until_closed(mut spsc queue.SpscQueue[int]) []int {
	mut out := []int{cap: 4}
	for {
		v, g := spsc.try_pop() or {
			assert errors.code_of(err) == queue.err_closed
			errors.destroy_error(err)
			return out
		}
		if g {
			out << v
		}
	}
	return out
}

fn run_queue_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut items_out := []json2.Any{}

	match op {
		'ring_fifo_wrap' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut r := queue.new_ring[int](limit)!
			defer {
				r.destroy()
			}
			r.push(samples[0])!
			r.push(samples[1])!
			r.push(samples[2])!
			int_out = i64(r.pop() or { -1 })
			int_sec = i64(r.pop() or { -1 })
			r.push(samples[3])!
			r.push(samples[4])!
			mut it := r.iter()
			items_out = []json2.Any{cap: r.len()}
			for v in it {
				items_out << json2.Any(i64(v))
			}
		}
		'ring_full_atomic' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut r := queue.new_ring[int](limit)!
			defer {
				r.destroy()
			}
			for i in 0 .. limit {
				r.push(samples[i])!
			}
			r.push(samples[limit]) or {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(r.len())
			mut it := r.iter()
			items_out = []json2.Any{cap: r.len()}
			for v in it {
				items_out << json2.Any(i64(v))
			}
		}
		'ring_invalid_and_zero' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			if mut r := queue.new_ring[int](limit) {
				r.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut z := queue.Ring[int]{}
			z.push(1) or {
				bool_out = errors.code_of(err) == queue.err_uninitialized
				errors.destroy_error(err)
			}
		}
		'queue_try_full_empty' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			_ = q.try_push(samples[0])!
			_ = q.try_push(samples[1])!
			bool_out = q.try_push(samples[2])!
			items_out = []json2.Any{cap: limit}
			for _ in 0 .. limit {
				v, got := q.try_pop()!
				if got {
					items_out << json2.Any(i64(v))
				}
			}
			_, empty_got := q.try_pop()!
			bool_sec = empty_got
		}
		'queue_close_drain' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			extra := int(ctx.when_int(case_id, 'int_extra')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			for s in samples {
				_ = q.try_push(s)!
			}
			q.close()
			if _ := q.try_push(extra) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			items_out = []json2.Any{cap: samples.len}
			for _ in 0 .. samples.len {
				v, got := q.try_pop()!
				if got {
					items_out << json2.Any(i64(v))
				}
			}
			bool_out = expect_queue_closed_pop(mut q)
		}
		'queue_blocking_roundtrip' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			val_in := int(ctx.when_int(case_id, 'int_input')!)
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			mut b := bctx.background()
			q.push(mut b, val_in)!
			int_out = i64(q.pop(mut b)!)
			int_sec = i64(q.len())
		}
		'queue_pop_canceled' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			mut root := bctx.background()
			mut cctx, mut cancel := bctx.with_cancel_bounded(mut root, 4, 4)!
			defer {
				cancel.close()
				cctx.destroy()
			}
			cancel.cancel()
			if _ := q.pop(mut cctx) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'queue_push_timeout' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			val_in := int(ctx.when_int(case_id, 'int_input')!)
			val_arg := int(ctx.when_int(case_id, 'int_arg')!)
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			_ = q.try_push(val_in)!
			mut root := bctx.background()
			mut tctx, mut cancel := bctx.with_timeout_bounded(mut root, 1 * time.nanosecond,
				4, 4)!
			defer {
				cancel.close()
				tctx.destroy()
			}
			time.sleep(2 * time.millisecond)
			q.push(mut tctx, val_arg) or {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(q.len())
		}
		'queue_invalid_context' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			val_in := int(ctx.when_int(case_id, 'int_input')!)
			mut q := queue.new_queue[int](queue.QueueConfig{
				capacity:    limit
				zero_on_pop: false
			})!
			defer {
				q.destroy()
			}
			mut bad_ctx := bctx.Context{}
			q.push(mut bad_ctx, val_in) or {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'spsc_mpsc_cap1_drain' {
			limit := int(ctx.when_int(case_id, 'int_limit')!)
			samples := decode_int_samples(ctx.when_any(case_id, 'samples')!)!
			defer {
				unsafe { samples.free() }
			}
			mut spsc := queue.new_spsc[int](queue.SpscConfig{
				capacity:         limit
				cache_line_bytes: 64
			})!
			defer {
				spsc.destroy()
			}
			_ = spsc.try_push(samples[0])!
			_ = spsc.try_push(samples[1])!
			v0, g0 := spsc.try_pop()!
			assert g0 && v0 == samples[0]
			_ = spsc.try_push(samples[2])!
			_ = spsc.try_push(samples[3])!
			spsc.close()
			spsc_drained := drain_spsc_until_closed(mut spsc)
			assert spsc_drained.len == 3 && spsc_drained[0] == samples[1]
				&& spsc_drained[1] == samples[2] && spsc_drained[2] == samples[3]
			unsafe { spsc_drained.free() }

			// MPSC capacity == 1 across multiple 2-phase sequence cycles + close/drain.
			mut mpsc := queue.new_mpsc[int](queue.MpscConfig{
				capacity: 1
			})!
			defer {
				mpsc.destroy()
			}
			items_out = []json2.Any{cap: samples.len}
			for i := 0; i < samples.len - 1; i++ {
				assert mpsc.try_push(samples[i])!
				assert !mpsc.try_push(999)!
				v, g := mpsc.try_pop()!
				assert g
				items_out << json2.Any(i64(v))
			}
			assert mpsc.try_push(samples[samples.len - 1])!
			mpsc.close()
			if _ := mpsc.try_push(999) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			v_last, g_last := mpsc.try_pop()!
			assert g_last
			items_out << json2.Any(i64(v_last))
			bool_out = expect_mpsc_closed_pop(mut mpsc)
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
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['items'] = json2.Any(items_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			if items_out.cap > 0 {
				items_out.free()
			}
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

fn test_collections_queue_contract() ! {
	cases := [
		'ring-non-power-of-two-fifo-and-wrap',
		'ring-push-full-error-atomic',
		'ring-zero-capacity-and-zero-value-rejected',
		'queue-try-push-full-and-try-pop-empty-non-error',
		'queue-close-rejects-push-and-drains-fifo',
		'queue-blocking-push-and-pop-succeed',
		'queue-pop-canceled-context-rejected',
		'queue-push-deadline-exceeded-rejected',
		'queue-uninitialized-context-rejected',
		'spsc-and-mpsc-cap1-wrap-close-drain',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-queue'
		test:     'tools.drift.tests.collections_queue_drift_test#test_collections_queue_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_queue_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
