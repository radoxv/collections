// Module probability provides seeded probabilistic data structures with explicit
// statistical parameters and compatibility-checked merges: `Bloom`, `CountMin`,
// `Hll` (HyperLogLog), and `CuckooFilter`.
// Runtime dependencies: `collections.bitset`, `collections.hash`, `memory`,
// `base.errors`, `math`, `math.bits`.
module probability

import collections.bitset
import collections.hash
import memory
import base.errors
import math
import math.bits

// Local stable error codes for collections.probability (20800..20899).
pub const err_invalid_config = 20801
pub const err_uninitialized = 20802
pub const err_incompatible_params = 20803
pub const err_overflow = 20804
pub const err_build_failed = 20805
pub const err_duplicate_key = 20806

fn translate_overflow_err(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_overflow, .invalid_input, 'size arithmetic overflow')
}

fn translate_bitset_err(err IError) IError {
	code := errors.code_of(err)
	errors.destroy_error(err)
	if code == bitset.err_overflow {
		return errors.new_literal(err_overflow, .invalid_input, 'bloom bitset overflow')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'bloom bitset allocation failed')
}

fn translate_uninit_err(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bloom filter')
}

fn translate_merge_err(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_incompatible_params, .invalid_input, 'bloom merge failed')
}

fn alloc_zeroed[T](count int) !&T {
	if count <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'allocation count must be positive')
	}
	bytes := memory.checked_mul_u64(u64(count), u64(sizeof(T))) or {
		return translate_overflow_err(err)
	}
	if bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'size arithmetic overflow')
	}
	ptr := unsafe { &T(vcalloc(int(bytes))) }
	if ptr == unsafe { nil } {
		return errors.new_literal(err_overflow, .invalid_input, 'allocation failed')
	}
	return ptr
}

fn sat_add_u64(a u64, b u64) u64 {
	if a > max_u64 - b {
		return max_u64
	}
	return a + b
}

// ============================================================================
// Bloom Filter
// ============================================================================

pub struct BloomConfig {
pub:
	bit_count  int
	hash_count int
	seed       hash.HashSeed
}

pub struct Bloom {
mut:
	bits        bitset.BitSet
	bit_cnt     int
	hash_cnt    int
	seed        hash.HashSeed
	b1          hash.HashBuilder
	b2          hash.HashBuilder
	initialized bool
}

// new_bloom constructs a double-hashing Bloom filter backed by bitset.BitSet.
pub fn new_bloom(cfg BloomConfig) !Bloom {
	if cfg.bit_count < 1 || cfg.hash_count < 1 || cfg.hash_count > 32 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid bloom configuration')
	}
	bs := bitset.new_bit_set(cfg.bit_count) or { return translate_bitset_err(err) }
	b1 := hash.new_hash_builder(cfg.seed)
	b2 := hash.new_hash_builder(hash.HashSeed{
		k0: cfg.seed.k0 ^ u64(0x9e3779b97f4a7c15)
		k1: cfg.seed.k1 ^ u64(0xbf58476d1ce4e5b9)
	})
	return Bloom{
		bits:        bs
		bit_cnt:     cfg.bit_count
		hash_cnt:    cfg.hash_count
		seed:        cfg.seed
		b1:          b1
		b2:          b2
		initialized: true
	}
}

// is_valid reports whether b is initialized and not destroyed.
pub fn (b &Bloom) is_valid() bool {
	return b.initialized && b.bits.is_valid() && b.bit_cnt >= 1 && b.hash_cnt >= 1
		&& b.hash_cnt <= 32
}

// add inserts key into the Bloom filter.
pub fn (mut b Bloom) add(key []u8) ! {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bloom filter')
	}
	h1 := b.b1.hash_bytes(key)
	h2 := b.b2.hash_bytes(key) | u64(1)
	m := u64(b.bit_cnt)
	for i in 0 .. b.hash_cnt {
		idx := int((h1 + u64(i) * h2) % m)
		b.bits.set(idx) or { return translate_uninit_err(err) }
	}
}

// maybe_contains reports whether key may be in the Bloom filter (0 false negatives).
pub fn (b &Bloom) maybe_contains(key []u8) bool {
	if !b.is_valid() {
		return false
	}
	h1 := b.b1.hash_bytes(key)
	h2 := b.b2.hash_bytes(key) | u64(1)
	m := u64(b.bit_cnt)
	for i in 0 .. b.hash_cnt {
		idx := int((h1 + u64(i) * h2) % m)
		if bit := b.bits.test(idx) {
			if !bit {
				return false
			}
		} else {
			errors.destroy_error(err)
			return false
		}
	}
	return true
}

// merge computes the bitwise OR of b and other in place.
pub fn (mut b Bloom) merge(other &Bloom) ! {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bloom filter')
	}
	if b.bit_cnt != other.bit_cnt || b.hash_cnt != other.hash_cnt || b.seed.k0 != other.seed.k0
		|| b.seed.k1 != other.seed.k1 {
		return errors.new_literal(err_incompatible_params, .invalid_input, 'incompatible bloom filter parameters')
	}
	merged := b.bits.union_with(&other.bits) or { return translate_merge_err(err) }
	b.bits.destroy()
	b.bits = merged
}

// bit_count returns the configured bit universe size (0 if uninitialized).
pub fn (b &Bloom) bit_count() int {
	return if b.is_valid() { b.bit_cnt } else { 0 }
}

// hash_count returns the configured number of hash probes per key (0 if uninitialized).
pub fn (b &Bloom) hash_count() int {
	return if b.is_valid() { b.hash_cnt } else { 0 }
}

// set_bits returns the number of 1 bits currently set in the filter.
pub fn (b &Bloom) set_bits() int {
	return if b.is_valid() { b.bits.count() } else { 0 }
}

