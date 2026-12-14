// Module bitset provides fixed-universe dense bitsets (`BitSet`), Roaring-style
// sparse 32-bit bitmaps (`Bitmap`), and owned prefix-popcount rank/select
// indexes (`RankIndex`, `SelectIndex`).
// Runtime dependencies: `memory`, `base.errors`, `math.bits`.
module bitset

import memory
import base.errors
import math.bits

// Local stable error codes for collections.bitset (20300..20399).
pub const err_invalid_config = 20301
pub const err_uninitialized = 20302
pub const err_out_of_bounds = 20303
pub const err_universe_mismatch = 20304
pub const err_limit_exceeded = 20305
pub const err_overflow = 20306

// roaring_array_max_card is the maximum cardinality of a Roaring array container
// before it promotes to a 1024-word dense bitmap container.
pub const roaring_array_max_card = 4096

const bitmap_words_per_container = 1024
const max_bitmap_containers = 65536

fn translate_mem_error(err IError) IError {
	code := errors.code_of(err)
	errors.destroy_error(err)
	if code == memory.err_overflow {
		return errors.new_literal(err_overflow, .invalid_input, 'bitset size arithmetic overflow')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'bitset allocation failed')
}

fn alloc_zeroed[T](count int, msg string) !&T {
	if count <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, msg)
	}
	bytes_u64 := memory.checked_mul_u64(u64(count), u64(sizeof(T))) or {
		return translate_mem_error(err)
	}
	if bytes_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'bitset size arithmetic overflow')
	}
	bytes := int(bytes_u64)
	raw := unsafe { &T(vcalloc(bytes)) }
	if raw == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, msg)
	}
	return raw
}

fn tail_mask(universe int) u64 {
	rem := universe & 63
	if rem == 0 {
		return max_u64
	}
	return (u64(1) << u64(rem)) - 1
}

// BitSet is a fixed-universe dense bit array backed by u64 words.
// Trailing unused bits (>= universe) in the final word are masked to 0 at all times.
// Single owner; call destroy() idempotently under -gc none.
pub struct BitSet {
mut:
	universe_bits int
	word_count    int
	words         &u64 = unsafe { nil }
	initialized   bool
}

// BitSetIter is a non-owning ascending iterator over set bit indices of a BitSet.
// Captures only raw word metadata (never &BitSet); has no destroy() method.
pub struct BitSetIter {
mut:
	words         &u64 = unsafe { nil }
	word_count    int
	universe_bits int
	word_idx      int
	cur_word      u64
}

// new_bit_set constructs a BitSet with universe >= 1 bits, all initially 0.
pub fn new_bit_set(universe int) !BitSet {
	if universe <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'bitset universe must be positive')
	}
	wc := int(u64(universe - 1) / 64 + 1)
	bytes := memory.checked_mul_u64(u64(wc), u64(sizeof(u64))) or { return translate_mem_error(err) }
	if bytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'bitset size arithmetic overflow')
	}
	words := unsafe { &u64(vcalloc(int(bytes))) }
	if words == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'bitset allocation failed')
	}
	return BitSet{
		universe_bits: universe
		word_count:    wc
		words:         words
		initialized:   true
	}
}

// is_valid reports whether b is initialized and not destroyed.
pub fn (b &BitSet) is_valid() bool {
	return b.initialized && b.words != unsafe { nil } && b.universe_bits > 0 && b.word_count > 0
}

// universe returns the fixed universe size in bits (0 if uninitialized).
pub fn (b &BitSet) universe() int {
	return if b.is_valid() { b.universe_bits } else { 0 }
}

// set sets bit at index to 1.
pub fn (mut b BitSet) set(index int) ! {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if index < 0 || index >= b.universe_bits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'bitset index out of bounds')
	}
	w := index >> 6
	bit := u64(1) << u64(index & 63)
	unsafe {
		b.words[w] |= bit
	}
}

// clear_bit clears bit at index to 0.
pub fn (mut b BitSet) clear_bit(index int) ! {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if index < 0 || index >= b.universe_bits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'bitset index out of bounds')
	}
	w := index >> 6
	bit := u64(1) << u64(index & 63)
	unsafe {
		b.words[w] &= ~bit
	}
}

// toggle flips bit at index.
pub fn (mut b BitSet) toggle(index int) ! {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if index < 0 || index >= b.universe_bits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'bitset index out of bounds')
	}
	w := index >> 6
	bit := u64(1) << u64(index & 63)
	unsafe {
		b.words[w] ^= bit
	}
}

// test reports whether bit at index is 1.
pub fn (b &BitSet) test(index int) !bool {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if index < 0 || index >= b.universe_bits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'bitset index out of bounds')
	}
	w := index >> 6
	bit := u64(1) << u64(index & 63)
	return unsafe { (b.words[w] & bit) != 0 }
}

// count returns the exact popcount across all words.
pub fn (b &BitSet) count() int {
	if !b.is_valid() {
		return 0
	}
	mut total := 0
	for i in 0 .. b.word_count {
		total += bits.ones_count_64(unsafe { b.words[i] })
	}
	return total
}

// intersection returns a new BitSet containing b & other.
pub fn (b &BitSet) intersection(other &BitSet) !BitSet {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	mut out := new_bit_set(b.universe_bits)!
	for i in 0 .. b.word_count {
		unsafe {
			out.words[i] = b.words[i] & other.words[i]
		}
	}
	unsafe {
		out.words[out.word_count - 1] &= tail_mask(out.universe_bits)
	}
	return out
}

// union_with returns a new BitSet containing b | other.
pub fn (b &BitSet) union_with(other &BitSet) !BitSet {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	mut out := new_bit_set(b.universe_bits)!
	for i in 0 .. b.word_count {
		unsafe {
			out.words[i] = b.words[i] | other.words[i]
		}
	}
	unsafe {
		out.words[out.word_count - 1] &= tail_mask(out.universe_bits)
	}
	return out
}

// difference returns a new BitSet containing b \ other.
pub fn (b &BitSet) difference(other &BitSet) !BitSet {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	mut out := new_bit_set(b.universe_bits)!
	for i in 0 .. b.word_count {
		unsafe {
			out.words[i] = b.words[i] & ~other.words[i]
		}
	}
	unsafe {
		out.words[out.word_count - 1] &= tail_mask(out.universe_bits)
	}
	return out
}

