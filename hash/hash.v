// Module hash provides adversarial-input-resistant keyed hashing (`HashSeed`,
// `HashBuilder` via SipHash-2-4), Swiss-metadata open-addressing `HashMap[K, V]`
// and `HashSet[T]`, and backward-shift `RobinHoodMap[K, V]`.
// Runtime dependencies: `memory`, `base.errors` only.
module hash

import memory
import base.errors

// Local stable error codes for module hash (20400..20499).
pub const err_invalid_config = 20401
pub const err_uninitialized = 20402
pub const err_full = 20403
pub const err_duplicate_key = 20404
pub const err_not_found = 20405
pub const err_overflow = 20406

const ctrl_empty = u8(0x80)
const ctrl_deleted = u8(0xfe)
const ctrl_low_bits = u64(0x7f7f7f7f7f7f7f7f)
const ctrl_broadcast = u64(0x0101010101010101)
const ctrl_lane_1 = u64(0x80) << (1 * 8)
const ctrl_lane_3 = u64(0x80) << (3 * 8)
const ctrl_lane_6 = u64(0x80) << (6 * 8)
const ctrl_probe_lanes = ctrl_lane_1 | ctrl_lane_3 | ctrl_lane_6
const h2_shift = 57

const sip_init0 = u64(0x736f6d6570736575)
const sip_init1 = u64(0x646f72616e646f6d)
const sip_init2 = u64(0x6c7967656e657261)
const sip_init3 = u64(0x7465646279746573)