// fill_ratio returns the fraction of bits currently set in [0.0, 1.0].
pub fn (b &Bloom) fill_ratio() f64 {
	if !b.is_valid() {
		return 0.0
	}
	return f64(b.bits.count()) / f64(b.bit_cnt)
}

// clear resets all bits to 0 without freeing backing storage.
pub fn (mut b Bloom) clear() {
	if b.is_valid() {
		b.bits.clear()
	}
}

// destroy frees backing storage idempotently.
pub fn (mut b Bloom) destroy() {
	b.bits.destroy()
	b.bit_cnt = 0
	b.hash_cnt = 0
	b.initialized = false
}

// ============================================================================
// Count-Min Sketch
// ============================================================================

pub struct CountMinConfig {
pub:
	width int
	depth int
	seed  hash.HashSeed
}

pub struct CountMin {
mut:
	counters    &u64 = unsafe { nil }
	w           int
	d           int
	total       u64
	seed        hash.HashSeed
	initialized bool
}

fn count_min_row_builder(seed hash.HashSeed, row int) hash.HashBuilder {
	r := u64(row) + u64(1)
	mix1 := r * u64(0x9e3779b97f4a7c15)
	mix2 := r * u64(0xbf58476d1ce4e5b9)
	return hash.new_hash_builder(hash.HashSeed{
		k0: seed.k0 ^ mix1
		k1: seed.k1 ^ mix2
	})
}

// new_count_min constructs a Count-Min frequency sketch with saturating u64 counters.
pub fn new_count_min(cfg CountMinConfig) !CountMin {
	if cfg.width < 1 || cfg.depth < 1 || cfg.depth > 32 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid count-min configuration')
	}
	total_cells_u64 := memory.checked_mul_u64(u64(cfg.depth), u64(cfg.width)) or {
		return translate_overflow_err(err)
	}
	if total_cells_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'count-min size overflow')
	}
	counters := alloc_zeroed[u64](int(total_cells_u64))!
	return CountMin{
		counters:    counters
		w:           cfg.width
		d:           cfg.depth
		total:       0
		seed:        cfg.seed
		initialized: true
	}
}

// is_valid reports whether cm is initialized and not destroyed.
pub fn (cm &CountMin) is_valid() bool {
	return cm.initialized && cm.counters != unsafe { nil } && cm.w >= 1 && cm.d >= 1
		&& cm.d <= 32
}

// add increments key's counters by count using saturating u64 arithmetic.
pub fn (mut cm CountMin) add(key []u8, count u64) ! {
	if !cm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized count-min sketch')
	}
	w := u64(cm.w)
	for r in 0 .. cm.d {
		hb := count_min_row_builder(cm.seed, r)
		col := int(hb.hash_bytes(key) % w)
		idx := r * cm.w + col
		unsafe {
			cm.counters[idx] = sat_add_u64(cm.counters[idx], count)
		}
	}
	cm.total = sat_add_u64(cm.total, count)
}

// estimate returns the minimum counter across all depth rows for key.
pub fn (cm &CountMin) estimate(key []u8) u64 {
	if !cm.is_valid() {
		return 0
	}
	w := u64(cm.w)
	mut min_val := max_u64
	for r in 0 .. cm.d {
		hb := count_min_row_builder(cm.seed, r)
		col := int(hb.hash_bytes(key) % w)
		idx := r * cm.w + col
		val := unsafe { cm.counters[idx] }
		if val < min_val {
			min_val = val
		}
	}
	return min_val
}

// merge performs a saturating element-wise sum of cm and other in place.
pub fn (mut cm CountMin) merge(other &CountMin) ! {
	if !cm.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized count-min sketch')
	}
	if cm.w != other.w || cm.d != other.d || cm.seed.k0 != other.seed.k0
		|| cm.seed.k1 != other.seed.k1 {
		return errors.new_literal(err_incompatible_params, .invalid_input, 'incompatible count-min parameters')
	}
	total_cells := cm.d * cm.w
	for i in 0 .. total_cells {
		unsafe {
			cm.counters[i] = sat_add_u64(cm.counters[i], other.counters[i])
		}
	}
	cm.total = sat_add_u64(cm.total, other.total)
}

// width returns the number of buckets per row (0 if uninitialized).
pub fn (cm &CountMin) width() int {
	return if cm.is_valid() { cm.w } else { 0 }
}

// depth returns the number of independent hash rows (0 if uninitialized).
pub fn (cm &CountMin) depth() int {
	return if cm.is_valid() { cm.d } else { 0 }
}

// total_count returns the saturating total weight added to the sketch.
pub fn (cm &CountMin) total_count() u64 {
	return if cm.is_valid() { cm.total } else { 0 }
}

// clear resets all counters and total_count to 0 without freeing backing storage.
pub fn (mut cm CountMin) clear() {
	if !cm.is_valid() {
		return
	}
	total_cells := cm.d * cm.w
	for i in 0 .. total_cells {
		unsafe {
			cm.counters[i] = 0
		}
	}
	cm.total = 0
}

// destroy frees backing storage idempotently.
pub fn (mut cm CountMin) destroy() {
	if cm.counters != unsafe { nil } {
		unsafe { free(cm.counters) }
		cm.counters = unsafe { nil }
	}
	cm.w = 0
	cm.d = 0
	cm.total = 0
	cm.initialized = false
}

// ============================================================================
// HyperLogLog
// ============================================================================

pub struct HllConfig {
pub:
	precision u8
	seed      hash.HashSeed
}

pub struct Hll {
mut:
	regs        &u8 = unsafe { nil }
	m           int
	p           u8
	seed        hash.HashSeed
	hb          hash.HashBuilder
	initialized bool
}

