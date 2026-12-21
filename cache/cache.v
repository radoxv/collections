// Module cache provides weight-bounded single-owner LruCache[K, V],
// TinyLfuPolicy frequency admission estimator, and thread-safe ref-counted
// monotonic-clock TTL Cache[K, V] supporting LRU, TinyLFU, and S3-FIFO policies.
// Both caches own their backing storage, not their keys or values. Eviction,
// expiration, overwrite, clear, and destroy do not run element destructors.
// Under -gc none, use plain values (POD) or externally owned views whose
// backing outlives every cache entry and caller-held copy that borrows it.
// Runtime dependencies: collections.hash, memory, base.errors, base.context, sync.
module cache

import memory
import base.errors
import base.context as bctx
import collections.hash
import sync

// Local stable error codes for module cache (20600..20699).
pub const err_invalid_config = 20601
pub const err_uninitialized = 20602
pub const err_invalid_weight = 20603
pub const err_invalid_expiry = 20604
pub const err_clock_regression = 20605
pub const err_overflow = 20606

const s3_queue_small = u8(1)
const s3_queue_main = u8(2)

// AdmissionMode selects the cache admission/eviction policy. `.unset` fails closed.
pub enum AdmissionMode {
	unset
	always_admit
	tiny_lfu
	s3fifo
}

// ExpiryMode selects the TTL expiration policy for a cache entry. `.unset` fails closed.
pub enum ExpiryMode {
	unset
	none_expiry
	ttl
}

// ExpirySpec specifies entry expiration behavior.
pub struct ExpirySpec {
pub:
	mode   ExpiryMode
	ttl_ns u64
}

// no_expiry constructs an ExpirySpec with no TTL expiration.
pub fn no_expiry() ExpirySpec {
	return ExpirySpec{
		mode:   .none_expiry
		ttl_ns: 0
	}
}

// ttl_expiry constructs a validated TTL ExpirySpec, rejecting ttl_ns == 0 with err_invalid_expiry.
pub fn ttl_expiry(ttl_ns u64) !ExpirySpec {
	if ttl_ns == 0 {
		return errors.new_literal(err_invalid_expiry, .invalid_input, 'ttl_ns must be positive')
	}
	return ExpirySpec{
		mode:   .ttl
		ttl_ns: ttl_ns
	}
}

// CacheStats records cumulative cache counters and current occupancy/weight.
pub struct CacheStats {
pub:
	hits               u64
	misses             u64
	inserts            u64
	updates            u64
	evictions          u64
	expirations        u64
	admitted           u64
	rejected_by_policy u64
	current_entries    int
	current_weight     u64
}

// LruConfig configures a single-owner weight-bounded LruCache[K, V].
pub struct LruConfig {
pub:
	max_entries int
	max_weight  u64
	seed        hash.HashSeed
}

struct LruNode[K, V] {
mut:
	key        K
	value      V
	weight     u64
	hash       u64
	prev       int
	next       int
	expiry_ns  u64
	has_expiry bool
	in_use     bool
	queue      u8
	freq       u8
}

struct IndexBucket {
mut:
	hash     u64
	node_idx int
}

fn alloc_buf[T](count int) !memory.Buffer[T] {
	if buf := memory.buffer[T](count) {
		return buf
	} else {
		code := errors.code_of(err)
		unsafe { err.free() }
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'allocation size overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'buffer allocation failed')
	}
}

fn compute_table_cap(max_entries int) !int {
	if max_entries < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_entries must be positive')
	}
	doubled := memory.checked_mul_u64(u64(max_entries), 2) or {
		unsafe { err.free() }
		return errors.new_literal(err_overflow, .invalid_input, 'table capacity overflow')
	}
	mut cap_u := u64(4)
	for cap_u < doubled {
		if cap_u > u64(max_int) / 2 {
			return errors.new_literal(err_overflow, .invalid_input, 'table capacity overflow')
		}
		cap_u <<= 1
	}
	if cap_u > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'table capacity overflow')
	}
	return int(cap_u)
}

// LruCache[K, V] is a single-owner, non-thread-safe, O(1) index-linked LRU cache
// bounded by both max_entries and max_weight with zero per-entry heap fragmentation.
pub struct LruCache[K, V] {
mut:
	nodes       memory.Buffer[LruNode[K, V]]
	buckets     memory.Buffer[IndexBucket]
	nodes_ptr   &LruNode[K, V] = unsafe { nil }
	buckets_ptr &IndexBucket   = unsafe { nil }
	max_entries int
	max_weight  u64
	table_cap   int
	count       int
	cur_weight  u64
	head        int
	tail        int
	free_head   int
	hits        u64
	misses      u64
	inserts     u64
	updates     u64
	evictions   u64
	admitted    u64
	builder     hash.HashBuilder
	hash_fn     hash.HasherFn[K] = unsafe { nil }
	eq_fn       hash.EqFn[K]     = unsafe { nil }
	initialized bool
}

// new_lru_cache constructs an LruCache[K, V] with explicit entry/weight limits and hash/eq functions.
pub fn new_lru_cache[K, V](cfg LruConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !LruCache[K, V] {
	if cfg.max_entries < 1 || cfg.max_weight == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_entries and max_weight must be positive')
	}
	if voidptr(hash_fn) == unsafe { nil } || voidptr(eq_fn) == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'hash_fn and eq_fn must be non-nil')
	}
	table_cap := compute_table_cap(cfg.max_entries)!
	mut nodes := alloc_buf[LruNode[K, V]](cfg.max_entries)!
	mut buckets := alloc_buf[IndexBucket](table_cap) or {
		nodes.destroy()
		return err
	}
	for i in 0 .. cfg.max_entries {
		next_free := if i + 1 < cfg.max_entries { i + 1 } else { -1 }
		nodes.set(i, LruNode[K, V]{
			prev:   -1
			next:   next_free
			in_use: false
		}) or {
			nodes.destroy()
			buckets.destroy()
			return err
		}
	}
	for i in 0 .. table_cap {
		buckets.set(i, IndexBucket{
			hash:     0
			node_idx: -1
		}) or {
			nodes.destroy()
			buckets.destroy()
			return err
		}
	}
	nodes_addr := nodes.address() or {
		nodes.destroy()
		buckets.destroy()
		return err
	}
	buckets_addr := buckets.address() or {
		nodes.destroy()
		buckets.destroy()
		return err
	}
	return LruCache[K, V]{
		nodes:       nodes
		buckets:     buckets
		nodes_ptr:   unsafe { &LruNode[K, V](voidptr(nodes_addr)) }
		buckets_ptr: unsafe { &IndexBucket(voidptr(buckets_addr)) }
		max_entries: cfg.max_entries
		max_weight:  cfg.max_weight
		table_cap:   table_cap
		count:       0
		cur_weight:  0
		head:        -1
		tail:        -1
		free_head:   0
		builder:     hash.new_hash_builder(cfg.seed)
		hash_fn:     hash_fn
		eq_fn:       eq_fn
		initialized: true
	}
}

fn (c &LruCache[K, V]) node_ptr(idx int) &LruNode[K, V] {
	return unsafe { c.nodes_ptr + idx }
}

fn (c &LruCache[K, V]) bucket_ptr(idx int) &IndexBucket {
	return unsafe { c.buckets_ptr + idx }
}