fn alloc_buffer[T](count int) !memory.Buffer[T] {
	if buf := memory.buffer[T](count) {
		return buf
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		if code == memory.err_overflow {
			return errors.new_literal(err_overflow, .invalid_input, 'allocation size overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'buffer allocation failed')
	}
}

fn rotl64(x u64, b u8) u64 {
	return (x << b) | (x >> (64 - b))
}

fn read_le64(ptr &u8, offset int) u64 {
	unsafe {
		p := ptr + offset
		return u64(p[0]) | (u64(p[1]) << 8) | (u64(p[2]) << 16) | (u64(p[3]) << 24) | (u64(p[4]) << 32) | (u64(p[5]) << 40) | (u64(p[6]) << 48) | (u64(p[7]) << 56)
	}
}

fn siphash24_raw(seed HashSeed, ptr &u8, data_len int) u64 {
	mut v0 := seed.k0 ^ sip_init0
	mut v1 := seed.k1 ^ sip_init1
	mut v2 := seed.k0 ^ sip_init2
	mut v3 := seed.k1 ^ sip_init3

	full_blocks := data_len / 8
	for i in 0 .. full_blocks {
		m := read_le64(ptr, i * 8)
		v3 ^= m
		for _ in 0 .. 2 {
			v0 += v1
			v1 = rotl64(v1, 13)
			v1 ^= v0
			v0 = rotl64(v0, 32)
			v2 += v3
			v3 = rotl64(v3, 16)
			v3 ^= v2
			v0 += v3
			v3 = rotl64(v3, 21)
			v3 ^= v0
			v2 += v1
			v1 = rotl64(v1, 17)
			v1 ^= v2
			v2 = rotl64(v2, 32)
		}
		v0 ^= m
	}

	tail_offset := full_blocks * 8
	rem := data_len & 7
	mut b := u64(data_len & 0xff) << 56
	for j in 0 .. rem {
		byte_val := unsafe { ptr[tail_offset + j] }
		b |= u64(byte_val) << (8 * j)
	}

	v3 ^= b
	for _ in 0 .. 2 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	v0 ^= b

	v2 ^= u64(0xff)
	for _ in 0 .. 4 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	return v0 ^ v1 ^ v2 ^ v3
}

fn siphash24_u64_val(seed HashSeed, val u64) u64 {
	mut v0 := seed.k0 ^ sip_init0
	mut v1 := seed.k1 ^ sip_init1
	mut v2 := seed.k0 ^ sip_init2
	mut v3 := seed.k1 ^ sip_init3

	v3 ^= val
	for _ in 0 .. 2 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	v0 ^= val

	last := u64(8) << 56
	v3 ^= last
	for _ in 0 .. 2 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	v0 ^= last

	v2 ^= u64(0xff)
	for _ in 0 .. 4 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	return v0 ^ v1 ^ v2 ^ v3
}

fn siphash24_u32_val(seed HashSeed, val u32) u64 {
	mut v0 := seed.k0 ^ sip_init0
	mut v1 := seed.k1 ^ sip_init1
	mut v2 := seed.k0 ^ sip_init2
	mut v3 := seed.k1 ^ sip_init3

	last := (u64(4) << 56) | u64(val)
	v3 ^= last
	for _ in 0 .. 2 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	v0 ^= last

	v2 ^= u64(0xff)
	for _ in 0 .. 4 {
		v0 += v1
		v1 = rotl64(v1, 13)
		v1 ^= v0
		v0 = rotl64(v0, 32)
		v2 += v3
		v3 = rotl64(v3, 16)
		v3 ^= v2
		v0 += v3
		v3 = rotl64(v3, 21)
		v3 ^= v0
		v2 += v1
		v1 = rotl64(v1, 17)
		v1 ^= v2
		v2 = rotl64(v2, 32)
	}
	return v0 ^ v1 ^ v2 ^ v3
}

// HashSeed holds an explicit 128-bit SipHash-2-4 key.
pub struct HashSeed {
pub:
	k0 u64
	k1 u64
}

// HashBuilder computes keyed SipHash-2-4 digests with 0 heap allocations.
pub struct HashBuilder {
	seed HashSeed
}

// new_hash_builder constructs a `HashBuilder` from an explicit `HashSeed`.
pub fn new_hash_builder(seed HashSeed) HashBuilder {
	return HashBuilder{
		seed: seed
	}
}

// hash_bytes computes standard SipHash-2-4 over raw bytes (0 allocations).
pub fn (b HashBuilder) hash_bytes(data []u8) u64 {
	return siphash24_raw(b.seed, data.data, data.len)
}

// hash_u64 computes SipHash-2-4 over the little-endian 8-byte representation of v.
pub fn (b HashBuilder) hash_u64(v u64) u64 {
	return siphash24_u64_val(b.seed, v)
}

// hash_i64 computes SipHash-2-4 over the little-endian 8-byte representation of v.
pub fn (b HashBuilder) hash_i64(v i64) u64 {
	return siphash24_u64_val(b.seed, u64(v))
}

// hash_int computes SipHash-2-4 over the 64-bit sign-extended value of v.
pub fn (b HashBuilder) hash_int(v int) u64 {
	return siphash24_u64_val(b.seed, u64(i64(v)))
}

// hash_u32 computes SipHash-2-4 over the little-endian 4-byte representation of v.
pub fn (b HashBuilder) hash_u32(v u32) u64 {
	return siphash24_u32_val(b.seed, v)
}

// hash_string computes SipHash-2-4 over the raw UTF-8 bytes of s (0 allocations).
pub fn (b HashBuilder) hash_string(s string) u64 {
	return siphash24_raw(b.seed, s.str, s.len)
}

pub type HasherFn[K] = fn (HashBuilder, K) u64

pub type EqFn[K] = fn (K, K) bool

// hash_u64_key hashes a u64 key using b.
pub fn hash_u64_key(b HashBuilder, k u64) u64 {
	return b.hash_u64(k)
}

// eq_u64 compares two u64 keys for equality.
pub fn eq_u64(a u64, b u64) bool {
	return a == b
}

// hash_i64_key hashes an i64 key using b.
pub fn hash_i64_key(b HashBuilder, k i64) u64 {
	return b.hash_i64(k)
}

// eq_i64 compares two i64 keys for equality.
pub fn eq_i64(a i64, b i64) bool {
	return a == b
}

// hash_int_key hashes an int key using b.
pub fn hash_int_key(b HashBuilder, k int) u64 {
	return b.hash_int(k)
}

// eq_int compares two int keys for equality.
pub fn eq_int(a int, b int) bool {
	return a == b
}

// hash_string_key hashes a string key using b.
pub fn hash_string_key(b HashBuilder, k string) u64 {
	return b.hash_string(k)
}

// eq_string compares two string keys for equality.
pub fn eq_string(a string, b string) bool {
	return a == b
}

// HashMapConfig configures `HashMap[K, V]`, `HashSet[T]`, and `RobinHoodMap[K, V]`.
pub struct HashMapConfig {
pub:
	initial_cap  int
	max_cap      int
	max_load_num int
	max_load_den int
	seed         HashSeed
}

fn validate_config[K](cfg HashMapConfig, hash_fn HasherFn[K], eq_fn EqFn[K]) ! {
	if cfg.initial_cap < 4 || !memory.is_power_of_two(u64(cfg.initial_cap)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'initial_cap must be a power of two >= 4')
	}
	if cfg.max_cap < cfg.initial_cap || !memory.is_power_of_two(u64(cfg.max_cap)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_cap must be a power of two >= initial_cap')
	}
	if cfg.max_load_num < 1 || cfg.max_load_num >= cfg.max_load_den {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max load factor')
	}
	if voidptr(hash_fn) == unsafe { nil } || voidptr(eq_fn) == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'hash_fn and eq_fn must be non-nil')
	}
}