// symmetric_difference returns a new BitSet containing b ^ other.
pub fn (b &BitSet) symmetric_difference(other &BitSet) !BitSet {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	mut out := new_bit_set(b.universe_bits)!
	for i in 0 .. b.word_count {
		unsafe {
			out.words[i] = b.words[i] ^ other.words[i]
		}
	}
	unsafe {
		out.words[out.word_count - 1] &= tail_mask(out.universe_bits)
	}
	return out
}

// intersection_into writes b & other into out with 0 allocations.
pub fn (b &BitSet) intersection_into(other &BitSet, mut out BitSet) ! {
	if !b.is_valid() || !other.is_valid() || !out.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits || b.universe_bits != out.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	for i in 0 .. b.word_count {
		unsafe {
			out.words[i] = b.words[i] & other.words[i]
		}
	}
	unsafe {
		out.words[out.word_count - 1] &= tail_mask(out.universe_bits)
	}
}

// equals reports whether b and other have the same universe and identical bits.
pub fn (b &BitSet) equals(other &BitSet) bool {
	if !b.is_valid() || !other.is_valid() {
		return false
	}
	if b.universe_bits != other.universe_bits {
		return false
	}
	for i in 0 .. b.word_count {
		if unsafe { b.words[i] != other.words[i] } {
			return false
		}
	}
	return true
}

// is_subset_of reports whether every set bit in b is also set in other.
pub fn (b &BitSet) is_subset_of(other &BitSet) !bool {
	if !b.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	if b.universe_bits != other.universe_bits {
		return errors.new_literal(err_universe_mismatch, .invalid_input, 'bitset universe mismatch')
	}
	for i in 0 .. b.word_count {
		if unsafe { (b.words[i] & ~other.words[i]) != 0 } {
			return false
		}
	}
	return true
}

// iter returns a non-owning ascending iterator over set bit indices.
pub fn (b &BitSet) iter() BitSetIter {
	if !b.is_valid() {
		return BitSetIter{}
	}
	return BitSetIter{
		words:         b.words
		word_count:    b.word_count
		universe_bits: b.universe_bits
		word_idx:      0
		cur_word:      unsafe { b.words[0] }
	}
}

// next returns the next ascending set bit index, or none when exhausted.
pub fn (mut it BitSetIter) next() ?int {
	if it.words == unsafe { nil } || it.word_idx >= it.word_count {
		return none
	}
	for it.cur_word == 0 {
		it.word_idx++
		if it.word_idx >= it.word_count {
			return none
		}
		it.cur_word = unsafe { it.words[it.word_idx] }
	}
	tz := bits.trailing_zeros_64(it.cur_word)
	it.cur_word &= it.cur_word - 1
	idx := (it.word_idx << 6) + tz
	if idx >= it.universe_bits {
		return none
	}
	return idx
}

// clear resets all bits to 0 without freeing backing storage.
pub fn (mut b BitSet) clear() {
	if !b.is_valid() {
		return
	}
	for i in 0 .. b.word_count {
		unsafe {
			b.words[i] = 0
		}
	}
}

// destroy frees backing storage idempotently.
pub fn (mut b BitSet) destroy() {
	if b.words != unsafe { nil } {
		unsafe { free(b.words) }
		b.words = unsafe { nil }
	}
	b.word_count = 0
	b.universe_bits = 0
	b.initialized = false
}

// ============================================================================
// Roaring-Style Compressed 32-Bit Bitmap
// ============================================================================

enum ContainerKind {
	array_kind
	bitmap_kind
}

struct RoaringContainer {
mut:
	key       u16
	kind      ContainerKind
	card      int
	arr_data  &u16 = unsafe { nil }
	arr_cap   int
	bits_data &u64 = unsafe { nil }
}

// BitmapConfig configures a Roaring-style Bitmap.
pub struct BitmapConfig {
pub:
	max_containers int
}

// Bitmap is a Roaring-style compressed set of u32 integers.
// Enforces the canonical representation invariant at all times:
// - cardinality <= 4096 -> sorted u16 array container
// - cardinality > 4096  -> 1024-word dense bitmap container
// - cardinality == 0    -> container removed immediately
// Single owner; call destroy() idempotently under -gc none.
pub struct Bitmap {
mut:
	containers     &RoaringContainer = unsafe { nil }
	len            int
	cap            int
	max_containers int
	initialized    bool
}

// BitmapIter is a non-owning ascending iterator over u32 elements of a Bitmap.
// Captures only raw container metadata (never &Bitmap); has no destroy() method.
pub struct BitmapIter {
mut:
	containers      &RoaringContainer = unsafe { nil }
	container_count int
	c_idx           int
	arr_idx         int
	word_idx        int
	cur_word        u64
}

// new_bitmap constructs an empty Bitmap with 1 <= cfg.max_containers <= 65536.
pub fn new_bitmap(cfg BitmapConfig) !Bitmap {
	if cfg.max_containers <= 0 || cfg.max_containers > max_bitmap_containers {
		return errors.new_literal(err_invalid_config, .invalid_input, 'bitmap max_containers must be in 1..65536')
	}
	return Bitmap{
		containers:     unsafe { nil }
		len:            0
		cap:            0
		max_containers: cfg.max_containers
		initialized:    true
	}
}

// is_valid reports whether bm is initialized and not destroyed.
pub fn (bm &Bitmap) is_valid() bool {
	return bm.initialized && bm.max_containers > 0
}

fn container_destroy(mut c RoaringContainer) {
	if c.arr_data != unsafe { nil } {
		unsafe { free(c.arr_data) }
		c.arr_data = unsafe { nil }
	}
	if c.bits_data != unsafe { nil } {
		unsafe { free(c.bits_data) }
		c.bits_data = unsafe { nil }
	}
	c.arr_cap = 0
	c.card = 0
}

fn new_array_container_single(key u16, lo u16) !RoaringContainer {
	init_cap := 4
	arr := alloc_zeroed[u16](init_cap, 'array container allocation failed')!
	unsafe {
		arr[0] = lo
	}
	return RoaringContainer{
		key:      key
		kind:     .array_kind
		card:     1
		arr_data: arr
		arr_cap:  init_cap
	}
}