fn (c &LruCache[K, V]) find_node_idx(h u64, key K) int {
	mask := u64(c.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. c.table_cap {
		b := c.bucket_ptr(pos)
		if b.node_idx == -1 {
			return -1
		}
		if b.hash == h {
			n := c.node_ptr(b.node_idx)
			if c.eq_fn(n.key, key) {
				return b.node_idx
			}
		}
		pos = (pos + 1) & int(mask)
	}
	return -1
}

fn (mut c LruCache[K, V]) insert_bucket(h u64, node_idx int) {
	mask := u64(c.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. c.table_cap {
		mut b := c.bucket_ptr(pos)
		if b.node_idx == -1 {
			b.hash = h
			b.node_idx = node_idx
			return
		}
		pos = (pos + 1) & int(mask)
	}
}

fn (mut c LruCache[K, V]) remove_bucket(h u64, node_idx int) {
	mask := u64(c.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. c.table_cap {
		b := c.bucket_ptr(pos)
		if b.node_idx == -1 {
			return
		}
		if b.node_idx == node_idx {
			break
		}
		pos = (pos + 1) & int(mask)
	}
	mut cur := pos
	mut next := (cur + 1) & int(mask)
	for _ in 0 .. c.table_cap {
		nb := c.bucket_ptr(next)
		if nb.node_idx == -1 {
			break
		}
		home := int(nb.hash & mask)
		if ((next - home) & int(mask)) >= ((next - cur) & int(mask)) {
			mut cb := c.bucket_ptr(cur)
			cb.hash = nb.hash
			cb.node_idx = nb.node_idx
			cur = next
		}
		next = (next + 1) & int(mask)
	}
	mut empty_b := c.bucket_ptr(cur)
	empty_b.hash = 0
	empty_b.node_idx = -1
}

fn (mut c LruCache[K, V]) unlink_node(idx int) {
	mut n := c.node_ptr(idx)
	p := n.prev
	nx := n.next
	if p != -1 {
		mut pn := c.node_ptr(p)
		pn.next = nx
	} else {
		c.head = nx
	}
	if nx != -1 {
		mut nn := c.node_ptr(nx)
		nn.prev = p
	} else {
		c.tail = p
	}
	n.prev = -1
	n.next = -1
}

fn (mut c LruCache[K, V]) push_front(idx int) {
	mut n := c.node_ptr(idx)
	n.prev = -1
	n.next = c.head
	if c.head != -1 {
		mut hn := c.node_ptr(c.head)
		hn.prev = idx
	}
	c.head = idx
	if c.tail == -1 {
		c.tail = idx
	}
}

fn (mut c LruCache[K, V]) move_to_front(idx int) {
	if c.head == idx {
		return
	}
	c.unlink_node(idx)
	c.push_front(idx)
}

fn (mut c LruCache[K, V]) evict_lru_tail() {
	if c.tail == -1 {
		return
	}
	idx := c.tail
	mut n := c.node_ptr(idx)
	h := n.hash
	w := n.weight
	c.remove_bucket(h, idx)
	c.unlink_node(idx)
	n.key = K{}
	n.value = V{}
	n.weight = 0
	n.hash = 0
	n.in_use = false
	n.next = c.free_head
	c.free_head = idx
	c.count--
	c.cur_weight -= w
	c.evictions++
}

// get looks up key, promoting a hit to MRU and updating hits/misses.
pub fn (mut c LruCache[K, V]) get(key K) ?V {
	if !c.initialized || !c.nodes.is_valid() {
		return none
	}
	h := c.hash_fn(c.builder, key)
	idx := c.find_node_idx(h, key)
	if idx < 0 {
		c.misses++
		return none
	}
	c.move_to_front(idx)
	c.hits++
	return c.node_ptr(idx).value
}

// peek inspects key without altering LRU recency or stats.
pub fn (c &LruCache[K, V]) peek(key K) ?V {
	if !c.initialized || !c.nodes.is_valid() {
		return none
	}
	h := c.hash_fn(c.builder, key)
	idx := c.find_node_idx(h, key)
	if idx < 0 {
		return none
	}
	return c.node_ptr(idx).value
}

// set inserts or updates key with value and weight, evicting LRU entries as needed.
// Rejects uninitialized cache (err_uninitialized) and invalid weights (err_invalid_weight) atomically.
pub fn (mut c LruCache[K, V]) set(key K, value V, weight u64) ! {
	if !c.initialized || !c.nodes.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized lru cache')
	}
	if weight == 0 || weight > c.max_weight {
		return errors.new_literal(err_invalid_weight, .invalid_input, 'entry weight must be in [1, max_weight]')
	}
	h := c.hash_fn(c.builder, key)
	idx := c.find_node_idx(h, key)
	if idx >= 0 {
		c.move_to_front(idx)
		mut n := c.node_ptr(idx)
		c.cur_weight -= n.weight
		for c.cur_weight > c.max_weight - weight && c.tail != -1 {
			c.evict_lru_tail()
		}
		n.value = value
		n.weight = weight
		c.cur_weight += weight
		c.updates++
		return
	}
	for (c.count >= c.max_entries || c.cur_weight > c.max_weight - weight) && c.tail != -1 {
		c.evict_lru_tail()
	}
	new_idx := c.free_head
	mut nn := c.node_ptr(new_idx)
	c.free_head = nn.next
	nn.key = key
	nn.value = value
	nn.weight = weight
	nn.hash = h
	nn.prev = -1
	nn.next = -1
	nn.in_use = true
	c.push_front(new_idx)
	c.insert_bucket(h, new_idx)
	c.count++
	c.cur_weight += weight
	c.inserts++
	c.admitted++
}

// remove deletes key if present and returns its stored value.
pub fn (mut c LruCache[K, V]) remove(key K) ?V {
	if !c.initialized || !c.nodes.is_valid() {
		return none
	}
	h := c.hash_fn(c.builder, key)
	idx := c.find_node_idx(h, key)
	if idx < 0 {
		return none
	}
	mut n := c.node_ptr(idx)
	val := n.value
	w := n.weight
	c.remove_bucket(h, idx)
	c.unlink_node(idx)
	n.key = K{}
	n.value = V{}
	n.weight = 0
	n.hash = 0
	n.in_use = false
	n.next = c.free_head
	c.free_head = idx
	c.count--
	c.cur_weight -= w
	return val
}

// stats returns a snapshot of cache counters and current occupancy.
pub fn (c &LruCache[K, V]) stats() CacheStats {
	return CacheStats{
		hits:            c.hits
		misses:          c.misses
		inserts:         c.inserts
		updates:         c.updates
		evictions:       c.evictions
		admitted:        c.admitted
		current_entries: c.count
		current_weight:  c.cur_weight
	}
}

// len returns the current number of entries in c.
pub fn (c &LruCache[K, V]) len() int {
	return if c.initialized { c.count } else { 0 }
}

// weight returns the current total weight of entries in c.
pub fn (c &LruCache[K, V]) weight() u64 {
	return if c.initialized { c.cur_weight } else { 0 }
}

// is_empty reports whether c holds zero entries.
pub fn (c &LruCache[K, V]) is_empty() bool {
	return !c.initialized || c.count == 0
}

// clear removes all entries while retaining capacity.
pub fn (mut c LruCache[K, V]) clear() {
	if !c.initialized || !c.nodes.is_valid() {
		return
	}
	for i in 0 .. c.max_entries {
		next_free := if i + 1 < c.max_entries { i + 1 } else { -1 }
		mut n := c.node_ptr(i)
		n.key = K{}
		n.value = V{}
		n.weight = 0
		n.hash = 0
		n.prev = -1
		n.next = next_free
		n.in_use = false
	}
	for i in 0 .. c.table_cap {
		mut b := c.bucket_ptr(i)
		b.hash = 0
		b.node_idx = -1
	}
	c.count = 0
	c.cur_weight = 0
	c.head = -1
	c.tail = -1
	c.free_head = 0
}

// destroy releases all backing buffers idempotently.
pub fn (mut c LruCache[K, V]) destroy() {
	if !c.initialized {
		return
	}
	c.nodes.destroy()
	c.buckets.destroy()
	c.nodes_ptr = unsafe { nil }
	c.buckets_ptr = unsafe { nil }
	c.initialized = false
	c.max_entries = 0
	c.max_weight = 0
	c.table_cap = 0
	c.count = 0
	c.cur_weight = 0
	c.head = -1
	c.tail = -1
	c.free_head = -1
}

// TinyLfuConfig configures a TinyLfuPolicy frequency estimator.
pub struct TinyLfuConfig {
pub:
	sketch_width    int
	reset_threshold u64
	seed            hash.HashSeed
}

// TinyLfuPolicy is a 4-row 4-bit saturating Count-Min sketch + doorkeeper filter
// with periodic halving at reset_threshold. Single owner (`destroy()` idempotent).
pub struct TinyLfuPolicy {
mut:
	counters        memory.Buffer[u8]
	doorkeeper      memory.Buffer[u64]
	sketch_width    int
	reset_threshold u64
	sample_count    u64
	builder         hash.HashBuilder
	initialized     bool
}

// new_tiny_lfu_policy constructs a TinyLfuPolicy with power-of-two sketch_width >= 16 and reset_threshold >= 1.
pub fn new_tiny_lfu_policy(cfg TinyLfuConfig) !TinyLfuPolicy {
	if cfg.sketch_width < 16 || !memory.is_power_of_two(u64(cfg.sketch_width)) || cfg.reset_threshold == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'sketch_width must be power of two >= 16 and reset_threshold >= 1')
	}
	total_bytes := memory.checked_mul_u64(4, u64(cfg.sketch_width)) or {
		unsafe { err.free() }
		return errors.new_literal(err_overflow, .invalid_input, 'sketch size overflow')
	}
	if total_bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'sketch size overflow')
	}
	mut counters := alloc_buf[u8](int(total_bytes))!
	dk_words := (cfg.sketch_width + 63) / 64
	mut doorkeeper := alloc_buf[u64](dk_words) or {
		counters.destroy()
		return err
	}
	return TinyLfuPolicy{
		counters:        counters
		doorkeeper:      doorkeeper
		sketch_width:    cfg.sketch_width
		reset_threshold: cfg.reset_threshold
		sample_count:    0
		builder:         hash.new_hash_builder(cfg.seed)
		initialized:     true
	}
}