fn mul_div_u64(a u64, b u64, d u64) u64 {
	if b == 0 || a <= max_u64 / b {
		return (a * b) / d
	}
	mut q := u64(0)
	mut r := u64(0)
	mut add_q := b / d
	mut add_r := b % d
	mut x := a
	for x > 0 {
		if (x & 1) != 0 {
			q += add_q
			if r >= d - add_r {
				q++
				r -= d - add_r
			} else {
				r += add_r
			}
		}
		x >>= 1
		if x == 0 {
			break
		}
		add_q <<= 1
		if add_r >= d - add_r {
			add_q++
			add_r -= d - add_r
		} else {
			add_r += add_r
		}
	}
	return q
}

fn max_live_for(cap_val int, num int, den int) int {
	val := int(mul_div_u64(u64(cap_val), u64(num), u64(den)))
	if val < 1 {
		return 1
	}
	if val >= cap_val {
		return cap_val - 1
	}
	return val
}

struct HashSlot[K, V] {
mut:
	key   K
	value V
}

fn load_wrapped_ctrl_group(ctrl &u8, idx int, cap_val int) u64 {
	tail := cap_val - idx
	return (read_le64(ctrl, cap_val - 8) >> ((8 - tail) * 8)) |
		(read_le64(ctrl, 0) << (tail * 8))
}

// HashMap[K, V] is a Swiss-metadata open-addressing map with full-cycle triangular probing.
// Not thread-safe. Single owner (`destroy()` idempotent under `-gc none`).
pub struct HashMap[K, V] {
mut:
	// Keep lookup state together; the pointers borrow from the buffers below.
	ctrl_ptr     &u8             = unsafe { nil }
	slot_ptr     &HashSlot[K, V] = unsafe { nil }
	cap_val      int
	builder      HashBuilder
	hash_fn      HasherFn[K] = unsafe { nil }
	eq_fn        EqFn[K]     = unsafe { nil }
	ctrl         memory.Buffer[u8]
	slots        memory.Buffer[HashSlot[K, V]]
	max_cap_val  int
	max_load_num int
	max_load_den int
	count        int
	tombstones   int
}

// new_hash_map constructs a `HashMap[K, V]` with explicit capacity bounds and seed.
pub fn new_hash_map[K, V](cfg HashMapConfig, hash_fn HasherFn[K], eq_fn EqFn[K]) !HashMap[K, V] {
	validate_config[K](cfg, hash_fn, eq_fn)!
	mut ctrl := alloc_buffer[u8](cfg.initial_cap)!
	mut ok := false
	defer {
		if !ok {
			ctrl.destroy()
		}
	}
	mut slots := alloc_buffer[HashSlot[K, V]](cfg.initial_cap)!
	defer {
		if !ok {
			slots.destroy()
		}
	}
	for i in 0 .. cfg.initial_cap {
		ctrl.set(i, ctrl_empty)!
	}
	ctrl_addr := ctrl.address()!
	slot_addr := slots.address()!
	ok = true
	return HashMap[K, V]{
		ctrl:         ctrl
		slots:        slots
		ctrl_ptr:     unsafe { &u8(voidptr(ctrl_addr)) }
		slot_ptr:     unsafe { &HashSlot[K, V](voidptr(slot_addr)) }
		cap_val:      cfg.initial_cap
		max_cap_val:  cfg.max_cap
		max_load_num: cfg.max_load_num
		max_load_den: cfg.max_load_den
		count:        0
		tombstones:   0
		builder:      new_hash_builder(cfg.seed)
		hash_fn:      hash_fn
		eq_fn:        eq_fn
	}
}

fn (m &HashMap[K, V]) is_initialized() bool {
	// Only the constructor publishes a nonzero capacity, after validating the buffers and callbacks.
	return m.cap_val >= 4
}

// probe returns (found_idx, insert_idx) for key with hash h.
// If found_idx >= 0, key exists at found_idx. Otherwise insert_idx is the first tombstone or empty slot.
@[inline]
fn (m &HashMap[K, V]) probe(key K, h u64) (int, int) {
	mask := m.cap_val - 1
	home := int(h & u64(mask))
	ctrl := m.ctrl_ptr
	first := unsafe { ctrl[home] }
	if first == ctrl_empty {
		return -1, home
	}
	target_h2 := u8(h >> h2_shift)
	if first == target_h2 && m.eq_fn(unsafe { (m.slot_ptr + home).key }, key) {
		return home, home
	}
	tomb := if first == ctrl_deleted { home } else { -1 }
	next := (home + 1) & mask
	if unsafe { ctrl[next] } == ctrl_empty {
		return -1, if tomb >= 0 { tomb } else { next }
	}
	return m.probe_after_home(key, home, target_h2, tomb)
}