// new_hll constructs a HyperLogLog cardinality estimator with 2^precision registers.
pub fn new_hll(cfg HllConfig) !Hll {
	if cfg.precision < 4 || cfg.precision > 16 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'hll precision must be in [4, 16]')
	}
	m := 1 << int(cfg.precision)
	regs := alloc_zeroed[u8](m)!
	return Hll{
		regs:        regs
		m:           m
		p:           cfg.precision
		seed:        cfg.seed
		hb:          hash.new_hash_builder(cfg.seed)
		initialized: true
	}
}

// is_valid reports whether h is initialized and not destroyed.
pub fn (h &Hll) is_valid() bool {
	return h.initialized && h.regs != unsafe { nil } && h.p >= 4 && h.p <= 16
		&& h.m == (1 << int(h.p))
}

// add hashes key and updates the corresponding HyperLogLog register.
pub fn (mut h Hll) add(key []u8) ! {
	if !h.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hll')
	}
	hv := h.hb.hash_bytes(key)
	p := int(h.p)
	idx := int(hv >> u64(64 - p))
	rem := hv << u64(p)
	mut lz := bits.leading_zeros_64(rem)
	max_lz := 64 - p
	if lz > max_lz {
		lz = max_lz
	}
	rho := u8(lz + 1)
	unsafe {
		if rho > h.regs[idx] {
			h.regs[idx] = rho
		}
	}
}

// estimate returns the estimated distinct cardinality (exact 0.0 when empty).
pub fn (h &Hll) estimate() f64 {
	if !h.is_valid() {
		return 0.0
	}
	m := h.m
	mut sum := 0.0
	mut zeros := 0
	for i in 0 .. m {
		reg := unsafe { h.regs[i] }
		if reg == 0 {
			zeros++
		}
		sum += 1.0 / f64(u64(1) << u64(reg))
	}
	if zeros == m {
		return 0.0
	}
	alpha_m := match m {
		16 { 0.673 }
		32 { 0.697 }
		64 { 0.709 }
		else { 0.7213 / (1.0 + 1.079 / f64(m)) }
	}
	raw := alpha_m * f64(m) * f64(m) / sum
	if raw <= 2.5 * f64(m) && zeros > 0 {
		return f64(m) * math.log(f64(m) / f64(zeros))
	}
	return raw
}

// merge takes the register-wise maximum of h and other in place.
pub fn (mut h Hll) merge(other &Hll) ! {
	if !h.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hll')
	}
	if h.p != other.p || h.seed.k0 != other.seed.k0 || h.seed.k1 != other.seed.k1 {
		return errors.new_literal(err_incompatible_params, .invalid_input, 'incompatible hll parameters')
	}
	for i in 0 .. h.m {
		unsafe {
			if other.regs[i] > h.regs[i] {
				h.regs[i] = other.regs[i]
			}
		}
	}
}

// precision returns the configured precision parameter p (0 if uninitialized).
pub fn (h &Hll) precision() u8 {
	return if h.is_valid() { h.p } else { 0 }
}

// register_count returns the number of registers 2^precision (0 if uninitialized).
pub fn (h &Hll) register_count() int {
	return if h.is_valid() { h.m } else { 0 }
}

// clear resets all registers to 0 without freeing backing storage.
pub fn (mut h Hll) clear() {
	if !h.is_valid() {
		return
	}
	for i in 0 .. h.m {
		unsafe {
			h.regs[i] = 0
		}
	}
}

// destroy frees backing storage idempotently.
pub fn (mut h Hll) destroy() {
	if h.regs != unsafe { nil } {
		unsafe { free(h.regs) }
		h.regs = unsafe { nil }
	}
	h.m = 0
	h.p = 0
	h.initialized = false
}

// ============================================================================
// Cuckoo Filter
// ============================================================================

pub struct CuckooConfig {
pub:
	bucket_count     int
	bucket_size      int
	fingerprint_bits int
	max_kicks        int
	seed             hash.HashSeed
}

struct CuckooUndo {
mut:
	bucket  int
	slot    int
	prev_fp u16
}

pub struct CuckooFilter {
mut:
	buckets     &u16        = unsafe { nil }
	undo_buf    &CuckooUndo = unsafe { nil }
	b_cnt       int
	b_size      int
	fp_bits     int
	fp_mask     u64
	max_kicks   int
	count       int
	seed        hash.HashSeed
	b_bucket    hash.HashBuilder
	b_fp        hash.HashBuilder
	initialized bool
}

// new_cuckoo_filter constructs a fingerprint relocation filter with exact reverse-log rollback.
pub fn new_cuckoo_filter(cfg CuckooConfig) !CuckooFilter {
	if cfg.bucket_count < 2 || !memory.is_power_of_two(u64(cfg.bucket_count)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cuckoo bucket_count must be power of two >= 2')
	}
	if cfg.bucket_size != 2 && cfg.bucket_size != 4 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cuckoo bucket_size must be 2 or 4')
	}
	if cfg.fingerprint_bits != 8 && cfg.fingerprint_bits != 12 && cfg.fingerprint_bits != 16 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cuckoo fingerprint_bits must be 8, 12, or 16')
	}
	if cfg.max_kicks < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cuckoo max_kicks must be >= 1')
	}
	total_slots_u64 := memory.checked_mul_u64(u64(cfg.bucket_count), u64(cfg.bucket_size)) or {
		return translate_overflow_err(err)
	}
	if total_slots_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'cuckoo slot count overflow')
	}
	buckets := alloc_zeroed[u16](int(total_slots_u64))!
	undo_buf := alloc_zeroed[CuckooUndo](cfg.max_kicks) or {
		unsafe { free(buckets) }
		return err
	}
	b_bucket := hash.new_hash_builder(cfg.seed)
	b_fp := hash.new_hash_builder(hash.HashSeed{
		k0: cfg.seed.k0 ^ u64(0x9e3779b97f4a7c15)
		k1: cfg.seed.k1 ^ u64(0xbf58476d1ce4e5b9)
	})
	return CuckooFilter{
		buckets:     buckets
		undo_buf:    undo_buf
		b_cnt:       cfg.bucket_count
		b_size:      cfg.bucket_size
		fp_bits:     cfg.fingerprint_bits
		fp_mask:     (u64(1) << u64(cfg.fingerprint_bits)) - 1
		max_kicks:   cfg.max_kicks
		count:       0
		seed:        cfg.seed
		b_bucket:    b_bucket
		b_fp:        b_fp
		initialized: true
	}
}