fn (p &TinyLfuPolicy) hashes_for(key_hash u64) (int, int, int, int, int) {
	mask := u64(p.sketch_width - 1)
	h0 := p.builder.hash_u64(key_hash)
	h1 := p.builder.hash_u64(key_hash ^ u64(0x9e3779b97f4a7c15))
	dk_idx := int(h0 & mask)
	r0 := int(h0 & mask)
	r1 := int(((h0 >> 16) + h1) & mask)
	r2 := int(((h0 >> 32) + (h1 >> 16) * 3) & mask)
	r3 := int(((h0 >> 48) + (h1 >> 32) * 5) & mask)
	return dk_idx, r0, r1, r2, r3
}

fn (p &TinyLfuPolicy) counter_at(idx int) u8 {
	return p.counters.at(idx) or {
		unsafe { err.free() }
		0
	}
}

fn (mut p TinyLfuPolicy) inc_counter(idx int) {
	v := p.counter_at(idx)
	if v < 15 {
		p.counters.set(idx, v + 1) or { unsafe { err.free() } }
	}
}

fn (p &TinyLfuPolicy) dk_word_at(idx int) u64 {
	return p.doorkeeper.at(idx) or {
		unsafe { err.free() }
		0
	}
}

fn (mut p TinyLfuPolicy) halve_and_clear() {
	n := 4 * p.sketch_width
	for i in 0 .. n {
		v := p.counter_at(i)
		p.counters.set(i, v >> 1) or { unsafe { err.free() } }
	}
	p.doorkeeper.zeroize() or { unsafe { err.free() } }
	p.sample_count = 0
}

// record_access records an access for key_hash and halves counters when sample_count >= reset_threshold.
pub fn (mut p TinyLfuPolicy) record_access(key_hash u64) ! {
	if !p.initialized || !p.counters.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized tiny_lfu policy')
	}
	dk_idx, r0, r1, r2, r3 := p.hashes_for(key_hash)
	dk_word := dk_idx >> 6
	dk_bit := u64(1) << u64(dk_idx & 63)
	word_val := p.dk_word_at(dk_word)
	if (word_val & dk_bit) == 0 {
		p.doorkeeper.set(dk_word, word_val | dk_bit) or { unsafe { err.free() } }
	} else {
		w := p.sketch_width
		p.inc_counter(r0)
		p.inc_counter(w + r1)
		p.inc_counter(2 * w + r2)
		p.inc_counter(3 * w + r3)
	}
	p.sample_count++
	if p.sample_count >= p.reset_threshold {
		p.halve_and_clear()
	}
}

// estimate returns the estimated frequency of key_hash in [0, 15].
pub fn (p &TinyLfuPolicy) estimate(key_hash u64) u8 {
	if !p.initialized || !p.counters.is_valid() {
		return 0
	}
	dk_idx, r0, r1, r2, r3 := p.hashes_for(key_hash)
	w := p.sketch_width
	mut min_c := p.counter_at(r0)
	c1 := p.counter_at(w + r1)
	if c1 < min_c {
		min_c = c1
	}
	c2 := p.counter_at(2 * w + r2)
	if c2 < min_c {
		min_c = c2
	}
	c3 := p.counter_at(3 * w + r3)
	if c3 < min_c {
		min_c = c3
	}
	dk_seen := (p.dk_word_at(dk_idx >> 6) & (u64(1) << u64(dk_idx & 63))) != 0
	if dk_seen && min_c < 15 {
		return min_c + 1
	}
	return min_c
}

// admit reports whether candidate_hash should be admitted over victim_hash.
pub fn (p &TinyLfuPolicy) admit(candidate_hash u64, victim_hash u64) bool {
	if !p.initialized || !p.counters.is_valid() {
		return false
	}
	return p.estimate(candidate_hash) >= p.estimate(victim_hash)
}

// reset clears all counters and the doorkeeper filter.
pub fn (mut p TinyLfuPolicy) reset() {
	if !p.initialized || !p.counters.is_valid() {
		return
	}
	p.counters.zeroize() or { unsafe { err.free() } }
	p.doorkeeper.zeroize() or { unsafe { err.free() } }
	p.sample_count = 0
}