fn (m &HashMap[K, V]) probe_after_home(key K, home int, target_h2 u8, tomb int) (int, int) {
	cap_val := m.cap_val
	mask := cap_val - 1
	ctrl := m.ctrl_ptr
	mut first_tomb := tomb
	mut idx := (home + 1) & mask
	mut step := 2
	if cap_val >= 8 {
		// The next triangular offsets are 1, 3, 6. Ignore other lanes so an
		// off-path empty or tombstone cannot affect the original probe order.
		mut group := u64(0)
		if home <= cap_val - 8 {
			$if big_endian {
				group = read_le64(ctrl, home)
			} $else {
				unsafe { C.memcpy(&group, ctrl + home, 8) }
			}
		} else {
			group = load_wrapped_ctrl_group(ctrl, home, cap_val)
		}
		x := group ^ (u64(target_h2) * ctrl_broadcast)
		// Set one bit per exact H2 match or special byte, with no cross-byte carry.
		mut lanes := (group | ~(((x & ctrl_low_bits) + ctrl_low_bits) | x)) & ctrl_probe_lanes
		for lanes != 0 {
			lane := if lanes & ctrl_lane_1 != 0 {
				1
			} else if lanes & ctrl_lane_3 != 0 {
				3
			} else {
				6
			}
			pos := (home + lane) & mask
			c := u8(group >> (lane * 8))
			if c == ctrl_empty {
				return -1, if first_tomb >= 0 { first_tomb } else { pos }
			}
			if c == ctrl_deleted {
				if first_tomb < 0 {
					first_tomb = pos
				}
			} else if m.eq_fn(unsafe { (m.slot_ptr + pos).key }, key) {
				return pos, pos
			}
			lanes &= lanes - 1
		}
		idx = (home + 10) & mask
		step = 5
	}
	// Later strides span wider windows; read only the triangular positions.
	for step <= cap_val {
		c := unsafe { ctrl[idx] }
		if c == ctrl_empty {
			return -1, if first_tomb >= 0 { first_tomb } else { idx }
		}
		if c == ctrl_deleted {
			if first_tomb < 0 {
				first_tomb = idx
			}
		} else if c == target_h2 && m.eq_fn(unsafe { (m.slot_ptr + idx).key }, key) {
			return idx, idx
		}
		idx = (idx + step) & mask
		step++
	}
	return -1, first_tomb
}

fn (mut m HashMap[K, V]) rehash_populate(mut new_ctrl memory.Buffer[u8], mut new_slots memory.Buffer[HashSlot[K, V]], new_cap int) ! {
	for i in 0 .. new_cap {
		new_ctrl.set(i, ctrl_empty)!
	}
	mask := new_cap - 1
	for i in 0 .. m.cap_val {
		c := m.ctrl.at(i)!
		if c != ctrl_empty && c != ctrl_deleted {
			slot := m.slots.at(i)!
			h := m.hash_fn(m.builder, slot.key)
			mut idx := int(h & u64(mask))
			mut step := 1
			for {
				nc := new_ctrl.at(idx)!
				if nc == ctrl_empty {
					new_ctrl.set(idx, u8(h >> h2_shift))!
					new_slots.set(idx, slot)!
					break
				}
				idx = (idx + step) & mask
				step++
			}
		}
	}
}

fn (mut m HashMap[K, V]) rehash(new_cap int) ! {
	mut new_ctrl := alloc_buffer[u8](new_cap)!
	mut ok := false
	defer {
		if !ok {
			new_ctrl.destroy()
		}
	}
	mut new_slots := alloc_buffer[HashSlot[K, V]](new_cap)!
	defer {
		if !ok {
			new_slots.destroy()
		}
	}
	m.rehash_populate(mut new_ctrl, mut new_slots, new_cap)!
	ctrl_addr := new_ctrl.address()!
	slot_addr := new_slots.address()!
	ok = true
	m.ctrl.destroy()
	m.slots.destroy()
	m.ctrl = new_ctrl
	m.slots = new_slots
	m.ctrl_ptr = unsafe { &u8(voidptr(ctrl_addr)) }
	m.slot_ptr = unsafe { &HashSlot[K, V](voidptr(slot_addr)) }
	m.cap_val = new_cap
	m.tombstones = 0
}

fn (mut m HashMap[K, V]) ensure_insert_capacity() !u64 {
	max_live_max := max_live_for(m.max_cap_val, m.max_load_num, m.max_load_den)
	if m.count + 1 > max_live_max {
		return errors.new_literal(err_full, .limit_exceeded, 'hash map capacity exceeded')
	}
	max_live_cur := max_live_for(m.cap_val, m.max_load_num, m.max_load_den)
	if m.count + 1 > max_live_cur {
		mut new_cap := m.cap_val
		for new_cap < m.max_cap_val
			&& max_live_for(new_cap, m.max_load_num, m.max_load_den) < m.count + 1 {
			if new_cap > m.max_cap_val / 2 || new_cap > max_int / 2 {
				new_cap = m.max_cap_val
				break
			}
			new_cap *= 2
		}
		if max_live_for(new_cap, m.max_load_num, m.max_load_den) < m.count + 1 {
			return errors.new_literal(err_full, .limit_exceeded, 'hash map capacity exceeded')
		}
		m.rehash(new_cap)!
		return 1
	}
	if m.count + m.tombstones + 1 >= m.cap_val {
		m.rehash(m.cap_val)!
		return 1
	}
	return 0
}

