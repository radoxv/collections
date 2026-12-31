module main

import base.context as bctx
import base.errors
import collections
import collections.bitset
import collections.cache
import collections.hash
import collections.persistent
import collections.probability
import collections.queue
import collections.search
import collections.slots
import collections.spatial
import collections.text
import collections.tree

fn check_fixed_push(mut fv collections.FixedVec[int], val int) ! {
	ok := fv.try_push(val)!
	if !ok || fv.len() != 1 {
		return error('expected one item in the fixed vector')
	}
}

fn check_queue_push(mut q queue.Queue[int], val int) ! {
	ok := q.try_push(val)!
	if !ok {
		return error('queue rejected the first push')
	}
}

fn cache_put(mut c cache.Cache[u64, int], key u64, val int) ! {
	admitted := c.set(key, val, 1, cache.no_expiry())!
	if !admitted {
		return error('cache rejected the first entry')
	}
}

fn run_tour() ! {
	// 1. Root collections: FixedVec & Deque
	mut fv := collections.new_fixed_vec[int](4)!
	defer {
		fv.destroy()
	}
	check_fixed_push(mut fv, 10)!

	// 2. Generational SlotMap
	mut store := slots.new_slot_map[int](slots.SlotMapConfig{
		capacity:       8
		max_generation: 16
		wrap_policy:    .retire_slot
		zero_on_remove: true
	})!
	defer {
		store.destroy()
	}
	h := store.insert(42)!
	if (store.get(h) or { -1 }) != 42 {
		return error('slot lookup failed')
	}

	// 3. Local Ring & concurrent bounded Queue
	mut ring := queue.new_ring[int](4)!
	defer {
		ring.destroy()
	}
	ring.push(100)!
	if (ring.pop() or { -1 }) != 100 {
		return error('ring pop failed')
	}

	mut q := queue.new_queue[int](queue.QueueConfig{
		capacity:    4
		zero_on_pop: true
	})!
	defer {
		q.destroy()
	}
	check_queue_push(mut q, 7)!
	q.close()
	popped, has_item := q.try_pop()!
	if !has_item || popped != 7 {
		return error('closed queue did not drain the pending item')
	}

	// 4. BitSet & Roaring Bitmap
	mut bs := bitset.new_bit_set(64)!
	defer {
		bs.destroy()
	}
	bs.set(5)!
	bs.set(60)!
	if bs.count() != 2 {
		return error('expected two set bits')
	}

	// 5. Keyed SipHash-2-4 HashMap
	seed := hash.HashSeed{
		k0: 0x0706050403020100
		k1: 0x0f0e0d0c0b0a0908
	}
	mut hm := hash.new_hash_map[u64, int](hash.HashMapConfig{
		initial_cap:  8
		max_cap:      64
		max_load_num: 3
		max_load_den: 4
		seed:         seed
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		hm.destroy()
	}
	hm.insert(1, 99)!
	if (hm.get(1) or { -1 }) != 99 {
		return error('hash map lookup failed')
	}

	// 6. Ordered Heap & Adaptive Radix Tree
	mut hp := tree.new_heap[int](tree.HeapConfig{
		initial_cap: 4
		max_cap:     16
	}, collections.compare_int)!
	defer {
		hp.destroy()
	}
	hp.push(30)!
	hp.push(10)!
	if (hp.pop() or { -1 }) != 10 {
		return error('heap did not return the minimum')
	}

	mut art := tree.new_art[int](tree.ArtConfig{
		max_entries:   16
		max_nodes:     16
		max_key_bytes: 32
	})!
	defer {
		art.destroy()
	}
	art.insert('/api/v1', 100)!
	if (art.get('/api/v1') or { -1 }) != 100 {
		return error('adaptive radix tree lookup failed')
	}

	// 7. Monotonic-clock bounded Cache (LRU + S3-FIFO)
	mut c := cache.new_cache[u64, int](cache.CacheConfig{
		max_entries: 4
		max_weight:  64
		admission:   .always_admit
		seed:        seed
		clock:       bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		c.destroy()
	}
	cache_put(mut c, 1, 123)!
	if (c.get(1) or { -1 }) != 123 {
		return error('LRU cache lookup failed')
	}

	mut s3 := cache.new_cache[u64, int](cache.CacheConfig{
		max_entries:       4
		max_weight:        64
		admission:         .s3fifo
		small_max_entries: 1
		small_max_weight:  16
		ghost_max_entries: 4
		seed:              seed
		clock:             bctx.system_monotonic_source()
	}, hash.hash_u64_key, hash.eq_u64)!
	defer {
		s3.destroy()
	}
	cache_put(mut s3, 1, 456)!
	if (s3.get(1) or { -1 }) != 456 {
		return error('S3-FIFO cache lookup failed')
	}

	// 8. UTF-8 TextIndex
	mut ti := text.new_text_index('hi\na€b\n')!
	defer {
		ti.destroy()
	}
	lp := ti.line_at(7)!
	if lp.line != 1 || lp.col_runes != 2 {
		return error('unexpected UTF-8 line or column')
	}

	// 9. Seeded Bloom filter
	mut bf := probability.new_bloom(probability.BloomConfig{
		bit_count:  128
		hash_count: 3
		seed:       seed
	})!
	defer {
		bf.destroy()
	}
	key_bytes := [u8(`k`), `1`]
	defer {
		unsafe { key_bytes.free() }
	}
	bf.add(key_bytes)!
	if !bf.maybe_contains(key_bytes) {
		return error('Bloom filter missed the inserted key')
	}

	// 10. PersistentVector snapshot immutability
	mut v0 := persistent.new_vector[int](persistent.PersistentVectorConfig{
		max_entries: 16
	})!
	defer {
		v0.destroy()
	}
	mut v1 := v0.append(55)!
	defer {
		v1.destroy()
	}
	if v0.len() != 0 || v1.len() != 1 || v1.at(0)! != 55 {
		return error('unexpected persistent vector snapshot')
	}

	// 11. Checked Morton Z-order
	if spatial.morton2(3, 5) != 39 {
		return error('unexpected Morton code')
	}

	// 12. Validated SortedView
	mut sorted := []int{cap: 3}
	sorted << 10
	sorted << 20
	sorted << 30
	defer {
		unsafe { sorted.free() }
	}
	sv := search.new_sorted_view[int](sorted, collections.compare_int)!
	if sv.lower_bound(20) != 1 {
		return error('unexpected sorted view lower bound')
	}

	println('radoxv/collections tour passed')
}

fn main() {
	run_tour() or {
		eprintln(err.msg())
		errors.destroy_error(err)
		eprintln('collections tour failed')
		exit(1)
	}
}