// destroy releases all backing buffers idempotently.
pub fn (mut p TinyLfuPolicy) destroy() {
	if !p.initialized {
		return
	}
	p.counters.destroy()
	p.doorkeeper.destroy()
	p.initialized = false
	p.sketch_width = 0
	p.reset_threshold = 0
	p.sample_count = 0
}

struct S3FifoGhost {
mut:
	ring         memory.Buffer[u64]
	buckets      memory.Buffer[i32]
	occupied     memory.Buffer[u64]
	ring_ptr     &u64 = unsafe { nil }
	buckets_ptr  &i32 = unsafe { nil }
	occupied_ptr &u64 = unsafe { nil }
	cap          int
	table_cap    int
	occ_words    int
	head         int
	count        int
	initialized  bool
}

fn new_s3fifo_ghost(cap int) !S3FifoGhost {
	if cap < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ghost_max_entries must be positive')
	}
	if u64(cap) > u64(max_i32) {
		return errors.new_literal(err_overflow, .invalid_input, 'ghost_max_entries exceeds i32 range')
	}
	table_cap := compute_table_cap(cap)!
	occ_words := int((u64(cap) + 63) / 64)
	mut ring := alloc_buf[u64](cap)!
	mut buckets := alloc_buf[i32](table_cap) or {
		ring.destroy()
		return err
	}
	mut occupied := alloc_buf[u64](occ_words) or {
		ring.destroy()
		buckets.destroy()
		return err
	}
	return S3FifoGhost{
		ring:        ring
		buckets:     buckets
		occupied:    occupied
		cap:         cap
		table_cap:   table_cap
		occ_words:   occ_words
		head:        0
		count:       0
		initialized: true
	}
}

fn (mut g S3FifoGhost) init_ptrs() ! {
	ring_addr := g.ring.address()!
	buckets_addr := g.buckets.address()!
	occ_addr := g.occupied.address()!
	g.ring_ptr = unsafe { &u64(voidptr(ring_addr)) }
	g.buckets_ptr = unsafe { &i32(voidptr(buckets_addr)) }
	g.occupied_ptr = unsafe { &u64(voidptr(occ_addr)) }
	for i in 0 .. g.cap {
		unsafe {
			g.ring_ptr[i] = 0
		}
	}
	for i in 0 .. g.table_cap {
		unsafe {
			g.buckets_ptr[i] = -1
		}
	}
	for i in 0 .. g.occ_words {
		unsafe {
			g.occupied_ptr[i] = 0
		}
	}
}

@[inline]
fn (g &S3FifoGhost) is_slot_occupied(slot int) bool {
	return (unsafe { g.occupied_ptr[slot >> 6] } & (u64(1) << u64(slot & 63))) != 0
}

@[inline]
fn (mut g S3FifoGhost) set_slot_occupied(slot int) {
	unsafe {
		g.occupied_ptr[slot >> 6] |= u64(1) << u64(slot & 63)
	}
}

@[inline]
fn (mut g S3FifoGhost) clear_slot_occupied(slot int) {
	unsafe {
		g.occupied_ptr[slot >> 6] &= ~(u64(1) << u64(slot & 63))
	}
}