// insert inserts a unique key-value pair; rejects duplicates (`err_duplicate_key`) and ceiling breach (`err_full`).
pub fn (mut m HashMap[K, V]) insert(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hash map')
	}
	if !m.insert_if_absent(key, value)! {
		return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key')
	}
}

fn (mut m HashMap[K, V]) insert_if_absent(key K, value V) !bool {
	h := m.hash_fn(m.builder, key)
	found_idx, ins_idx := m.probe(key, h)
	if found_idx >= 0 {
		return false
	}
	m.insert_at(key, value, h, ins_idx)!
	return true
}

fn (mut m HashMap[K, V]) insert_at(key K, value V, h u64, insert_idx int) ! {
	rehashed := m.ensure_insert_capacity()!
	mut idx := insert_idx
	if rehashed != 0 {
		_, idx = m.probe(key, h)
	}
	// A probe for an absent key always finds a slot: the table retains an empty lane.
	unsafe {
		if m.ctrl_ptr[idx] == ctrl_deleted {
			m.tombstones--
		}
		m.slot_ptr[idx] = HashSlot[K, V]{
			key:   key
			value: value
		}
		m.ctrl_ptr[idx] = u8(h >> h2_shift)
	}
	m.count++
}

// set inserts or updates key with value; grows/rehashes cleanly up to `max_cap`.
pub fn (mut m HashMap[K, V]) set(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hash map')
	}
	h := m.hash_fn(m.builder, key)
	found_idx, ins_idx := m.probe(key, h)
	if found_idx >= 0 {
		unsafe {
			m.slot_ptr[found_idx] = HashSlot[K, V]{
				key:   key
				value: value
			}
		}
		return
	}
	m.insert_at(key, value, h, ins_idx)!
}

// replace updates an existing key returning its previous value, or `err_not_found`.
pub fn (mut m HashMap[K, V]) replace(key K, value V) !V {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hash map')
	}
	h := m.hash_fn(m.builder, key)
	found_idx, _ := m.probe(key, h)
	if found_idx < 0 {
		return errors.new_literal(err_not_found, .not_found, 'key not found')
	}
	unsafe {
		ptr := m.slot_ptr + found_idx
		old := ptr.value
		ptr.key = key
		ptr.value = value
		return old
	}
}

// get returns the value associated with key, or `none` if absent or uninitialized.
pub fn (m &HashMap[K, V]) get(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	h := m.hash_fn(m.builder, key)
	mask := m.cap_val - 1
	home := int(h & u64(mask))
	ctrl := m.ctrl_ptr
	first := unsafe { ctrl[home] }
	target_h2 := u8(h >> h2_shift)
	if first == target_h2 {
		slot := unsafe { m.slot_ptr + home }
		if m.eq_fn(unsafe { slot.key }, key) {
			return unsafe { slot.value }
		}
	} else if first == ctrl_empty {
		return none
	}
	if unsafe { ctrl[(home + 1) & mask] } == ctrl_empty {
		return none
	}
	found_idx, _ := m.probe_after_home(key, home, target_h2, -1)
	if found_idx >= 0 {
		return unsafe { (m.slot_ptr + found_idx).value }
	}
	return none
}

// contains reports whether key is present in m.
pub fn (m &HashMap[K, V]) contains(key K) bool {
	if !m.is_initialized() {
		return false
	}
	h := m.hash_fn(m.builder, key)
	found_idx, _ := m.probe(key, h)
	return found_idx >= 0
}

// remove deletes key and returns its value, or `none` if absent.
pub fn (mut m HashMap[K, V]) remove(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	h := m.hash_fn(m.builder, key)
	found_idx, _ := m.probe(key, h)
	if found_idx < 0 {
		return none
	}
	unsafe {
		old := (m.slot_ptr + found_idx).value
		m.ctrl_ptr[found_idx] = ctrl_deleted
		m.slot_ptr[found_idx] = HashSlot[K, V]{}
		m.count--
		m.tombstones++
		return old
	}
}

// len returns the number of live entries.
pub fn (m &HashMap[K, V]) len() int {
	return if m.is_initialized() { m.count } else { 0 }
}

// cap returns the current slot capacity.
pub fn (m &HashMap[K, V]) cap() int {
	return if m.is_initialized() { m.cap_val } else { 0 }
}