// is_valid reports whether cf is initialized and not destroyed.
pub fn (cf &CuckooFilter) is_valid() bool {
	return cf.initialized && cf.buckets != unsafe { nil } && cf.undo_buf != unsafe { nil }
		&& cf.b_cnt >= 2 && (cf.b_size == 2 || cf.b_size == 4) && cf.max_kicks >= 1
}

fn (cf &CuckooFilter) fingerprint(key []u8) u16 {
	mut fp := u16(cf.b_fp.hash_bytes(key) & cf.fp_mask)
	if fp == 0 {
		fp = 1
	}
	return fp
}

fn (cf &CuckooFilter) bucket_pair(key []u8, fp u16) (int, int) {
	mask := u64(cf.b_cnt - 1)
	i1 := int(cf.b_bucket.hash_bytes(key) & mask)
	fp_h := cf.b_fp.hash_u64(u64(fp))
	i2 := int((u64(i1) ^ fp_h) & mask)
	return i1, i2
}

fn (cf &CuckooFilter) alt_bucket(bucket int, fp u16) int {
	mask := u64(cf.b_cnt - 1)
	fp_h := cf.b_fp.hash_u64(u64(fp))
	return int((u64(bucket) ^ fp_h) & mask)
}

// try_insert inserts key into cf, returning false with exact reverse-log rollback on saturation.
pub fn (mut cf CuckooFilter) try_insert(key []u8) !bool {
	if !cf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized cuckoo filter')
	}
	fp := cf.fingerprint(key)
	i1, i2 := cf.bucket_pair(key, fp)
	base1 := i1 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base1 + s] } == 0 {
			unsafe {
				cf.buckets[base1 + s] = fp
			}
			cf.count++
			return true
		}
	}
	base2 := i2 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base2 + s] } == 0 {
			unsafe {
				cf.buckets[base2 + s] = fp
			}
			cf.count++
			return true
		}
	}
	mut cur_bucket := if (int(fp) & 1) == 0 { i1 } else { i2 }
	mut cur_fp := fp
	for kick in 0 .. cf.max_kicks {
		chosen_slot := (kick + int(cur_fp)) % cf.b_size
		idx := cur_bucket * cf.b_size + chosen_slot
		evicted_fp := unsafe { cf.buckets[idx] }
		unsafe {
			cf.undo_buf[kick] = CuckooUndo{
				bucket:  cur_bucket
				slot:    chosen_slot
				prev_fp: evicted_fp
			}
			cf.buckets[idx] = cur_fp
		}
		cur_fp = evicted_fp
		cur_bucket = cf.alt_bucket(cur_bucket, cur_fp)
		base_c := cur_bucket * cf.b_size
		for s in 0 .. cf.b_size {
			if unsafe { cf.buckets[base_c + s] } == 0 {
				unsafe {
					cf.buckets[base_c + s] = cur_fp
				}
				cf.count++
				return true
			}
		}
	}
	for k := cf.max_kicks - 1; k >= 0; k-- {
		u := unsafe { cf.undo_buf[k] }
		unsafe {
			cf.buckets[u.bucket * cf.b_size + u.slot] = u.prev_fp
		}
	}
	return false
}

// maybe_contains reports whether key's fingerprint is present in either candidate bucket.
pub fn (cf &CuckooFilter) maybe_contains(key []u8) bool {
	if !cf.is_valid() {
		return false
	}
	fp := cf.fingerprint(key)
	i1, i2 := cf.bucket_pair(key, fp)
	base1 := i1 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base1 + s] } == fp {
			return true
		}
	}
	base2 := i2 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base2 + s] } == fp {
			return true
		}
	}
	return false
}

// remove deletes one matching fingerprint for key from either candidate bucket.
pub fn (mut cf CuckooFilter) remove(key []u8) bool {
	if !cf.is_valid() {
		return false
	}
	fp := cf.fingerprint(key)
	i1, i2 := cf.bucket_pair(key, fp)
	base1 := i1 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base1 + s] } == fp {
			unsafe {
				cf.buckets[base1 + s] = 0
			}
			cf.count--
			return true
		}
	}
	base2 := i2 * cf.b_size
	for s in 0 .. cf.b_size {
		if unsafe { cf.buckets[base2 + s] } == fp {
			unsafe {
				cf.buckets[base2 + s] = 0
			}
			cf.count--
			return true
		}
	}
	return false
}

// len returns the number of stored fingerprints.
pub fn (cf &CuckooFilter) len() int {
	return if cf.is_valid() { cf.count } else { 0 }
}

// cap returns the total slot capacity (bucket_count * bucket_size).
pub fn (cf &CuckooFilter) cap() int {
	return if cf.is_valid() { cf.b_cnt * cf.b_size } else { 0 }
}

// bucket_count returns the number of buckets (0 if uninitialized).
pub fn (cf &CuckooFilter) bucket_count() int {
	return if cf.is_valid() { cf.b_cnt } else { 0 }
}