fn (g &S3FifoGhost) find_bucket(h u64) int {
	mask := u64(g.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. g.table_cap {
		slot := unsafe { g.buckets_ptr[pos] }
		if slot == -1 {
			return -1
		}
		if unsafe { g.ring_ptr[slot] } == h {
			return pos
		}
		pos = (pos + 1) & int(mask)
	}
	return -1
}

fn (mut g S3FifoGhost) remove_bucket_at(pos int) {
	mask := u64(g.table_cap - 1)
	mut cur := pos
	mut next := (cur + 1) & int(mask)
	for _ in 0 .. g.table_cap {
		nslot := unsafe { g.buckets_ptr[next] }
		if nslot == -1 {
			break
		}
		nh := unsafe { g.ring_ptr[nslot] }
		home := int(nh & mask)
		if ((next - home) & int(mask)) >= ((next - cur) & int(mask)) {
			unsafe {
				g.buckets_ptr[cur] = nslot
			}
			cur = next
		}
		next = (next + 1) & int(mask)
	}
	unsafe {
		g.buckets_ptr[cur] = -1
	}
}

fn (mut g S3FifoGhost) insert_bucket(h u64, slot i32) {
	mask := u64(g.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. g.table_cap {
		if unsafe { g.buckets_ptr[pos] } == -1 {
			unsafe {
				g.buckets_ptr[pos] = slot
			}
			return
		}
		pos = (pos + 1) & int(mask)
	}
}

fn (mut g S3FifoGhost) consume(h u64) bool {
	if !g.initialized || g.cap <= 0 || g.count == 0 {
		return false
	}
	bpos := g.find_bucket(h)
	if bpos < 0 {
		return false
	}
	slot := int(unsafe { g.buckets_ptr[bpos] })
	g.remove_bucket_at(bpos)
	g.clear_slot_occupied(slot)
	unsafe {
		g.ring_ptr[slot] = 0
	}
	g.count--
	return true
}

fn (mut g S3FifoGhost) push(h u64) {
	if !g.initialized || g.cap <= 0 {
		return
	}
	if g.find_bucket(h) >= 0 {
		return
	}
	slot := g.head
	if g.is_slot_occupied(slot) {
		old_h := unsafe { g.ring_ptr[slot] }
		mask := u64(g.table_cap - 1)
		mut pos := int(old_h & mask)
		for _ in 0 .. g.table_cap {
			s := unsafe { g.buckets_ptr[pos] }
			if s == -1 {
				break
			}
			if s == i32(slot) {
				g.remove_bucket_at(pos)
				break
			}
			pos = (pos + 1) & int(mask)
		}
		g.clear_slot_occupied(slot)
		g.count--
	}
	unsafe {
		g.ring_ptr[slot] = h
	}
	g.set_slot_occupied(slot)
	g.insert_bucket(h, i32(slot))
	g.count++
	g.head++
	if g.head == g.cap {
		g.head = 0
	}
}

fn (mut g S3FifoGhost) clear() {
	if !g.initialized {
		return
	}
	for i in 0 .. g.cap {
		unsafe {
			g.ring_ptr[i] = 0
		}
	}
	for i in 0 .. g.table_cap {
		unsafe {
			g.buckets_ptr[i] = -1
		}
	}
	for i in 0 .. g.occ_words {
		unsafe {
			g.occupied_ptr[i] = 0
		}
	}
	g.head = 0
	g.count = 0
}

fn (mut g S3FifoGhost) destroy() {
	if !g.initialized {
		return
	}
	g.ring.destroy()
	g.buckets.destroy()
	g.occupied.destroy()
	g.ring_ptr = unsafe { nil }
	g.buckets_ptr = unsafe { nil }
	g.occupied_ptr = unsafe { nil }
	g.cap = 0
	g.table_cap = 0
	g.occ_words = 0
	g.head = 0
	g.count = 0
	g.initialized = false
}

// CacheConfig configures a thread-safe bounded Cache[K, V] with admission/eviction policy and monotonic clock.
// For `.tiny_lfu`, set `sketch_width` (power of two >= 16) and `reset_threshold >= 1`.
// For `.s3fifo`, set `small_max_entries` in [1, max_entries], `small_max_weight` in [1, max_weight],
// and `ghost_max_entries >= 1`.
pub struct CacheConfig {
pub:
	max_entries       int
	max_weight        u64
	admission         AdmissionMode
	sketch_width      int
	reset_threshold   u64
	small_max_entries int
	small_max_weight  u64
	ghost_max_entries int
	seed              hash.HashSeed
	clock             bctx.MonotonicClockRef
}

struct CacheState[K, V] {
mut:
	mtx                &sync.Mutex = unsafe { nil }
	ref_count          u64
	nodes              memory.Buffer[LruNode[K, V]]
	buckets            memory.Buffer[IndexBucket]
	nodes_ptr          &LruNode[K, V] = unsafe { nil }
	buckets_ptr        &IndexBucket   = unsafe { nil }
	max_entries        int
	max_weight         u64
	small_max_entries  int
	small_max_weight   u64
	table_cap          int
	count              int
	cur_weight         u64
	head               int
	tail               int
	small_head         int
	small_tail         int
	small_count        int
	small_weight       u64
	main_head          int
	main_tail          int
	main_count         int
	main_weight        u64
	free_head          int
	expiry_count       int
	min_expiry_ns      u64
	admission          AdmissionMode
	policy             TinyLfuPolicy
	ghost              S3FifoGhost
	clock              bctx.MonotonicClockRef
	last_now_ns        u64
	hits               u64
	misses             u64
	inserts            u64
	updates            u64
	evictions          u64
	expirations        u64
	admitted           u64
	rejected_by_policy u64
	builder            hash.HashBuilder
	hash_fn            hash.HasherFn[K] = unsafe { nil }
	eq_fn              hash.EqFn[K]     = unsafe { nil }
}

// Cache[K, V] is a thread-safe, ref-counted bounded LRU/TinyLFU/S3-FIFO cache with monotonic TTL expiry.
// Call clone_handle() before cross-thread handoff and destroy() on every owned handle.
pub struct Cache[K, V] {
mut:
	state &CacheState[K, V] = unsafe { nil }
}

// new_cache constructs a thread-safe Cache[K, V] from an explicit CacheConfig.
pub fn new_cache[K, V](cfg CacheConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !Cache[K, V] {
	if cfg.max_entries < 1 || cfg.max_weight == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_entries and max_weight must be positive')
	}
	if cfg.admission == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'admission mode must not be unset')
	}
	if !cfg.clock.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'clock must be valid')
	}
	if voidptr(hash_fn) == unsafe { nil } || voidptr(eq_fn) == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'hash_fn and eq_fn must be non-nil')
	}
	mut policy := TinyLfuPolicy{}
	mut ghost := S3FifoGhost{}
	if cfg.admission == .tiny_lfu {
		policy = new_tiny_lfu_policy(TinyLfuConfig{
			sketch_width:    cfg.sketch_width
			reset_threshold: cfg.reset_threshold
			seed:            cfg.seed
		})!
	} else if cfg.admission == .s3fifo {
		if cfg.small_max_entries < 1 || cfg.small_max_entries > cfg.max_entries {
			return errors.new_literal(err_invalid_config, .invalid_input, 'small_max_entries must be in [1, max_entries]')
		}
		if cfg.small_max_weight == 0 || cfg.small_max_weight > cfg.max_weight {
			return errors.new_literal(err_invalid_config, .invalid_input, 'small_max_weight must be in [1, max_weight]')
		}
		ghost = new_s3fifo_ghost(cfg.ghost_max_entries)!
	}
	table_cap := compute_table_cap(cfg.max_entries) or {
		policy.destroy()
		ghost.destroy()
		return err
	}
	mut nodes := alloc_buf[LruNode[K, V]](cfg.max_entries) or {
		policy.destroy()
		ghost.destroy()
		return err
	}
	mut buckets := alloc_buf[IndexBucket](table_cap) or {
		nodes.destroy()
		policy.destroy()
		ghost.destroy()
		return err
	}
	for i in 0 .. cfg.max_entries {
		next_free := if i + 1 < cfg.max_entries { i + 1 } else { -1 }
		nodes.set(i, LruNode[K, V]{
			prev:   -1
			next:   next_free
			in_use: false
		}) or {
			nodes.destroy()
			buckets.destroy()
			policy.destroy()
			ghost.destroy()
			return err
		}
	}
	for i in 0 .. table_cap {
		buckets.set(i, IndexBucket{
			hash:     0
			node_idx: -1
		}) or {
			nodes.destroy()
			buckets.destroy()
			policy.destroy()
			ghost.destroy()
			return err
		}
	}
	nodes_addr := nodes.address() or {
		nodes.destroy()
		buckets.destroy()
		policy.destroy()
		ghost.destroy()
		return err
	}
	buckets_addr := buckets.address() or {
		nodes.destroy()
		buckets.destroy()
		policy.destroy()
		ghost.destroy()
		return err
	}
	mut st := &CacheState[K, V]{
		mtx:               sync.new_mutex()
		ref_count:         1
		nodes:             nodes
		buckets:           buckets
		nodes_ptr:         unsafe { &LruNode[K, V](voidptr(nodes_addr)) }
		buckets_ptr:       unsafe { &IndexBucket(voidptr(buckets_addr)) }
		max_entries:       cfg.max_entries
		max_weight:        cfg.max_weight
		small_max_entries: if cfg.admission == .s3fifo { cfg.small_max_entries } else { 0 }
		small_max_weight:  if cfg.admission == .s3fifo { cfg.small_max_weight } else { u64(0) }
		table_cap:         table_cap
		count:             0
		cur_weight:        0
		head:              -1
		tail:              -1
		small_head:        -1
		small_tail:        -1
		main_head:         -1
		main_tail:         -1
		free_head:         0
		expiry_count:      0
		min_expiry_ns:     0
		admission:         cfg.admission
		policy:            policy
		ghost:             ghost
		clock:             cfg.clock
		last_now_ns:       0
		builder:           hash.new_hash_builder(cfg.seed)
		hash_fn:           hash_fn
		eq_fn:             eq_fn
	}
	if cfg.admission == .s3fifo {
		st.ghost.init_ptrs() or {
			st.nodes.destroy()
			st.buckets.destroy()
			st.policy.destroy()
			st.ghost.destroy()
			st.mtx.destroy()
			unsafe {
				free(st.mtx)
				free(st)
			}
			return err
		}
	}
	return Cache[K, V]{
		state: st
	}
}

// clone_handle increments the shared reference count and returns an independent handle.
pub fn (c &Cache[K, V]) clone_handle() !Cache[K, V] {
	if c.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized cache')
	}
	mut st := unsafe { &CacheState[K, V](c.state) }
	st.mtx.lock()
	st.ref_count++
	st.mtx.unlock()
	return Cache[K, V]{
		state: st
	}
}

fn (st &CacheState[K, V]) node_ptr(idx int) &LruNode[K, V] {
	return unsafe { st.nodes_ptr + idx }
}

fn (st &CacheState[K, V]) bucket_ptr(idx int) &IndexBucket {
	return unsafe { st.buckets_ptr + idx }
}