fn new_array_container_from_buf(key u16, src &u16, count int) !RoaringContainer {
	arr := alloc_zeroed[u16](count, 'array container allocation failed')!
	for i in 0 .. count {
		unsafe {
			arr[i] = src[i]
		}
	}
	return RoaringContainer{
		key:      key
		kind:     .array_kind
		card:     count
		arr_data: arr
		arr_cap:  count
	}
}

fn new_bitmap_container_zero(key u16) !RoaringContainer {
	bits_ptr := alloc_zeroed[u64](bitmap_words_per_container, 'bitmap container allocation failed')!
	return RoaringContainer{
		key:       key
		kind:      .bitmap_kind
		card:      0
		bits_data: bits_ptr
	}
}

fn clone_container(c &RoaringContainer) !RoaringContainer {
	if c.kind == .array_kind {
		return new_array_container_from_buf(c.key, c.arr_data, c.card)
	}
	mut out := new_bitmap_container_zero(c.key)!
	for i in 0 .. bitmap_words_per_container {
		unsafe {
			out.bits_data[i] = c.bits_data[i]
		}
	}
	out.card = c.card
	return out
}

fn array_binary_search(arr &u16, len int, target u16) (bool, int) {
	mut lo := 0
	mut hi := len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		v := unsafe { arr[mid] }
		if v == target {
			return true, mid
		}
		if v < target {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return false, lo
}

fn container_contains(c &RoaringContainer, lo u16) bool {
	if c.kind == .array_kind {
		found, _ := array_binary_search(c.arr_data, c.card, lo)
		return found
	}
	w := int(lo >> 6)
	bit := u64(1) << u64(lo & 63)
	return unsafe { (c.bits_data[w] & bit) != 0 }
}

fn container_add(mut c RoaringContainer, lo u16) !bool {
	if c.kind == .array_kind {
		found, pos := array_binary_search(c.arr_data, c.card, lo)
		if found {
			return false
		}
		if c.card == roaring_array_max_card {
			// Promote array container (4096) -> dense bitmap container (4097).
			bits_ptr := alloc_zeroed[u64](bitmap_words_per_container, 'bitmap container promotion failed')!
			for i in 0 .. c.card {
				val := unsafe { c.arr_data[i] }
				unsafe {
					bits_ptr[int(val >> 6)] |= u64(1) << u64(val & 63)
				}
			}
			unsafe {
				bits_ptr[int(lo >> 6)] |= u64(1) << u64(lo & 63)
				free(c.arr_data)
			}
			c.arr_data = unsafe { nil }
			c.arr_cap = 0
			c.bits_data = bits_ptr
			c.kind = .bitmap_kind
			c.card = roaring_array_max_card + 1
			return true
		}
		if c.card == c.arr_cap {
			mut new_cap := c.arr_cap * 2
			if new_cap > roaring_array_max_card {
				new_cap = roaring_array_max_card
			}
			new_arr := alloc_zeroed[u16](new_cap, 'array container resize failed')!
			for i in 0 .. pos {
				unsafe {
					new_arr[i] = c.arr_data[i]
				}
			}
			unsafe {
				new_arr[pos] = lo
			}
			for i in pos .. c.card {
				unsafe {
					new_arr[i + 1] = c.arr_data[i]
				}
			}
			unsafe {
				free(c.arr_data)
			}
			c.arr_data = new_arr
			c.arr_cap = new_cap
			c.card++
			return true
		}
		for i := c.card; i > pos; i-- {
			unsafe {
				c.arr_data[i] = c.arr_data[i - 1]
			}
		}
		unsafe {
			c.arr_data[pos] = lo
		}
		c.card++
		return true
	}
	w := int(lo >> 6)
	bit := u64(1) << u64(lo & 63)
	if unsafe { (c.bits_data[w] & bit) != 0 } {
		return false
	}
	unsafe {
		c.bits_data[w] |= bit
	}
	c.card++
	return true
}

fn extract_bitmap_to_array(bits_ptr &u64, expected_card int) !&u16 {
	arr := alloc_zeroed[u16](expected_card, 'array container demotion failed')!
	mut idx := 0
	for w in 0 .. bitmap_words_per_container {
		mut word := unsafe { bits_ptr[w] }
		for word != 0 {
			tz := bits.trailing_zeros_64(word)
			unsafe {
				arr[idx] = u16((w << 6) + tz)
			}
			idx++
			word &= word - 1
		}
	}
	return arr
}

fn container_remove(mut c RoaringContainer, lo u16) !bool {
	if c.kind == .array_kind {
		found, pos := array_binary_search(c.arr_data, c.card, lo)
		if !found {
			return false
		}
		for i := pos; i + 1 < c.card; i++ {
			unsafe {
				c.arr_data[i] = c.arr_data[i + 1]
			}
		}
		c.card--
		return true
	}
	w := int(lo >> 6)
	bit := u64(1) << u64(lo & 63)
	if unsafe { (c.bits_data[w] & bit) == 0 } {
		return false
	}
	if c.card == roaring_array_max_card + 1 {
		// Demote bitmap container (4097) -> sorted array container (4096).
		unsafe {
			c.bits_data[w] &= ~bit
		}
		arr := extract_bitmap_to_array(c.bits_data, roaring_array_max_card) or {
			// Roll back bit clear on allocation failure.
			unsafe {
				c.bits_data[w] |= bit
			}
			return err
		}
		unsafe {
			free(c.bits_data)
		}
		c.bits_data = unsafe { nil }
		c.arr_data = arr
		c.arr_cap = roaring_array_max_card
		c.kind = .array_kind
		c.card = roaring_array_max_card
		return true
	}
	unsafe {
		c.bits_data[w] &= ~bit
	}
	c.card--
	return true
}

fn (bm &Bitmap) find_container(key u16) (bool, int) {
	mut lo := 0
	mut hi := bm.len
	for lo < hi {
		mid := lo + (hi - lo) / 2
		k := unsafe { bm.containers[mid].key }
		if k == key {
			return true, mid
		}
		if k < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return false, lo
}

fn (mut bm Bitmap) ensure_container_cap(needed int) ! {
	if needed <= bm.cap {
		return
	}
	mut new_cap := if bm.cap == 0 { 4 } else { bm.cap * 2 }
	if new_cap < needed {
		new_cap = needed
	}
	if new_cap > bm.max_containers {
		new_cap = bm.max_containers
	}
	new_ptr := alloc_zeroed[RoaringContainer](new_cap, 'bitmap container array allocation failed')!
	if bm.containers != unsafe { nil } {
		for i in 0 .. bm.len {
			unsafe {
				new_ptr[i] = bm.containers[i]
			}
		}
		unsafe {
			free(bm.containers)
		}
	}
	bm.containers = new_ptr
	bm.cap = new_cap
}

fn (mut bm Bitmap) append_container(c RoaringContainer) ! {
	if bm.len >= bm.max_containers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'bitmap max_containers limit exceeded')
	}
	bm.ensure_container_cap(bm.len + 1)!
	unsafe {
		bm.containers[bm.len] = c
	}
	bm.len++
}