// max_cap returns the configured maximum slot capacity.
pub fn (m &HashMap[K, V]) max_cap() int {
	return if m.is_initialized() { m.max_cap_val } else { 0 }
}

// tombstone_count returns the number of deleted tombstone slots.
pub fn (m &HashMap[K, V]) tombstone_count() int {
	return if m.is_initialized() { m.tombstones } else { 0 }
}

// is_empty reports whether m has zero live entries.
pub fn (m &HashMap[K, V]) is_empty() bool {
	return m.len() == 0
}

fn (mut m HashMap[K, V]) clear_checked() ! {
	for i in 0 .. m.cap_val {
		m.ctrl.set(i, ctrl_empty)!
		m.slots.set(i, HashSlot[K, V]{})!
	}
	m.count = 0
	m.tombstones = 0
}

// clear removes all entries and resets tombstones while retaining capacity.
pub fn (mut m HashMap[K, V]) clear() {
	if !m.is_initialized() {
		return
	}
	if _ := m.clear_checked() {
	} else {
		errors.destroy_error(err)
	}
}

// destroy frees all backing memory. Idempotent under `-gc none`.
pub fn (mut m HashMap[K, V]) destroy() {
	m.ctrl.destroy()
	m.slots.destroy()
	m.ctrl_ptr = unsafe { nil }
	m.slot_ptr = unsafe { nil }
	m.cap_val = 0
	m.max_cap_val = 0
	m.count = 0
	m.tombstones = 0
}

// HashSet[T] is an open-addressing set with Swiss-style metadata and explicit bounds/seed.
// Not thread-safe. Single owner (`destroy()` idempotent under `-gc none`).
pub struct HashSet[T] {
mut:
	inner HashMap[T, u8]
}

// new_hash_set constructs a `HashSet[T]` with explicit capacity bounds and seed.
pub fn new_hash_set[T](cfg HashMapConfig, hash_fn HasherFn[T], eq_fn EqFn[T]) !HashSet[T] {
	inner := new_hash_map[T, u8](cfg, hash_fn, eq_fn)!
	return HashSet[T]{
		inner: inner
	}
}

// insert adds value to s, returning true if newly added, false if already present, or `err_full`.
pub fn (mut s HashSet[T]) insert(value T) !bool {
	if !s.inner.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized hash set')
	}
	return s.inner.insert_if_absent(value, u8(0))
}

// contains reports whether value is present in s.
pub fn (s &HashSet[T]) contains(value T) bool {
	return s.inner.contains(value)
}

// remove deletes value from s and returns true if it was present.
pub fn (mut s HashSet[T]) remove(value T) bool {
	if _ := s.inner.remove(value) {
		return true
	}
	return false
}

// len returns the number of live elements.
pub fn (s &HashSet[T]) len() int {
	return s.inner.len()
}

// cap returns the current slot capacity.
pub fn (s &HashSet[T]) cap() int {
	return s.inner.cap()
}

// tombstone_count returns the number of deleted tombstone slots.
pub fn (s &HashSet[T]) tombstone_count() int {
	return s.inner.tombstone_count()
}

// is_empty reports whether s has zero live elements.
pub fn (s &HashSet[T]) is_empty() bool {
	return s.inner.is_empty()
}

// clear removes all elements while retaining capacity.
pub fn (mut s HashSet[T]) clear() {
	s.inner.clear()
}

// destroy frees all backing memory. Idempotent under `-gc none`.
pub fn (mut s HashSet[T]) destroy() {
	s.inner.destroy()
}

struct RobinSlot[K, V] {
mut:
	key      K
	value    V
	hash     u64
	psl      int
	occupied bool
}

// RobinHoodMap[K, V] is a linear-probing Robin Hood hash map with backward-shift deletion
// (strictly 0 tombstones at all times). Not thread-safe. Single owner (`destroy()` idempotent).
pub struct RobinHoodMap[K, V] {
mut:
	slots        memory.Buffer[RobinSlot[K, V]]
	cap_val      int
	max_cap_val  int
	max_load_num int
	max_load_den int
	count        int
	builder      HashBuilder
	hash_fn      HasherFn[K] = unsafe { nil }
	eq_fn        EqFn[K]     = unsafe { nil }
}

// new_robin_hood_map constructs a `RobinHoodMap[K, V]` with explicit capacity bounds and seed.
pub fn new_robin_hood_map[K, V](cfg HashMapConfig, hash_fn HasherFn[K], eq_fn EqFn[K]) !RobinHoodMap[K, V] {
	validate_config[K](cfg, hash_fn, eq_fn)!
	slots := alloc_buffer[RobinSlot[K, V]](cfg.initial_cap)!
	return RobinHoodMap[K, V]{
		slots:        slots
		cap_val:      cfg.initial_cap
		max_cap_val:  cfg.max_cap
		max_load_num: cfg.max_load_num
		max_load_den: cfg.max_load_den
		count:        0
		builder:      new_hash_builder(cfg.seed)
		hash_fn:      hash_fn
		eq_fn:        eq_fn
	}
}