fn (st &CacheState[K, V]) find_node_idx(h u64, key K) int {
	mask := u64(st.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. st.table_cap {
		b := st.bucket_ptr(pos)
		if b.node_idx == -1 {
			return -1
		}
		if b.hash == h {
			n := st.node_ptr(b.node_idx)
			if st.eq_fn(n.key, key) {
				return b.node_idx
			}
		}
		pos = (pos + 1) & int(mask)
	}
	return -1
}

fn (mut st CacheState[K, V]) insert_bucket(h u64, node_idx int) {
	mask := u64(st.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. st.table_cap {
		mut b := st.bucket_ptr(pos)
		if b.node_idx == -1 {
			b.hash = h
			b.node_idx = node_idx
			return
		}
		pos = (pos + 1) & int(mask)
	}
}

fn (mut st CacheState[K, V]) remove_bucket(h u64, node_idx int) {
	mask := u64(st.table_cap - 1)
	mut pos := int(h & mask)
	for _ in 0 .. st.table_cap {
		b := st.bucket_ptr(pos)
		if b.node_idx == -1 {
			return
		}
		if b.node_idx == node_idx {
			break
		}
		pos = (pos + 1) & int(mask)
	}
	mut cur := pos
	mut next := (cur + 1) & int(mask)
	for _ in 0 .. st.table_cap {
		nb := st.bucket_ptr(next)
		if nb.node_idx == -1 {
			break
		}
		home := int(nb.hash & mask)
		if ((next - home) & int(mask)) >= ((next - cur) & int(mask)) {
			mut cb := st.bucket_ptr(cur)
			cb.hash = nb.hash
			cb.node_idx = nb.node_idx
			cur = next
		}
		next = (next + 1) & int(mask)
	}
	mut empty_b := st.bucket_ptr(cur)
	empty_b.hash = 0
	empty_b.node_idx = -1
}

fn (mut st CacheState[K, V]) unlink_node(idx int) {
	mut n := st.node_ptr(idx)
	p := n.prev
	nx := n.next
	if p != -1 {
		mut pn := st.node_ptr(p)
		pn.next = nx
	} else {
		st.head = nx
	}
	if nx != -1 {
		mut nn := st.node_ptr(nx)
		nn.prev = p
	} else {
		st.tail = p
	}
	n.prev = -1
	n.next = -1
}

fn (mut st CacheState[K, V]) push_front(idx int) {
	mut n := st.node_ptr(idx)
	n.prev = -1
	n.next = st.head
	if st.head != -1 {
		mut hn := st.node_ptr(st.head)
		hn.prev = idx
	}
	st.head = idx
	if st.tail == -1 {
		st.tail = idx
	}
}

fn (mut st CacheState[K, V]) move_to_front(idx int) {
	if st.head == idx {
		return
	}
	st.unlink_node(idx)
	st.push_front(idx)
}

fn (mut st CacheState[K, V]) unlink_s3fifo_node(idx int) {
	mut n := st.node_ptr(idx)
	p := n.prev
	nx := n.next
	if n.queue == s3_queue_small {
		if p != -1 {
			mut pn := st.node_ptr(p)
			pn.next = nx
		} else {
			st.small_head = nx
		}
		if nx != -1 {
			mut nn := st.node_ptr(nx)
			nn.prev = p
		} else {
			st.small_tail = p
		}
		st.small_count--
		st.small_weight -= n.weight
	} else {
		if p != -1 {
			mut pn := st.node_ptr(p)
			pn.next = nx
		} else {
			st.main_head = nx
		}
		if nx != -1 {
			mut nn := st.node_ptr(nx)
			nn.prev = p
		} else {
			st.main_tail = p
		}
		st.main_count--
		st.main_weight -= n.weight
	}
	n.prev = -1
	n.next = -1
}

fn (mut st CacheState[K, V]) push_s3fifo_head(idx int, q u8) {
	mut n := st.node_ptr(idx)
	n.queue = q
	n.prev = -1
	if q == s3_queue_small {
		n.next = st.small_head
		if st.small_head != -1 {
			mut hn := st.node_ptr(st.small_head)
			hn.prev = idx
		}
		st.small_head = idx
		if st.small_tail == -1 {
			st.small_tail = idx
		}
		st.small_count++
		st.small_weight += n.weight
	} else {
		n.next = st.main_head
		if st.main_head != -1 {
			mut hn := st.node_ptr(st.main_head)
			hn.prev = idx
		}
		st.main_head = idx
		if st.main_tail == -1 {
			st.main_tail = idx
		}
		st.main_count++
		st.main_weight += n.weight
	}
}

fn (mut st CacheState[K, V]) record_expiry_added(has_exp bool, exp_ns u64) {
	if !has_exp {
		return
	}
	if st.expiry_count == 0 || exp_ns < st.min_expiry_ns {
		st.min_expiry_ns = exp_ns
	}
	st.expiry_count++
}

fn (mut st CacheState[K, V]) remove_node(idx int) {
	mut n := st.node_ptr(idx)
	h := n.hash
	w := n.weight
	had_exp := n.has_expiry
	st.remove_bucket(h, idx)
	if st.admission == .s3fifo {
		st.unlink_s3fifo_node(idx)
	} else {
		st.unlink_node(idx)
	}
	if had_exp {
		st.expiry_count--
		if st.expiry_count == 0 {
			st.min_expiry_ns = 0
		}
	}
	n.key = K{}
	n.value = V{}
	n.weight = 0
	n.hash = 0
	n.has_expiry = false
	n.expiry_ns = 0
	n.in_use = false
	n.queue = 0
	n.freq = 0
	n.next = st.free_head
	st.free_head = idx
	st.count--
	st.cur_weight -= w
}

fn (mut st CacheState[K, V]) evict_s3fifo_one_locked(eff u64) bool {
	for st.count > 0 {
		prefer_small := (st.small_count >= st.small_max_entries
			|| st.small_weight > st.small_max_weight) && st.small_tail != -1
		if prefer_small || (st.main_tail == -1 && st.small_tail != -1) {
			idx := st.small_tail
			mut n := st.node_ptr(idx)
			if n.has_expiry && n.expiry_ns <= eff {
				st.remove_node(idx)
				st.expirations++
				return true
			}
			if n.freq > 0 {
				st.unlink_s3fifo_node(idx)
				n.freq = 0
				st.push_s3fifo_head(idx, s3_queue_main)
				continue
			}
			h := n.hash
			st.remove_node(idx)
			st.ghost.push(h)
			st.evictions++
			return true
		} else if st.main_tail != -1 {
			idx := st.main_tail
			mut n := st.node_ptr(idx)
			if n.has_expiry && n.expiry_ns <= eff {
				st.remove_node(idx)
				st.expirations++
				return true
			}
			if n.freq > 0 {
				st.unlink_s3fifo_node(idx)
				n.freq--
				st.push_s3fifo_head(idx, s3_queue_main)
				continue
			}
			st.remove_node(idx)
			st.evictions++
			return true
		} else {
			return false
		}
	}
	return false
}

fn (mut st CacheState[K, V]) advance_clock_locked() u64 {
	sample := st.clock.now_ns()
	eff := if sample > st.last_now_ns { sample } else { st.last_now_ns }
	st.last_now_ns = eff
	return eff
}

fn (mut st CacheState[K, V]) sweep_list_locked(start int, now_ns u64, mut new_min &u64, mut has_min &bool) int {
	mut removed := 0
	mut cur := start
	for cur != -1 {
		n := st.node_ptr(cur)
		nxt := n.next
		if n.has_expiry {
			if n.expiry_ns <= now_ns {
				st.remove_node(cur)
				st.expirations++
				removed++
			} else if !(*has_min) || n.expiry_ns < *new_min {
				*new_min = n.expiry_ns
				*has_min = true
			}
		}
		cur = nxt
	}
	return removed
}

fn (mut st CacheState[K, V]) sweep_expired_locked(now_ns u64) int {
	if st.expiry_count == 0 || now_ns < st.min_expiry_ns {
		return 0
	}
	mut new_min := u64(0)
	mut has_min := false
	mut removed := 0
	if st.admission == .s3fifo {
		removed += st.sweep_list_locked(st.small_head, now_ns, mut &new_min, mut &has_min)
		removed += st.sweep_list_locked(st.main_head, now_ns, mut &new_min, mut &has_min)
	} else {
		removed += st.sweep_list_locked(st.head, now_ns, mut &new_min, mut &has_min)
	}
	st.min_expiry_ns = if has_min { new_min } else { u64(0) }
	return removed
}

// get looks up key under monotonic TTL check, lazily removing expired entries or updating policy recency/frequency.
pub fn (mut c Cache[K, V]) get(key K) ?V {
	if c.state == unsafe { nil } {
		return none
	}
	mut st := c.state
	st.mtx.lock()
	eff := st.advance_clock_locked()
	h := st.hash_fn(st.builder, key)
	idx := st.find_node_idx(h, key)
	if idx < 0 {
		st.misses++
		st.mtx.unlock()
		return none
	}
	mut n := st.node_ptr(idx)
	if n.has_expiry && n.expiry_ns <= eff {
		st.remove_node(idx)
		st.expirations++
		st.misses++
		st.mtx.unlock()
		return none
	}
	if st.admission == .s3fifo {
		if n.freq < 3 {
			n.freq++
		}
	} else {
		if st.admission == .tiny_lfu {
			st.policy.record_access(h) or { errors.destroy_error(err) }
		}
		st.move_to_front(idx)
	}
	st.hits++
	val := n.value
	st.mtx.unlock()
	return val
}

// peek returns the live unexpired value for key without promoting recency, incrementing S3-FIFO frequency, or changing stats.
pub fn (mut c Cache[K, V]) peek(key K) ?V {
	if c.state == unsafe { nil } {
		return none
	}
	mut st := c.state
	st.mtx.lock()
	eff := st.advance_clock_locked()
	h := st.hash_fn(st.builder, key)
	idx := st.find_node_idx(h, key)
	if idx < 0 {
		st.mtx.unlock()
		return none
	}
	n := st.node_ptr(idx)
	if n.has_expiry && n.expiry_ns <= eff {
		st.mtx.unlock()
		return none
	}
	val := n.value
	st.mtx.unlock()
	return val
}

// set inserts or updates key with value, weight, and expiry.
// Returns true if admitted/updated, false if rejected by TinyLFU admission policy.
// Validates uninitialized state, weight, and expiry atomically before any mutation.
pub fn (mut c Cache[K, V]) set(key K, value V, weight u64, expiry ExpirySpec) !bool {
	if c.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized cache')
	}
	if expiry.mode == .unset {
		return errors.new_literal(err_invalid_expiry, .invalid_input, 'expiry mode must not be unset')
	}
	if expiry.mode == .ttl && expiry.ttl_ns == 0 {
		return errors.new_literal(err_invalid_expiry, .invalid_input, 'ttl_ns must be positive')
	}
	mut st := c.state
	st.mtx.lock()
	if weight == 0 || weight > st.max_weight {
		st.mtx.unlock()
		return errors.new_literal(err_invalid_weight, .invalid_input, 'entry weight must be in [1, max_weight]')
	}
	sample := st.clock.now_ns()
	eff := if sample > st.last_now_ns { sample } else { st.last_now_ns }
	mut has_exp := false
	mut exp_ns := u64(0)
	if expiry.mode == .ttl {
		if eff > max_u64 - expiry.ttl_ns {
			st.mtx.unlock()
			return errors.new_literal(err_invalid_expiry, .invalid_input, 'ttl deadline overflow')
		}
		has_exp = true
		exp_ns = eff + expiry.ttl_ns
	}
	st.last_now_ns = eff
	h := st.hash_fn(st.builder, key)
	if st.admission == .tiny_lfu {
		st.policy.record_access(h) or { errors.destroy_error(err) }
	}
	existing_idx := st.find_node_idx(h, key)
	if existing_idx >= 0 {
		en := st.node_ptr(existing_idx)
		if !(en.has_expiry && en.expiry_ns <= eff) {
			if st.admission == .s3fifo {
				mut mn := st.node_ptr(existing_idx)
				old_q := mn.queue
				if mn.has_expiry {
					st.expiry_count--
					if st.expiry_count == 0 {
						st.min_expiry_ns = 0
					}
				}
				st.unlink_s3fifo_node(existing_idx)
				st.cur_weight -= mn.weight
				st.count--
				if st.cur_weight > st.max_weight - weight {
					st.sweep_expired_locked(eff)
					for st.cur_weight > st.max_weight - weight && st.count > 0 {
						if !st.evict_s3fifo_one_locked(eff) {
							break
						}
					}
				}
				mn.value = value
				mn.weight = weight
				mn.has_expiry = has_exp
				mn.expiry_ns = exp_ns
				if mn.freq < 3 {
					mn.freq++
				}
				st.record_expiry_added(has_exp, exp_ns)
				dest_q := if old_q == s3_queue_main || weight > st.small_max_weight {
					s3_queue_main
				} else {
					s3_queue_small
				}
				st.push_s3fifo_head(existing_idx, dest_q)
				st.count++
				st.cur_weight += weight
				st.updates++
				st.mtx.unlock()
				return true
			}
			st.move_to_front(existing_idx)
			mut mn := st.node_ptr(existing_idx)
			if mn.has_expiry {
				st.expiry_count--
				if st.expiry_count == 0 {
					st.min_expiry_ns = 0
				}
				mn.has_expiry = false
				mn.expiry_ns = 0
			}
			st.cur_weight -= mn.weight
			if st.cur_weight > st.max_weight - weight {
				st.sweep_expired_locked(eff)
				for st.cur_weight > st.max_weight - weight && st.tail != -1 {
					victim := st.tail
					st.remove_node(victim)
					st.evictions++
				}
			}
			mn.value = value
			mn.weight = weight
			mn.has_expiry = has_exp
			mn.expiry_ns = exp_ns
			st.record_expiry_added(has_exp, exp_ns)
			st.cur_weight += weight
			st.updates++
			st.mtx.unlock()
			return true
		}
	}
	if st.admission == .tiny_lfu {
		mut live_entries := 0
		mut live_weight := u64(0)
		mut has_live_victim := false
		mut victim_hash := u64(0)
		if st.expiry_count == 0 || eff < st.min_expiry_ns {
			live_entries = st.count
			live_weight = st.cur_weight
			if st.tail != -1 {
				has_live_victim = true
				victim_hash = st.node_ptr(st.tail).hash
			}
		} else {
			mut cur := st.tail
			for cur != -1 {
				cn := st.node_ptr(cur)
				if !(cn.has_expiry && cn.expiry_ns <= eff) {
					live_entries++
					live_weight += cn.weight
					if !has_live_victim {
						has_live_victim = true
						victim_hash = cn.hash
					}
				}
				cur = cn.prev
			}
		}
		if (live_entries >= st.max_entries || live_weight > st.max_weight - weight)
			&& has_live_victim {
			if !st.policy.admit(h, victim_hash) {
				st.rejected_by_policy++
				st.mtx.unlock()
				return false
			}
		}
	}
	if existing_idx >= 0 {
		st.remove_node(existing_idx)
		st.expirations++
	}
	// Consume incoming Ghost membership BEFORE capacity eviction so a Small-queue
	// eviction cannot overwrite the incoming key's Ghost record on tight ghost caps.
	mut in_ghost := false
	if st.admission == .s3fifo {
		in_ghost = st.ghost.consume(h)
	}
	if st.count >= st.max_entries || st.cur_weight > st.max_weight - weight {
		st.sweep_expired_locked(eff)
	}
	if st.count >= st.max_entries || st.cur_weight > st.max_weight - weight {
		if st.admission == .s3fifo {
			for (st.count >= st.max_entries || st.cur_weight > st.max_weight - weight)
				&& st.count > 0 {
				if !st.evict_s3fifo_one_locked(eff) {
					break
				}
			}
		} else {
			for (st.count >= st.max_entries || st.cur_weight > st.max_weight - weight)
				&& st.tail != -1 {
				victim := st.tail
				st.remove_node(victim)
				st.evictions++
			}
		}
	}
	new_idx := st.free_head
	mut nn := st.node_ptr(new_idx)
	st.free_head = nn.next
	nn.key = key
	nn.value = value
	nn.weight = weight
	nn.hash = h
	nn.prev = -1
	nn.next = -1
	nn.has_expiry = has_exp
	nn.expiry_ns = exp_ns
	nn.in_use = true
	nn.freq = 0
	if st.admission == .s3fifo {
		dest_q := if in_ghost || weight > st.small_max_weight {
			s3_queue_main
		} else {
			s3_queue_small
		}
		st.push_s3fifo_head(new_idx, dest_q)
	} else {
		nn.queue = 0
		st.push_front(new_idx)
	}
	st.insert_bucket(h, new_idx)
	st.record_expiry_added(has_exp, exp_ns)
	st.count++
	st.cur_weight += weight
	st.inserts++
	st.admitted++
	st.mtx.unlock()
	return true
}

// remove deletes key if present and returns its stored value.
pub fn (mut c Cache[K, V]) remove(key K) ?V {
	if c.state == unsafe { nil } {
		return none
	}
	mut st := c.state
	st.mtx.lock()
	h := st.hash_fn(st.builder, key)
	idx := st.find_node_idx(h, key)
	if idx < 0 {
		st.mtx.unlock()
		return none
	}
	val := st.node_ptr(idx).value
	st.remove_node(idx)
	st.mtx.unlock()
	return val
}

// expire sweeps entries with expiry_ns <= now_ns.
// Rejects now_ns < last_now_ns with err_clock_regression leaving state and stats unchanged.
pub fn (mut c Cache[K, V]) expire(now_ns u64) !int {
	if c.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized cache')
	}
	mut st := c.state
	st.mtx.lock()
	if now_ns < st.last_now_ns {
		st.mtx.unlock()
		return errors.new_literal(err_clock_regression, .invalid_input, 'monotonic clock regression')
	}
	st.last_now_ns = now_ns
	removed := st.sweep_expired_locked(now_ns)
	st.mtx.unlock()
	return removed
}