// slot_fingerprint returns the raw fingerprint stored at (bucket, slot) for diagnostics.
pub fn (cf &CuckooFilter) slot_fingerprint(bucket int, slot int) !u16 {
	if !cf.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized cuckoo filter')
	}
	if bucket < 0 || bucket >= cf.b_cnt || slot < 0 || slot >= cf.b_size {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cuckoo slot index out of bounds')
	}
	return unsafe { cf.buckets[bucket * cf.b_size + slot] }
}

// clear resets all bucket slots and len() to 0 without freeing backing storage.
pub fn (mut cf CuckooFilter) clear() {
	if !cf.is_valid() {
		return
	}
	total := cf.b_cnt * cf.b_size
	for i in 0 .. total {
		unsafe {
			cf.buckets[i] = 0
		}
	}
	cf.count = 0
}

// destroy frees backing storage idempotently.
pub fn (mut cf CuckooFilter) destroy() {
	if cf.buckets != unsafe { nil } {
		unsafe { free(cf.buckets) }
		cf.buckets = unsafe { nil }
	}
	if cf.undo_buf != unsafe { nil } {
		unsafe { free(cf.undo_buf) }
		cf.undo_buf = unsafe { nil }
	}
	cf.b_cnt = 0
	cf.b_size = 0
	cf.fp_bits = 0
	cf.fp_mask = 0
	cf.max_kicks = 0
	cf.count = 0
	cf.initialized = false
}

// ============================================================================
// Binary Fuse Static Filters (3-wise, 8-bit & 16-bit Fingerprints)
// ============================================================================

// DuplicatePolicy selects how duplicate input keys are handled when building
// a static Binary Fuse filter. Zero value .unset fails closed with err_invalid_config.
pub enum DuplicatePolicy {
	unset
	reject
	deduplicate
}

// BinaryFuseConfig configures deterministic static BinaryFuse8 / BinaryFuse16 builds.
pub struct BinaryFuseConfig {
pub:
	seed              hash.HashSeed
	max_build_retries int
	duplicate_policy  DuplicatePolicy
}

// BinaryFuse8 is an immutable static 3-wise Binary Fuse filter storing 8-bit
// fingerprints (~9 bits/key at scale, ~2^-8 false positive rate, 0 false negatives).
// Single owner; call destroy() idempotently under -gc none.
pub struct BinaryFuse8 {
mut:
	internal_seed        u64
	segment_length       u32
	segment_length_mask  u32
	segment_count        u32
	segment_count_length u32
	array_length         int
	count                int
	fingerprints         &u8 = unsafe { nil }
	initialized          bool
}

// BinaryFuse16 is an immutable static 3-wise Binary Fuse filter storing 16-bit
// fingerprints (~18 bits/key at scale, ~2^-16 false positive rate, 0 false negatives).
// Single owner; call destroy() idempotently under -gc none.
pub struct BinaryFuse16 {
mut:
	internal_seed        u64
	segment_length       u32
	segment_length_mask  u32
	segment_count        u32
	segment_count_length u32
	array_length         int
	count                int
	fingerprints         &u16 = unsafe { nil }
	initialized          bool
}

struct BinaryFuseLayout {
	segment_length       u32
	segment_length_mask  u32
	segment_count        u32
	segment_count_length u32
	array_length         int
}

const max_binary_fuse_array_len = 1 << 29
const binary_fuse_insertion_cutoff = 32

fn binary_fuse_murmur64(h_in u64) u64 {
	mut h := h_in
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	h *= u64(0xc4ceb9fe1a85ec53)
	h ^= h >> 33
	return h
}

fn binary_fuse_mix_split(key u64, seed u64) u64 {
	return binary_fuse_murmur64(key + seed)
}

fn binary_fuse_fingerprint(h u64) u64 {
	return h ^ (h >> 32)
}

fn binary_fuse_attempt_seed(seed hash.HashSeed, attempt int) u64 {
	builder := hash.new_hash_builder(seed)
	return builder.hash_u64(u64(attempt) ^ u64(0x9e3779b97f4a7c15))
}

fn binary_fuse_locations(h u64, seg_len u32, seg_mask u32, seg_cnt_len u32) (u32, u32, u32) {
	hi, _ := bits.mul_64(h, u64(seg_cnt_len))
	h0 := u32(hi)
	mut h1 := h0 + seg_len
	mut h2 := h1 + seg_len
	h1 ^= u32((h >> 18) & u64(seg_mask))
	h2 ^= u32(h & u64(seg_mask))
	return h0, h1, h2
}

fn binary_fuse_compute_layout(size int) !BinaryFuseLayout {
	if size <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'binary fuse size must be positive')
	}
	mut exp_val := 2
	if size > 1 {
		raw_exp := math.floor(math.log(f64(size)) / math.log(3.33) + 2.25)
		if math.is_nan(raw_exp) || math.is_inf(raw_exp, 0) {
			return errors.new_literal(err_overflow, .invalid_input, 'binary fuse segment length overflow')
		}
		if raw_exp >= 18.0 {
			exp_val = 18
		} else if raw_exp > 2.0 {
			exp_val = int(raw_exp)
		}
	}
	seg_len := u32(1) << u32(exp_val)
	seg_mask := seg_len - 1

	n_f := if size < 2 { 2.0 } else { f64(size) }
	ratio := math.log(1000000.0) / math.log(n_f)
	factor := 0.875 + 0.25 * (if ratio > 1.0 { ratio } else { 1.0 })
	cap_f := math.round(f64(size) * factor)
	if math.is_nan(cap_f) || math.is_inf(cap_f, 0) || cap_f < 0.0
		|| cap_f > f64(max_binary_fuse_array_len) {
		return errors.new_literal(err_overflow, .invalid_input, 'binary fuse capacity overflow')
	}
	cap_u64 := u64(cap_f)
	seg_len_u64 := u64(seg_len)
	mut total_segs := (cap_u64 + seg_len_u64 - 1) / seg_len_u64
	if total_segs < 3 {
		total_segs = 3
	}
	seg_cnt_u64 := total_segs - 2
	arr_len_u64 := memory.checked_mul_u64(total_segs, seg_len_u64) or {
		return translate_overflow_err(err)
	}
	seg_cnt_len_u64 := memory.checked_mul_u64(seg_cnt_u64, seg_len_u64) or {
		return translate_overflow_err(err)
	}
	if arr_len_u64 > u64(max_binary_fuse_array_len) || arr_len_u64 > u64(max_int)
		|| seg_cnt_u64 > u64(max_u32) || seg_cnt_len_u64 > u64(max_u32) {
		return errors.new_literal(err_overflow, .invalid_input, 'binary fuse array length overflow')
	}
	return BinaryFuseLayout{
		segment_length:       seg_len
		segment_length_mask:  seg_mask
		segment_count:        u32(seg_cnt_u64)
		segment_count_length: u32(seg_cnt_len_u64)
		array_length:         int(arr_len_u64)
	}
}