// add inserts id into bm. Returns true if newly inserted, false if already present.
// Fails with err_limit_exceeded if adding a new container would exceed max_containers.
pub fn (mut bm Bitmap) add(id u32) !bool {
	if !bm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitmap')
	}
	key := u16(id >> 16)
	lo := u16(id & 0xffff)
	found, pos := bm.find_container(key)
	if found {
		return container_add(mut unsafe { &bm.containers[pos] }, lo)
	}
	if bm.len >= bm.max_containers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'bitmap max_containers limit exceeded')
	}
	bm.ensure_container_cap(bm.len + 1)!
	c := new_array_container_single(key, lo)!
	for i := bm.len; i > pos; i-- {
		unsafe {
			bm.containers[i] = bm.containers[i - 1]
		}
	}
	unsafe {
		bm.containers[pos] = c
	}
	bm.len++
	return true
}

// remove deletes id from bm. Returns true if removed, false if absent.
// Demotes bitmap containers at <= 4096 and removes empty containers immediately.
pub fn (mut bm Bitmap) remove(id u32) !bool {
	if !bm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitmap')
	}
	key := u16(id >> 16)
	lo := u16(id & 0xffff)
	found, pos := bm.find_container(key)
	if !found {
		return false
	}
	removed := container_remove(mut unsafe { &bm.containers[pos] }, lo)!
	if !removed {
		return false
	}
	if unsafe { bm.containers[pos].card == 0 } {
		container_destroy(mut unsafe { &bm.containers[pos] })
		for i := pos; i + 1 < bm.len; i++ {
			unsafe {
				bm.containers[i] = bm.containers[i + 1]
			}
		}
		bm.len--
		unsafe {
			bm.containers[bm.len] = RoaringContainer{}
		}
	}
	return true
}

// contains reports whether id is present in bm.
pub fn (bm &Bitmap) contains(id u32) bool {
	if !bm.is_valid() {
		return false
	}
	key := u16(id >> 16)
	lo := u16(id & 0xffff)
	found, pos := bm.find_container(key)
	if !found {
		return false
	}
	return container_contains(unsafe { &bm.containers[pos] }, lo)
}

// cardinality returns the total number of elements stored in bm.
pub fn (bm &Bitmap) cardinality() u64 {
	if !bm.is_valid() {
		return 0
	}
	mut total := u64(0)
	for i in 0 .. bm.len {
		total += u64(unsafe { bm.containers[i].card })
	}
	return total
}

// container_count returns the number of active non-empty containers in bm.
pub fn (bm &Bitmap) container_count() int {
	return if bm.is_valid() { bm.len } else { 0 }
}

// is_canonical verifies that bm satisfies the Roaring canonical representation invariant.
pub fn (bm &Bitmap) is_canonical() bool {
	if !bm.is_valid() {
		return false
	}
	if bm.len > bm.max_containers {
		return false
	}
	for i in 0 .. bm.len {
		c := unsafe { &bm.containers[i] }
		if i > 0 && unsafe { bm.containers[i - 1].key >= c.key } {
			return false
		}
		if c.card <= 0 {
			return false
		}
		if c.card <= roaring_array_max_card {
			if c.kind != .array_kind || c.arr_data == unsafe { nil }
				|| c.bits_data != unsafe { nil } || c.arr_cap < c.card {
				return false
			}
			for j := 1; j < c.card; j++ {
				if unsafe { c.arr_data[j - 1] >= c.arr_data[j] } {
					return false
				}
			}
		} else {
			if c.kind != .bitmap_kind || c.bits_data == unsafe { nil }
				|| c.arr_data != unsafe { nil } {
				return false
			}
			mut pop := 0
			for w in 0 .. bitmap_words_per_container {
				pop += bits.ones_count_64(unsafe { c.bits_data[w] })
			}
			if pop != c.card {
				return false
			}
		}
	}
	return true
}

const gallop_ratio_threshold = 16

fn gallop_lower_bound_u16(ptr &u16, start int, len int, target u16) int {
	if start >= len {
		return len
	}
	if unsafe { ptr[start] } >= target {
		return start
	}
	mut lo := start
	mut step := 1
	mut hi := len
	for {
		rem := len - lo
		if step >= rem {
			hi = len
			break
		}
		probe := lo + step
		if unsafe { ptr[probe] } < target {
			lo = probe
			next_rem := len - lo
			if step <= next_rem >> 1 {
				step <<= 1
			} else {
				step = next_rem
			}
		} else {
			hi = probe
			break
		}
	}
	mut l := lo + 1
	mut r := hi
	for l < r {
		mid := l + (r - l) / 2
		if unsafe { ptr[mid] } < target {
			l = mid + 1
		} else {
			r = mid
		}
	}
	return l
}

fn intersect_sorted_u16_into(a &u16, a_len int, b &u16, b_len int, dst &u16) int {
	if a_len <= 0 || b_len <= 0 {
		return 0
	}
	small := if a_len <= b_len { a } else { b }
	small_len := if a_len <= b_len { a_len } else { b_len }
	large := if a_len <= b_len { b } else { a }
	large_len := if a_len <= b_len { b_len } else { a_len }
	mut n := 0
	if large_len / small_len >= gallop_ratio_threshold {
		mut ib := 0
		for ia := 0; ia < small_len && ib < large_len; ia++ {
			target := unsafe { small[ia] }
			ib = gallop_lower_bound_u16(large, ib, large_len, target)
			if ib < large_len && unsafe { large[ib] } == target {
				unsafe {
					dst[n] = target
				}
				n++
				ib++
			}
		}
		return n
	}
	mut ia := 0
	mut ib := 0
	for ia < small_len && ib < large_len {
		va := unsafe { small[ia] }
		vb := unsafe { large[ib] }
		if va == vb {
			unsafe {
				dst[n] = va
			}
			n++
			ia++
			ib++
		} else if va < vb {
			ia++
		} else {
			ib++
		}
	}
	return n
}