fn (m &RobinHoodMap[K, V]) is_initialized() bool {
	return m.cap_val >= 4 && m.slots.is_valid() && voidptr(m.hash_fn) != unsafe { nil }
		&& voidptr(m.eq_fn) != unsafe { nil }
}

fn (m &RobinHoodMap[K, V]) find_slot(key K, h u64) !int {
	mask := m.cap_val - 1
	mut idx := int(h & u64(mask))
	mut psl := 0
	for _ in 0 .. m.cap_val {
		slot := m.slots.at(idx)!
		if !slot.occupied || psl > slot.psl {
			return -1
		}
		if slot.hash == h && m.eq_fn(slot.key, key) {
			return idx
		}
		idx = (idx + 1) & mask
		psl++
	}
	return -1
}

fn robin_insert_into[K, V](mut buf memory.Buffer[RobinSlot[K, V]], cap_val int, key K, value V, h u64) ! {
	mask := cap_val - 1
	mut idx := int(h & u64(mask))
	mut cur := RobinSlot[K, V]{
		key:      key
		value:    value
		hash:     h
		psl:      0
		occupied: true
	}
	for {
		existing := buf.at(idx)!
		if !existing.occupied {
			buf.set(idx, cur)!
			return
		}
		if cur.psl > existing.psl {
			buf.set(idx, cur)!
			cur = existing
		}
		idx = (idx + 1) & mask
		cur.psl++
	}
}

fn (mut m RobinHoodMap[K, V]) rehash(new_cap int) ! {
	mut new_slots := alloc_buffer[RobinSlot[K, V]](new_cap)!
	mut ok := false
	defer {
		if !ok {
			new_slots.destroy()
		}
	}
	for i in 0 .. m.cap_val {
		slot := m.slots.at(i)!
		if slot.occupied {
			robin_insert_into[K, V](mut new_slots, new_cap, slot.key, slot.value, slot.hash)!
		}
	}
	ok = true
	m.slots.destroy()
	m.slots = new_slots
	m.cap_val = new_cap
}

fn (mut m RobinHoodMap[K, V]) ensure_insert_capacity() ! {
	max_live_max := max_live_for(m.max_cap_val, m.max_load_num, m.max_load_den)
	if m.count + 1 > max_live_max {
		return errors.new_literal(err_full, .limit_exceeded, 'robin hood map capacity exceeded')
	}
	max_live_cur := max_live_for(m.cap_val, m.max_load_num, m.max_load_den)
	if m.count + 1 > max_live_cur {
		mut new_cap := m.cap_val
		for new_cap < m.max_cap_val
			&& max_live_for(new_cap, m.max_load_num, m.max_load_den) < m.count + 1 {
			if new_cap > m.max_cap_val / 2 || new_cap > max_int / 2 {
				new_cap = m.max_cap_val
				break
			}
			new_cap *= 2
		}
		if max_live_for(new_cap, m.max_load_num, m.max_load_den) < m.count + 1 {
			return errors.new_literal(err_full, .limit_exceeded, 'robin hood map capacity exceeded')
		}
		m.rehash(new_cap)!
	}
}

// insert inserts a unique key-value pair; rejects duplicates (`err_duplicate_key`) and ceiling breach (`err_full`).
pub fn (mut m RobinHoodMap[K, V]) insert(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized robin hood map')
	}
	h := m.hash_fn(m.builder, key)
	found_idx := m.find_slot(key, h)!
	if found_idx >= 0 {
		return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key')
	}
	m.ensure_insert_capacity()!
	robin_insert_into[K, V](mut m.slots, m.cap_val, key, value, h)!
	m.count++
}

// set inserts or updates key with value; grows cleanly up to `max_cap`.
pub fn (mut m RobinHoodMap[K, V]) set(key K, value V) ! {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized robin hood map')
	}
	h := m.hash_fn(m.builder, key)
	found_idx := m.find_slot(key, h)!
	if found_idx >= 0 {
		existing := m.slots.at(found_idx)!
		m.slots.set(found_idx, RobinSlot[K, V]{
			key:      key
			value:    value
			hash:     existing.hash
			psl:      existing.psl
			occupied: true
		})!
		return
	}
	m.ensure_insert_capacity()!
	robin_insert_into[K, V](mut m.slots, m.cap_val, key, value, h)!
	m.count++
}