fn binary_fuse_sort_raw_u64(data &u64, scratch &u64, n int) {
	if n <= 1 {
		return
	}
	if n <= binary_fuse_insertion_cutoff {
		for i := 1; i < n; i++ {
			key := unsafe { data[i] }
			mut j := i - 1
			for j >= 0 && unsafe { data[j] } > key {
				unsafe {
					data[j + 1] = data[j]
				}
				j--
			}
			unsafe {
				data[j + 1] = key
			}
		}
		return
	}
	mut hist := [2048]int{}
	for i := 0; i < n; i++ {
		v := unsafe { data[i] }
		hist[int(v & u64(0xff))]++
		hist[256 + int((v >> 8) & u64(0xff))]++
		hist[512 + int((v >> 16) & u64(0xff))]++
		hist[768 + int((v >> 24) & u64(0xff))]++
		hist[1024 + int((v >> 32) & u64(0xff))]++
		hist[1280 + int((v >> 40) & u64(0xff))]++
		hist[1536 + int((v >> 48) & u64(0xff))]++
		hist[1792 + int((v >> 56) & u64(0xff))]++
	}
	first := unsafe { data[0] }
	mut passes_done := 0
	for p in 0 .. 8 {
		base := p * 256
		shift := u64(p * 8)
		first_digit := int((first >> shift) & u64(0xff))
		if hist[base + first_digit] == n {
			continue
		}
		mut sum := 0
		for b in 0 .. 256 {
			c := hist[base + b]
			hist[base + b] = sum
			sum += c
		}
		if (passes_done & 1) == 0 {
			for i := 0; i < n; i++ {
				v := unsafe { data[i] }
				d := base + int((v >> shift) & u64(0xff))
				pos := hist[d]
				unsafe {
					scratch[pos] = v
				}
				hist[d] = pos + 1
			}
		} else {
			for i := 0; i < n; i++ {
				v := unsafe { scratch[i] }
				d := base + int((v >> shift) & u64(0xff))
				pos := hist[d]
				unsafe {
					data[pos] = v
				}
				hist[d] = pos + 1
			}
		}
		passes_done++
	}
	if (passes_done & 1) == 1 {
		for i := 0; i < n; i++ {
			unsafe {
				data[i] = scratch[i]
			}
		}
	}
}

fn binary_fuse_prepare_keys(keys []u64, policy DuplicatePolicy) !(&u64, int) {
	n := keys.len
	sorted := alloc_zeroed[u64](n)!
	mut scratch := alloc_zeroed[u64](n) or {
		unsafe { free(sorted) }
		return err
	}
	defer {
		if scratch != unsafe { nil } {
			unsafe { free(scratch) }
		}
	}
	for i := 0; i < n; i++ {
		unsafe {
			sorted[i] = keys[i]
		}
	}
	binary_fuse_sort_raw_u64(sorted, scratch, n)
	unsafe { free(scratch) }
	scratch = unsafe { nil }

	if policy == .reject {
		for i := 1; i < n; i++ {
			if unsafe { sorted[i] == sorted[i - 1] } {
				unsafe { free(sorted) }
				return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in binary fuse input')
			}
		}
		return sorted, n
	}
	mut unique_len := 1
	for i := 1; i < n; i++ {
		v := unsafe { sorted[i] }
		if unsafe { v != sorted[unique_len - 1] } {
			unsafe {
				sorted[unique_len] = v
			}
			unique_len++
		}
	}
	return sorted, unique_len
}