fn gallop_lower_bound_containers(arr &RoaringContainer, start int, len int, target u16) int {
	if start >= len {
		return len
	}
	if unsafe { arr[start].key } >= target {
		return start
	}
	mut lo := start
	mut step := 1
	mut hi := len
	for {
		rem := len - lo
		if step >= rem {
			hi = len
			break
		}
		probe := lo + step
		if unsafe { arr[probe].key } < target {
			lo = probe
			next_rem := len - lo
			if step <= next_rem >> 1 {
				step <<= 1
			} else {
				step = next_rem
			}
		} else {
			hi = probe
			break
		}
	}
	mut l := lo + 1
	mut r := hi
	for l < r {
		mid := l + (r - l) / 2
		if unsafe { arr[mid].key } < target {
			l = mid + 1
		} else {
			r = mid
		}
	}
	return l
}

fn intersect_containers(a &RoaringContainer, b &RoaringContainer) !(bool, RoaringContainer) {
	if a.kind == .array_kind && b.kind == .array_kind {
		max_len := if a.card < b.card { a.card } else { b.card }
		tmp := alloc_zeroed[u16](max_len, 'array intersection allocation failed')!
		n := intersect_sorted_u16_into(a.arr_data, a.card, b.arr_data, b.card, tmp)
		if n == 0 {
			unsafe { free(tmp) }
			return false, RoaringContainer{}
		}
		c := new_array_container_from_buf(a.key, tmp, n) or {
			unsafe { free(tmp) }
			return err
		}
		unsafe { free(tmp) }
		return true, c
	}
	if a.kind == .array_kind && b.kind == .bitmap_kind {
		tmp := alloc_zeroed[u16](a.card, 'array-bitmap intersection allocation failed')!
		mut n := 0
		for i in 0 .. a.card {
			v := unsafe { a.arr_data[i] }
			if container_contains(b, v) {
				unsafe {
					tmp[n] = v
				}
				n++
			}
		}
		if n == 0 {
			unsafe { free(tmp) }
			return false, RoaringContainer{}
		}
		c := new_array_container_from_buf(a.key, tmp, n) or {
			unsafe { free(tmp) }
			return err
		}
		unsafe { free(tmp) }
		return true, c
	}
	if a.kind == .bitmap_kind && b.kind == .array_kind {
		return intersect_containers(b, a)
	}
	// Both bitmap_kind.
	mut out := new_bitmap_container_zero(a.key)!
	mut pop := 0
	for w in 0 .. bitmap_words_per_container {
		word := unsafe { a.bits_data[w] & b.bits_data[w] }
		unsafe {
			out.bits_data[w] = word
		}
		pop += bits.ones_count_64(word)
	}
	if pop == 0 {
		container_destroy(mut out)
		return false, RoaringContainer{}
	}
	if pop <= roaring_array_max_card {
		arr := extract_bitmap_to_array(out.bits_data, pop) or {
			container_destroy(mut out)
			return err
		}
		container_destroy(mut out)
		return true, RoaringContainer{
			key:      a.key
			kind:     .array_kind
			card:     pop
			arr_data: arr
			arr_cap:  pop
		}
	}
	out.card = pop
	return true, out
}

fn union_containers(a &RoaringContainer, b &RoaringContainer) !RoaringContainer {
	if a.kind == .array_kind && b.kind == .array_kind {
		max_len := a.card + b.card
		tmp := alloc_zeroed[u16](max_len, 'array union allocation failed')!
		mut ia := 0
		mut ib := 0
		mut n := 0
		for ia < a.card && ib < b.card {
			va := unsafe { a.arr_data[ia] }
			vb := unsafe { b.arr_data[ib] }
			if va == vb {
				unsafe {
					tmp[n] = va
				}
				n++
				ia++
				ib++
			} else if va < vb {
				unsafe {
					tmp[n] = va
				}
				n++
				ia++
			} else {
				unsafe {
					tmp[n] = vb
				}
				n++
				ib++
			}
		}
		for ia < a.card {
			unsafe {
				tmp[n] = a.arr_data[ia]
			}
			n++
			ia++
		}
		for ib < b.card {
			unsafe {
				tmp[n] = b.arr_data[ib]
			}
			n++
			ib++
		}
		if n <= roaring_array_max_card {
			c := new_array_container_from_buf(a.key, tmp, n) or {
				unsafe { free(tmp) }
				return err
			}
			unsafe { free(tmp) }
			return c
		}
		mut out := new_bitmap_container_zero(a.key) or {
			unsafe { free(tmp) }
			return err
		}
		for i in 0 .. n {
			v := unsafe { tmp[i] }
			unsafe {
				out.bits_data[int(v >> 6)] |= u64(1) << u64(v & 63)
			}
		}
		out.card = n
		unsafe { free(tmp) }
		return out
	}
	if a.kind == .bitmap_kind && b.kind == .array_kind {
		mut out := clone_container(a)!
		for i in 0 .. b.card {
			v := unsafe { b.arr_data[i] }
			w := int(v >> 6)
			bit := u64(1) << u64(v & 63)
			if unsafe { (out.bits_data[w] & bit) == 0 } {
				unsafe {
					out.bits_data[w] |= bit
				}
				out.card++
			}
		}
		return out
	}
	if a.kind == .array_kind && b.kind == .bitmap_kind {
		return union_containers(b, a)
	}
	// Both bitmap_kind.
	mut out := new_bitmap_container_zero(a.key)!
	mut pop := 0
	for w in 0 .. bitmap_words_per_container {
		word := unsafe { a.bits_data[w] | b.bits_data[w] }
		unsafe {
			out.bits_data[w] = word
		}
		pop += bits.ones_count_64(word)
	}
	out.card = pop
	return out
}