// expire_now sweeps expired entries using max(clock.now_ns(), last_now_ns).
pub fn (mut c Cache[K, V]) expire_now() int {
	if c.state == unsafe { nil } {
		return 0
	}
	mut st := c.state
	st.mtx.lock()
	eff := st.advance_clock_locked()
	removed := st.sweep_expired_locked(eff)
	st.mtx.unlock()
	return removed
}

// stats returns a consistent snapshot of cache counters and current occupancy.
pub fn (mut c Cache[K, V]) stats() CacheStats {
	if c.state == unsafe { nil } {
		return CacheStats{}
	}
	mut st := c.state
	st.mtx.lock()
	snap := CacheStats{
		hits:               st.hits
		misses:             st.misses
		inserts:            st.inserts
		updates:            st.updates
		evictions:          st.evictions
		expirations:        st.expirations
		admitted:           st.admitted
		rejected_by_policy: st.rejected_by_policy
		current_entries:    st.count
		current_weight:     st.cur_weight
	}
	st.mtx.unlock()
	return snap
}

// len returns the current number of entries in c.
pub fn (mut c Cache[K, V]) len() int {
	if c.state == unsafe { nil } {
		return 0
	}
	mut st := c.state
	st.mtx.lock()
	n := st.count
	st.mtx.unlock()
	return n
}