fn binary_fuse_peel(unique_keys &u64, size int, layout BinaryFuseLayout, cfg BinaryFuseConfig, reverse_order &u64, reverse_h &u8) !u64 {
	arr_len := layout.array_length
	t2count := alloc_zeroed[u32](arr_len)!
	defer {
		unsafe { free(t2count) }
	}
	t2hash := alloc_zeroed[u64](arr_len)!
	defer {
		unsafe { free(t2hash) }
	}
	alone := alloc_zeroed[u32](arr_len)!
	defer {
		unsafe { free(alone) }
	}

	seg_len := layout.segment_length
	seg_mask := layout.segment_length_mask
	seg_cnt_len := layout.segment_count_length

	for attempt in 0 .. cfg.max_build_retries {
		attempt_seed := binary_fuse_attempt_seed(cfg.seed, attempt)
		if attempt > 0 {
			for i := 0; i < arr_len; i++ {
				unsafe {
					t2count[i] = 0
					t2hash[i] = 0
				}
			}
		}
		for i := 0; i < size; i++ {
			k := unsafe { unique_keys[i] }
			h := binary_fuse_mix_split(k, attempt_seed)
			h0, h1, h2 := binary_fuse_locations(h, seg_len, seg_mask, seg_cnt_len)
			unsafe {
				t2count[h0]++
				t2hash[h0] ^= h
				t2count[h1]++
				t2hash[h1] ^= h
				t2count[h2]++
				t2hash[h2] ^= h
			}
		}
		mut alone_len := 0
		for v := 0; v < arr_len; v++ {
			if unsafe { t2count[v] } == 1 {
				unsafe {
					alone[alone_len] = u32(v)
				}
				alone_len++
			}
		}
		mut stack_size := 0
		for alone_len > 0 {
			alone_len--
			v := unsafe { alone[alone_len] }
			if unsafe { t2count[v] } != 1 {
				continue
			}
			h := unsafe { t2hash[v] }
			h0, h1, h2 := binary_fuse_locations(h, seg_len, seg_mask, seg_cnt_len)
			found := if v == h0 {
				u8(0)
			} else if v == h1 {
				u8(1)
			} else {
				u8(2)
			}
			unsafe {
				reverse_order[stack_size] = h
				reverse_h[stack_size] = found
			}
			stack_size++
			unsafe {
				t2count[h0]--
				t2hash[h0] ^= h
				if t2count[h0] == 1 && alone_len < arr_len {
					alone[alone_len] = h0
					alone_len++
				}
				t2count[h1]--
				t2hash[h1] ^= h
				if t2count[h1] == 1 && alone_len < arr_len {
					alone[alone_len] = h1
					alone_len++
				}
				t2count[h2]--
				t2hash[h2] ^= h
				if t2count[h2] == 1 && alone_len < arr_len {
					alone[alone_len] = h2
					alone_len++
				}
			}
		}
		if stack_size == size {
			return attempt_seed
		}
	}
	return errors.new_literal(err_build_failed, .limit_exceeded, 'binary fuse peeling exhausted max_build_retries')
}

// new_binary_fuse8 deterministically builds an immutable 8-bit Binary Fuse filter
// over keys using cfg.seed, bounded retries, and explicit duplicate handling.
// Does not mutate keys. Fails closed on .unset policy, non-positive retries,
// duplicates (under .reject), overflow, or retry exhaustion (err_build_failed).
pub fn new_binary_fuse8(keys []u64, cfg BinaryFuseConfig) !BinaryFuse8 {
	if cfg.duplicate_policy == .unset || cfg.max_build_retries < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid binary fuse configuration')
	}
	if keys.len == 0 {
		return BinaryFuse8{
			initialized: true
		}
	}
	if keys.len > max_binary_fuse_array_len {
		return errors.new_literal(err_overflow, .invalid_input, 'binary fuse input exceeds maximum supported key count')
	}
	unique_keys, size := binary_fuse_prepare_keys(keys, cfg.duplicate_policy)!
	defer {
		unsafe { free(unique_keys) }
	}
	layout := binary_fuse_compute_layout(size)!
	reverse_order := alloc_zeroed[u64](size)!
	defer {
		unsafe { free(reverse_order) }
	}
	reverse_h := alloc_zeroed[u8](size)!
	defer {
		unsafe { free(reverse_h) }
	}
	winning_seed := binary_fuse_peel(unique_keys, size, layout, cfg, reverse_order, reverse_h)!
	fps := alloc_zeroed[u8](layout.array_length)!
	seg_len := layout.segment_length
	seg_mask := layout.segment_length_mask
	seg_cnt_len := layout.segment_count_length
	for i := size - 1; i >= 0; i-- {
		h := unsafe { reverse_order[i] }
		found := unsafe { reverse_h[i] }
		h0, h1, h2 := binary_fuse_locations(h, seg_len, seg_mask, seg_cnt_len)
		fp := u8(binary_fuse_fingerprint(h))
		unsafe {
			if found == 0 {
				fps[h0] = fp ^ fps[h1] ^ fps[h2]
			} else if found == 1 {
				fps[h1] = fp ^ fps[h0] ^ fps[h2]
			} else {
				fps[h2] = fp ^ fps[h0] ^ fps[h1]
			}
		}
	}
	return BinaryFuse8{
		internal_seed:        winning_seed
		segment_length:       layout.segment_length
		segment_length_mask:  layout.segment_length_mask
		segment_count:        layout.segment_count
		segment_count_length: layout.segment_count_length
		array_length:         layout.array_length
		count:                size
		fingerprints:         fps
		initialized:          true
	}
}

// is_valid reports whether bf is initialized and not destroyed.
pub fn (bf &BinaryFuse8) is_valid() bool {
	if !bf.initialized {
		return false
	}
	if bf.count == 0 {
		return true
	}
	return bf.fingerprints != unsafe { nil } && bf.array_length > 0 && bf.segment_length > 0
}

// maybe_contains reports whether key may be in bf (0 false negatives guaranteed).
pub fn (bf &BinaryFuse8) maybe_contains(key u64) bool {
	if !bf.is_valid() || bf.count == 0 {
		return false
	}
	h := binary_fuse_mix_split(key, bf.internal_seed)
	h0, h1, h2 := binary_fuse_locations(h, bf.segment_length, bf.segment_length_mask,
		bf.segment_count_length)
	fp := u8(binary_fuse_fingerprint(h))
	return fp == unsafe { bf.fingerprints[h0] ^ bf.fingerprints[h1] ^ bf.fingerprints[h2] }
}

// len returns the number of unique keys encoded in bf.
pub fn (bf &BinaryFuse8) len() int {
	return if bf.is_valid() { bf.count } else { 0 }
}

// capacity returns the number of 8-bit fingerprint slots stored in bf.
pub fn (bf &BinaryFuse8) capacity() int {
	return if bf.is_valid() { bf.array_length } else { 0 }
}

// byte_len returns the backing fingerprint array size in bytes.
pub fn (bf &BinaryFuse8) byte_len() int {
	return if bf.is_valid() { bf.array_length } else { 0 }
}