fn diff_containers(a &RoaringContainer, b &RoaringContainer) !(bool, RoaringContainer) {
	if a.kind == .array_kind && b.kind == .array_kind {
		tmp := alloc_zeroed[u16](a.card, 'array diff allocation failed')!
		mut ia := 0
		mut ib := 0
		mut n := 0
		for ia < a.card && ib < b.card {
			va := unsafe { a.arr_data[ia] }
			vb := unsafe { b.arr_data[ib] }
			if va < vb {
				unsafe {
					tmp[n] = va
				}
				n++
				ia++
			} else if va == vb {
				ia++
				ib++
			} else {
				ib++
			}
		}
		for ia < a.card {
			unsafe {
				tmp[n] = a.arr_data[ia]
			}
			n++
			ia++
		}
		if n == 0 {
			unsafe { free(tmp) }
			return false, RoaringContainer{}
		}
		c := new_array_container_from_buf(a.key, tmp, n) or {
			unsafe { free(tmp) }
			return err
		}
		unsafe { free(tmp) }
		return true, c
	}
	if a.kind == .array_kind && b.kind == .bitmap_kind {
		tmp := alloc_zeroed[u16](a.card, 'array-bitmap diff allocation failed')!
		mut n := 0
		for i in 0 .. a.card {
			v := unsafe { a.arr_data[i] }
			if !container_contains(b, v) {
				unsafe {
					tmp[n] = v
				}
				n++
			}
		}
		if n == 0 {
			unsafe { free(tmp) }
			return false, RoaringContainer{}
		}
		c := new_array_container_from_buf(a.key, tmp, n) or {
			unsafe { free(tmp) }
			return err
		}
		unsafe { free(tmp) }
		return true, c
	}
	if a.kind == .bitmap_kind && b.kind == .array_kind {
		mut out := clone_container(a)!
		for i in 0 .. b.card {
			v := unsafe { b.arr_data[i] }
			w := int(v >> 6)
			bit := u64(1) << u64(v & 63)
			if unsafe { (out.bits_data[w] & bit) != 0 } {
				unsafe {
					out.bits_data[w] &= ~bit
				}
				out.card--
			}
		}
		if out.card == 0 {
			container_destroy(mut out)
			return false, RoaringContainer{}
		}
		if out.card <= roaring_array_max_card {
			arr := extract_bitmap_to_array(out.bits_data, out.card) or {
				container_destroy(mut out)
				return err
			}
			card := out.card
			container_destroy(mut out)
			return true, RoaringContainer{
				key:      a.key
				kind:     .array_kind
				card:     card
				arr_data: arr
				arr_cap:  card
			}
		}
		return true, out
	}
	// Both bitmap_kind.
	mut out := new_bitmap_container_zero(a.key)!
	mut pop := 0
	for w in 0 .. bitmap_words_per_container {
		word := unsafe { a.bits_data[w] & ~b.bits_data[w] }
		unsafe {
			out.bits_data[w] = word
		}
		pop += bits.ones_count_64(word)
	}
	if pop == 0 {
		container_destroy(mut out)
		return false, RoaringContainer{}
	}
	if pop <= roaring_array_max_card {
		arr := extract_bitmap_to_array(out.bits_data, pop) or {
			container_destroy(mut out)
			return err
		}
		container_destroy(mut out)
		return true, RoaringContainer{
			key:      a.key
			kind:     .array_kind
			card:     pop
			arr_data: arr
			arr_cap:  pop
		}
	}
	out.card = pop
	return true, out
}

// intersection returns a new canonical Bitmap containing bm & other.
pub fn (bm &Bitmap) intersection(other &Bitmap) !Bitmap {
	if !bm.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitmap')
	}
	mut out := new_bitmap(BitmapConfig{ max_containers: bm.max_containers })!
	mut ok := false
	defer {
		if !ok {
			out.destroy()
		}
	}
	if bm.len > 0 && other.len > 0 {
		small_arr := if bm.len <= other.len { bm.containers } else { other.containers }
		small_len := if bm.len <= other.len { bm.len } else { other.len }
		large_arr := if bm.len <= other.len { other.containers } else { bm.containers }
		large_len := if bm.len <= other.len { other.len } else { bm.len }
		if large_len / small_len >= gallop_ratio_threshold {
			mut ib := 0
			for ia := 0; ia < small_len && ib < large_len; ia++ {
				ca := unsafe { &small_arr[ia] }
				ib = gallop_lower_bound_containers(large_arr, ib, large_len, ca.key)
				if ib < large_len {
					cb := unsafe { &large_arr[ib] }
					if cb.key == ca.key {
						non_empty, mut c := intersect_containers(ca, cb)!
						if non_empty {
							out.append_container(c) or {
								container_destroy(mut c)
								return err
							}
						}
						ib++
					}
				}
			}
		} else {
			mut ia := 0
			mut ib := 0
			for ia < small_len && ib < large_len {
				ca := unsafe { &small_arr[ia] }
				cb := unsafe { &large_arr[ib] }
				if ca.key == cb.key {
					non_empty, mut c := intersect_containers(ca, cb)!
					if non_empty {
						out.append_container(c) or {
							container_destroy(mut c)
							return err
						}
					}
					ia++
					ib++
				} else if ca.key < cb.key {
					ia++
				} else {
					ib++
				}
			}
		}
	}
	ok = true
	return out
}

// union_with returns a new canonical Bitmap containing bm | other.
// Fails atomically with err_limit_exceeded if result exceeds bm.max_containers.
pub fn (bm &Bitmap) union_with(other &Bitmap) !Bitmap {
	if !bm.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitmap')
	}
	mut out := new_bitmap(BitmapConfig{ max_containers: bm.max_containers })!
	mut ok := false
	defer {
		if !ok {
			out.destroy()
		}
	}
	mut ia := 0
	mut ib := 0
	for ia < bm.len && ib < other.len {
		ca := unsafe { &bm.containers[ia] }
		cb := unsafe { &other.containers[ib] }
		if ca.key == cb.key {
			mut c := union_containers(ca, cb)!
			out.append_container(c) or {
				container_destroy(mut c)
				return err
			}
			ia++
			ib++
		} else if ca.key < cb.key {
			mut c := clone_container(ca)!
			out.append_container(c) or {
				container_destroy(mut c)
				return err
			}
			ia++
		} else {
			mut c := clone_container(cb)!
			out.append_container(c) or {
				container_destroy(mut c)
				return err
			}
			ib++
		}
	}
	for ia < bm.len {
		ca := unsafe { &bm.containers[ia] }
		mut c := clone_container(ca)!
		out.append_container(c) or {
			container_destroy(mut c)
			return err
		}
		ia++
	}
	for ib < other.len {
		cb := unsafe { &other.containers[ib] }
		mut c := clone_container(cb)!
		out.append_container(c) or {
			container_destroy(mut c)
			return err
		}
		ib++
	}
	ok = true
	return out
}