// replace updates an existing key returning its previous value, or `err_not_found`.
pub fn (mut m RobinHoodMap[K, V]) replace(key K, value V) !V {
	if !m.is_initialized() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized robin hood map')
	}
	h := m.hash_fn(m.builder, key)
	found_idx := m.find_slot(key, h)!
	if found_idx < 0 {
		return errors.new_literal(err_not_found, .not_found, 'key not found')
	}
	existing := m.slots.at(found_idx)!
	m.slots.set(found_idx, RobinSlot[K, V]{
		key:      key
		value:    value
		hash:     existing.hash
		psl:      existing.psl
		occupied: true
	})!
	return existing.value
}

// get returns the value associated with key, or `none` if absent or uninitialized.
pub fn (m &RobinHoodMap[K, V]) get(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	h := m.hash_fn(m.builder, key)
	if found_idx := m.find_slot(key, h) {
		if found_idx >= 0 {
			if slot := m.slots.at(found_idx) {
				return slot.value
			} else {
				errors.destroy_error(err)
			}
		}
	} else {
		errors.destroy_error(err)
	}
	return none
}

// contains reports whether key is present in m.
pub fn (m &RobinHoodMap[K, V]) contains(key K) bool {
	if !m.is_initialized() {
		return false
	}
	h := m.hash_fn(m.builder, key)
	if found_idx := m.find_slot(key, h) {
		return found_idx >= 0
	} else {
		errors.destroy_error(err)
		return false
	}
}

fn (mut m RobinHoodMap[K, V]) remove_checked(key K) !V {
	h := m.hash_fn(m.builder, key)
	found_idx := m.find_slot(key, h)!
	if found_idx < 0 {
		return errors.new_literal(err_not_found, .not_found, 'key not found')
	}
	old := m.slots.at(found_idx)!.value
	mask := m.cap_val - 1
	mut cur_idx := found_idx
	for {
		next_idx := (cur_idx + 1) & mask
		next_slot := m.slots.at(next_idx)!
		if !next_slot.occupied || next_slot.psl == 0 {
			m.slots.set(cur_idx, RobinSlot[K, V]{})!
			break
		}
		m.slots.set(cur_idx, RobinSlot[K, V]{
			key:      next_slot.key
			value:    next_slot.value
			hash:     next_slot.hash
			psl:      next_slot.psl - 1
			occupied: true
		})!
		cur_idx = next_idx
	}
	m.count--
	return old
}

// remove deletes key via backward-shift deletion (0 tombstones) and returns its value or `none`.
pub fn (mut m RobinHoodMap[K, V]) remove(key K) ?V {
	if !m.is_initialized() {
		return none
	}
	if val := m.remove_checked(key) {
		return val
	} else {
		errors.destroy_error(err)
		return none
	}
}

fn (m &RobinHoodMap[K, V]) max_probe_distance_checked() !int {
	mut max_psl := 0
	for i in 0 .. m.cap_val {
		slot := m.slots.at(i)!
		if slot.occupied && slot.psl > max_psl {
			max_psl = slot.psl
		}
	}
	return max_psl
}

// max_probe_distance returns the maximum live probe sequence length across occupied slots.
pub fn (m &RobinHoodMap[K, V]) max_probe_distance() int {
	if !m.is_initialized() || m.count == 0 {
		return 0
	}
	if val := m.max_probe_distance_checked() {
		return val
	} else {
		errors.destroy_error(err)
		return 0
	}
}

// len returns the number of live entries.
pub fn (m &RobinHoodMap[K, V]) len() int {
	return if m.is_initialized() { m.count } else { 0 }
}

// cap returns the current slot capacity.
pub fn (m &RobinHoodMap[K, V]) cap() int {
	return if m.is_initialized() { m.cap_val } else { 0 }
}

// max_cap returns the configured maximum slot capacity.
pub fn (m &RobinHoodMap[K, V]) max_cap() int {
	return if m.is_initialized() { m.max_cap_val } else { 0 }
}

// is_empty reports whether m has zero live entries.
pub fn (m &RobinHoodMap[K, V]) is_empty() bool {
	return m.len() == 0
}

fn (mut m RobinHoodMap[K, V]) clear_checked() ! {
	for i in 0 .. m.cap_val {
		m.slots.set(i, RobinSlot[K, V]{})!
	}
	m.count = 0
}

// clear removes all entries while retaining capacity.
pub fn (mut m RobinHoodMap[K, V]) clear() {
	if !m.is_initialized() {
		return
	}
	if _ := m.clear_checked() {
	} else {
		errors.destroy_error(err)
	}
}

// destroy frees all backing memory. Idempotent under `-gc none`.
pub fn (mut m RobinHoodMap[K, V]) destroy() {
	m.slots.destroy()
	m.cap_val = 0
	m.max_cap_val = 0
	m.count = 0
}