// bits_per_key returns backing fingerprint bits per encoded key (0.0 when empty/uninitialized).
pub fn (bf &BinaryFuse8) bits_per_key() f64 {
	if !bf.is_valid() || bf.count == 0 {
		return 0.0
	}
	return f64(bf.array_length) * 8.0 / f64(bf.count)
}

// destroy frees backing storage idempotently.
pub fn (mut bf BinaryFuse8) destroy() {
	if bf.fingerprints != unsafe { nil } {
		unsafe { free(bf.fingerprints) }
		bf.fingerprints = unsafe { nil }
	}
	bf.internal_seed = 0
	bf.segment_length = 0
	bf.segment_length_mask = 0
	bf.segment_count = 0
	bf.segment_count_length = 0
	bf.array_length = 0
	bf.count = 0
	bf.initialized = false
}

// new_binary_fuse16 deterministically builds an immutable 16-bit Binary Fuse filter
// over keys using cfg.seed, bounded retries, and explicit duplicate handling.
// Does not mutate keys. Fails closed on .unset policy, non-positive retries,
// duplicates (under .reject), overflow, or retry exhaustion (err_build_failed).
pub fn new_binary_fuse16(keys []u64, cfg BinaryFuseConfig) !BinaryFuse16 {
	if cfg.duplicate_policy == .unset || cfg.max_build_retries < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid binary fuse configuration')
	}
	if keys.len == 0 {
		return BinaryFuse16{
			initialized: true
		}
	}
	if keys.len > max_binary_fuse_array_len {
		return errors.new_literal(err_overflow, .invalid_input, 'binary fuse input exceeds maximum supported key count')
	}
	unique_keys, size := binary_fuse_prepare_keys(keys, cfg.duplicate_policy)!
	defer {
		unsafe { free(unique_keys) }
	}
	layout := binary_fuse_compute_layout(size)!
	reverse_order := alloc_zeroed[u64](size)!
	defer {
		unsafe { free(reverse_order) }
	}
	reverse_h := alloc_zeroed[u8](size)!
	defer {
		unsafe { free(reverse_h) }
	}
	winning_seed := binary_fuse_peel(unique_keys, size, layout, cfg, reverse_order, reverse_h)!
	fps := alloc_zeroed[u16](layout.array_length)!
	seg_len := layout.segment_length
	seg_mask := layout.segment_length_mask
	seg_cnt_len := layout.segment_count_length
	for i := size - 1; i >= 0; i-- {
		h := unsafe { reverse_order[i] }
		found := unsafe { reverse_h[i] }
		h0, h1, h2 := binary_fuse_locations(h, seg_len, seg_mask, seg_cnt_len)
		fp := u16(binary_fuse_fingerprint(h))
		unsafe {
			if found == 0 {
				fps[h0] = fp ^ fps[h1] ^ fps[h2]
			} else if found == 1 {
				fps[h1] = fp ^ fps[h0] ^ fps[h2]
			} else {
				fps[h2] = fp ^ fps[h0] ^ fps[h1]
			}
		}
	}
	return BinaryFuse16{
		internal_seed:        winning_seed
		segment_length:       layout.segment_length
		segment_length_mask:  layout.segment_length_mask
		segment_count:        layout.segment_count
		segment_count_length: layout.segment_count_length
		array_length:         layout.array_length
		count:                size
		fingerprints:         fps
		initialized:          true
	}
}

// is_valid reports whether bf is initialized and not destroyed.
pub fn (bf &BinaryFuse16) is_valid() bool {
	if !bf.initialized {
		return false
	}
	if bf.count == 0 {
		return true
	}
	return bf.fingerprints != unsafe { nil } && bf.array_length > 0 && bf.segment_length > 0
}

// maybe_contains reports whether key may be in bf (0 false negatives guaranteed).
pub fn (bf &BinaryFuse16) maybe_contains(key u64) bool {
	if !bf.is_valid() || bf.count == 0 {
		return false
	}
	h := binary_fuse_mix_split(key, bf.internal_seed)
	h0, h1, h2 := binary_fuse_locations(h, bf.segment_length, bf.segment_length_mask,
		bf.segment_count_length)
	fp := u16(binary_fuse_fingerprint(h))
	return fp == unsafe { bf.fingerprints[h0] ^ bf.fingerprints[h1] ^ bf.fingerprints[h2] }
}

// len returns the number of unique keys encoded in bf.
pub fn (bf &BinaryFuse16) len() int {
	return if bf.is_valid() { bf.count } else { 0 }
}

// capacity returns the number of 16-bit fingerprint slots stored in bf.
pub fn (bf &BinaryFuse16) capacity() int {
	return if bf.is_valid() { bf.array_length } else { 0 }
}

// byte_len returns the backing fingerprint array size in bytes.
pub fn (bf &BinaryFuse16) byte_len() int {
	return if bf.is_valid() { bf.array_length * 2 } else { 0 }
}

// bits_per_key returns backing fingerprint bits per encoded key (0.0 when empty/uninitialized).
pub fn (bf &BinaryFuse16) bits_per_key() f64 {
	if !bf.is_valid() || bf.count == 0 {
		return 0.0
	}
	return f64(bf.array_length) * 16.0 / f64(bf.count)
}

// destroy frees backing storage idempotently.
pub fn (mut bf BinaryFuse16) destroy() {
	if bf.fingerprints != unsafe { nil } {
		unsafe { free(bf.fingerprints) }
		bf.fingerprints = unsafe { nil }
	}
	bf.internal_seed = 0
	bf.segment_length = 0
	bf.segment_length_mask = 0
	bf.segment_count = 0
	bf.segment_count_length = 0
	bf.array_length = 0
	bf.count = 0
	bf.initialized = false
}