// weight returns the current total weight of entries in c.
pub fn (mut c Cache[K, V]) weight() u64 {
	if c.state == unsafe { nil } {
		return 0
	}
	mut st := c.state
	st.mtx.lock()
	w := st.cur_weight
	st.mtx.unlock()
	return w
}

// clear removes all entries while retaining capacity.
pub fn (mut c Cache[K, V]) clear() {
	if c.state == unsafe { nil } {
		return
	}
	mut st := c.state
	st.mtx.lock()
	for i in 0 .. st.max_entries {
		next_free := if i + 1 < st.max_entries { i + 1 } else { -1 }
		mut n := st.node_ptr(i)
		n.key = K{}
		n.value = V{}
		n.weight = 0
		n.hash = 0
		n.prev = -1
		n.next = next_free
		n.has_expiry = false
		n.expiry_ns = 0
		n.in_use = false
		n.queue = 0
		n.freq = 0
	}
	for i in 0 .. st.table_cap {
		mut b := st.bucket_ptr(i)
		b.hash = 0
		b.node_idx = -1
	}
	st.count = 0
	st.cur_weight = 0
	st.head = -1
	st.tail = -1
	st.small_head = -1
	st.small_tail = -1
	st.small_count = 0
	st.small_weight = 0
	st.main_head = -1
	st.main_tail = -1
	st.main_count = 0
	st.main_weight = 0
	st.free_head = 0
	st.expiry_count = 0
	st.min_expiry_ns = 0
	if st.admission == .s3fifo {
		st.ghost.clear()
	}
	st.mtx.unlock()
}

// destroy decrements the handle reference count idempotently, freeing shared state at 0.
pub fn (mut c Cache[K, V]) destroy() {
	if c.state == unsafe { nil } {
		return
	}
	mut st := c.state
	c.state = unsafe { nil }
	st.mtx.lock()
	if st.ref_count > 0 {
		st.ref_count--
	}
	should_free := st.ref_count == 0
	st.mtx.unlock()
	if should_free {
		st.nodes.destroy()
		st.buckets.destroy()
		st.policy.destroy()
		st.ghost.destroy()
		st.mtx.destroy()
		unsafe {
			free(st.mtx)
			free(st)
		}
	}
}