// difference returns a new canonical Bitmap containing bm \ other.
pub fn (bm &Bitmap) difference(other &Bitmap) !Bitmap {
	if !bm.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitmap')
	}
	mut out := new_bitmap(BitmapConfig{ max_containers: bm.max_containers })!
	mut ok := false
	defer {
		if !ok {
			out.destroy()
		}
	}
	mut ia := 0
	mut ib := 0
	for ia < bm.len && ib < other.len {
		ca := unsafe { &bm.containers[ia] }
		cb := unsafe { &other.containers[ib] }
		if ca.key == cb.key {
			non_empty, mut c := diff_containers(ca, cb)!
			if non_empty {
				out.append_container(c) or {
					container_destroy(mut c)
					return err
				}
			}
			ia++
			ib++
		} else if ca.key < cb.key {
			mut c := clone_container(ca)!
			out.append_container(c) or {
				container_destroy(mut c)
				return err
			}
			ia++
		} else {
			ib++
		}
	}
	for ia < bm.len {
		ca := unsafe { &bm.containers[ia] }
		mut c := clone_container(ca)!
		out.append_container(c) or {
			container_destroy(mut c)
			return err
		}
		ia++
	}
	ok = true
	return out
}

// equals reports whether bm and other contain the exact same set of u32 elements.
pub fn (bm &Bitmap) equals(other &Bitmap) bool {
	if !bm.is_valid() || !other.is_valid() {
		return false
	}
	if bm.len != other.len {
		return false
	}
	for i in 0 .. bm.len {
		ca := unsafe { &bm.containers[i] }
		cb := unsafe { &other.containers[i] }
		if ca.key != cb.key || ca.card != cb.card || ca.kind != cb.kind {
			return false
		}
		if ca.kind == .array_kind {
			for j in 0 .. ca.card {
				if unsafe { ca.arr_data[j] != cb.arr_data[j] } {
					return false
				}
			}
		} else {
			for w in 0 .. bitmap_words_per_container {
				if unsafe { ca.bits_data[w] != cb.bits_data[w] } {
					return false
				}
			}
		}
	}
	return true
}

// iter returns a non-owning ascending iterator over u32 elements of bm.
pub fn (bm &Bitmap) iter() BitmapIter {
	if !bm.is_valid() || bm.len == 0 {
		return BitmapIter{}
	}
	c0 := unsafe { &bm.containers[0] }
	mut w0 := u64(0)
	if c0.kind == .bitmap_kind {
		w0 = unsafe { c0.bits_data[0] }
	}
	return BitmapIter{
		containers:      bm.containers
		container_count: bm.len
		c_idx:           0
		arr_idx:         0
		word_idx:        0
		cur_word:        w0
	}
}

// next returns the next ascending u32 element, or none when exhausted.
pub fn (mut it BitmapIter) next() ?u32 {
	if it.containers == unsafe { nil } {
		return none
	}
	for it.c_idx < it.container_count {
		c := unsafe { &it.containers[it.c_idx] }
		prefix := u32(c.key) << 16
		if c.kind == .array_kind {
			if it.arr_idx < c.card {
				lo := unsafe { c.arr_data[it.arr_idx] }
				it.arr_idx++
				return prefix | u32(lo)
			}
		} else {
			for it.cur_word == 0 {
				it.word_idx++
				if it.word_idx >= bitmap_words_per_container {
					break
				}
				it.cur_word = unsafe { c.bits_data[it.word_idx] }
			}
			if it.word_idx < bitmap_words_per_container && it.cur_word != 0 {
				tz := bits.trailing_zeros_64(it.cur_word)
				it.cur_word &= it.cur_word - 1
				lo := u32((it.word_idx << 6) + tz)
				return prefix | lo
			}
		}
		it.c_idx++
		if it.c_idx < it.container_count {
			next_c := unsafe { &it.containers[it.c_idx] }
			it.arr_idx = 0
			it.word_idx = 0
			it.cur_word = if next_c.kind == .bitmap_kind {
				unsafe { next_c.bits_data[0] }
			} else {
				u64(0)
			}
		}
	}
	return none
}

// clear removes all containers and frees their storage while keeping bm valid.
pub fn (mut bm Bitmap) clear() {
	if !bm.is_valid() {
		return
	}
	for i in 0 .. bm.len {
		container_destroy(mut unsafe { &bm.containers[i] })
	}
	bm.len = 0
}

// destroy frees all container storage and backing array idempotently.
pub fn (mut bm Bitmap) destroy() {
	if bm.containers != unsafe { nil } {
		for i in 0 .. bm.len {
			container_destroy(mut unsafe { &bm.containers[i] })
		}
		unsafe { free(bm.containers) }
		bm.containers = unsafe { nil }
	}
	bm.len = 0
	bm.cap = 0
	bm.max_containers = 0
	bm.initialized = false
}

// ============================================================================
// RankIndex & SelectIndex (Owned Immutable Prefix-Popcount Indexes)
// ============================================================================

// RankIndex is an owned immutable O(1) rank index over a cloned BitSet snapshot.
// Destroying or mutating the source BitSet never invalidates RankIndex.
// Single owner; call destroy() idempotently under -gc none.
pub struct RankIndex {
mut:
	universe_bits int
	word_count    int
	total         int
	words         &u64 = unsafe { nil }
	prefix        &int = unsafe { nil }
	initialized   bool
}

// SelectIndex is an owned immutable O(log W) select index over a cloned BitSet snapshot.
// Destroying or mutating the source BitSet never invalidates SelectIndex.
// Single owner; call destroy() idempotently under -gc none.
pub struct SelectIndex {
mut:
	universe_bits int
	word_count    int
	total         int
	words         &u64 = unsafe { nil }
	prefix        &int = unsafe { nil }
	initialized   bool
}

fn clone_words_and_prefix(bs &BitSet) !(&u64, &int, int) {
	wbytes := memory.checked_mul_u64(u64(bs.word_count), u64(sizeof(u64))) or {
		return translate_mem_error(err)
	}
	pbytes := memory.checked_mul_u64(u64(bs.word_count + 1), u64(sizeof(int))) or {
		return translate_mem_error(err)
	}
	if wbytes > u64(max_int) || pbytes > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'index size arithmetic overflow')
	}
	wptr := unsafe { &u64(vcalloc(int(wbytes))) }
	if wptr == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'index words allocation failed')
	}
	pptr := unsafe { &int(vcalloc(int(pbytes))) }
	if pptr == unsafe { nil } {
		unsafe { free(wptr) }
		return errors.new_literal(err_invalid_config, .invalid_input, 'index prefix allocation failed')
	}
	mut running := 0
	unsafe {
		pptr[0] = 0
	}
	for i in 0 .. bs.word_count {
		w := unsafe { bs.words[i] }
		unsafe {
			wptr[i] = w
		}
		running += bits.ones_count_64(w)
		unsafe {
			pptr[i + 1] = running
		}
	}
	return wptr, pptr, running
}

// new_rank_index constructs an owned RankIndex by cloning bs's words and prefix popcounts.
pub fn new_rank_index(bs &BitSet) !RankIndex {
	if !bs.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	wptr, pptr, total := clone_words_and_prefix(bs)!
	return RankIndex{
		universe_bits: bs.universe_bits
		word_count:    bs.word_count
		total:         total
		words:         wptr
		prefix:        pptr
		initialized:   true
	}
}

// is_valid reports whether r is initialized and not destroyed.
pub fn (r &RankIndex) is_valid() bool {
	return r.initialized && r.words != unsafe { nil } && r.prefix != unsafe { nil }
}

// universe returns the indexed universe size in bits (0 if uninitialized).
pub fn (r &RankIndex) universe() int {
	return if r.is_valid() { r.universe_bits } else { 0 }
}

// total_ones returns the total number of set bits in the indexed snapshot.
pub fn (r &RankIndex) total_ones() int {
	return if r.is_valid() { r.total } else { 0 }
}

// rank returns the count of set bits strictly in [0, i) for 0 <= i <= universe.
// Fails with err_out_of_bounds if i < 0 || i > universe.
pub fn (r &RankIndex) rank(i int) !int {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rank index')
	}
	if i < 0 || i > r.universe_bits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'rank index out of bounds')
	}
	if i == r.universe_bits {
		return r.total
	}
	w := i >> 6
	bit := i & 63
	mut count := unsafe { r.prefix[w] }
	if bit > 0 {
		mask := (u64(1) << u64(bit)) - 1
		count += bits.ones_count_64(unsafe { r.words[w] } & mask)
	}
	return count
}

// destroy frees RankIndex backing buffers idempotently.
pub fn (mut r RankIndex) destroy() {
	if r.words != unsafe { nil } {
		unsafe { free(r.words) }
		r.words = unsafe { nil }
	}
	if r.prefix != unsafe { nil } {
		unsafe { free(r.prefix) }
		r.prefix = unsafe { nil }
	}
	r.word_count = 0
	r.universe_bits = 0
	r.total = 0
	r.initialized = false
}

// new_select_index constructs an owned SelectIndex by cloning bs's words and prefix popcounts.
pub fn new_select_index(bs &BitSet) !SelectIndex {
	if !bs.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized bitset')
	}
	wptr, pptr, total := clone_words_and_prefix(bs)!
	return SelectIndex{
		universe_bits: bs.universe_bits
		word_count:    bs.word_count
		total:         total
		words:         wptr
		prefix:        pptr
		initialized:   true
	}
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &SelectIndex) is_valid() bool {
	return s.initialized && s.words != unsafe { nil } && s.prefix != unsafe { nil }
}

// universe returns the indexed universe size in bits (0 if uninitialized).
pub fn (s &SelectIndex) universe() int {
	return if s.is_valid() { s.universe_bits } else { 0 }
}

// total_ones returns the total number of set bits in the indexed snapshot.
pub fn (s &SelectIndex) total_ones() int {
	return if s.is_valid() { s.total } else { 0 }
}

// total_zeros returns the total number of unset bits in the indexed snapshot.
pub fn (s &SelectIndex) total_zeros() int {
	return if s.is_valid() { s.universe_bits - s.total } else { 0 }
}

// select returns the 0-based bit index of the k-th set bit, or none if k < 0 || k >= total_ones.
pub fn (s &SelectIndex) select(k int) ?int {
	if !s.is_valid() || k < 0 || k >= s.total {
		return none
	}
	mut lo := 0
	mut hi := s.word_count - 1
	for lo < hi {
		mid := lo + (hi - lo + 1) / 2
		if unsafe { s.prefix[mid] } <= k {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	mut rem := k - unsafe { s.prefix[lo] }
	mut word := unsafe { s.words[lo] }
	for rem > 0 {
		word &= word - 1
		rem--
	}
	tz := bits.trailing_zeros_64(word)
	return lo * 64 + tz
}

// select_zero returns the 0-based bit index of the k-th unset bit, or none if k < 0 || k >= total_zeros.
pub fn (s &SelectIndex) select_zero(k int) ?int {
	if !s.is_valid() || k < 0 || k >= s.universe_bits - s.total {
		return none
	}
	mut lo := 0
	mut hi := s.word_count - 1
	for lo < hi {
		mid := lo + (hi - lo + 1) / 2
		zeros_before := mid * 64 - unsafe { s.prefix[mid] }
		if zeros_before <= k {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	mut rem := k - (lo * 64 - unsafe { s.prefix[lo] })
	mut word := ~unsafe { s.words[lo] }
	if lo == s.word_count - 1 {
		rem_bits := s.universe_bits & 63
		if rem_bits != 0 {
			word &= (u64(1) << u64(rem_bits)) - 1
		}
	}
	for rem > 0 {
		word &= word - 1
		rem--
	}
	tz := bits.trailing_zeros_64(word)
	return lo * 64 + tz
}

// destroy frees SelectIndex backing buffers idempotently.
pub fn (mut s SelectIndex) destroy() {
	if s.words != unsafe { nil } {
		unsafe { free(s.words) }
		s.words = unsafe { nil }
	}
	if s.prefix != unsafe { nil } {
		unsafe { free(s.prefix) }
		s.prefix = unsafe { nil }
	}
	s.word_count = 0
	s.universe_bits = 0
	s.total = 0
	s.initialized = false
}
