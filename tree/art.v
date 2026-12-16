// Adaptive Radix Tree (`Art[V]`) for module `collections.tree`.
// Pure portable V implementation (Node4 / Node16 / Node48 / Node256) with
// pessimistic path compression, 8-byte inline key/prefix storage, hysteresis
// shrinking under churn, iterative teardown/removal/scanning, and zero SIMD
// headers. Runtime dependencies: `memory`, `base.errors` only.
module tree

import base.errors

const art_kind_node4 = u8(1)
const art_kind_node16 = u8(2)
const art_kind_node48 = u8(3)
const art_kind_node256 = u8(4)
const art_kind_leaf = u8(5)

// Hysteresis thresholds prevent oscillating grow/shrink migrations under churn:
// grow at 5/17/49 children; shrink at <= 3/12/37 children.
const art_shrink_256_to_48 = 37
const art_shrink_48_to_16 = 12
const art_shrink_16_to_4 = 3

// ArtConfig configures an Adaptive Radix Tree (`Art[V]`).
// All limits must be positive (fail closed with `err_invalid_config`).
pub struct ArtConfig {
pub:
	max_entries   int
	max_nodes     int
	max_key_bytes int
}

// ArtScanEntry describes a matched key/value written by `Art.prefix_scan_into`
// where the key bytes live in `key_buf[key_offset .. key_offset + key_len]`.
pub struct ArtScanEntry[V] {
pub:
	key_offset int
	key_len    int
	value      V
}

struct ArtNodeHdr {
mut:
	kind          u8
	num_children  u16
	prefix_len    int
	subtree_vals  int
	prefix_inline u64
	prefix_ext    &u8     = unsafe { nil }
	term_leaf     voidptr = unsafe { nil }
}

struct ArtNode4 {
mut:
	hdr      ArtNodeHdr
	keys     [4]u8
	children [4]voidptr
}

struct ArtNode16 {
mut:
	hdr      ArtNodeHdr
	keys     [16]u8
	children [16]voidptr
}

struct ArtNode48 {
mut:
	hdr         ArtNodeHdr
	used_mask   u64
	child_index [256]u8
	children    [48]voidptr
}

struct ArtNode256 {
mut:
	hdr      ArtNodeHdr
	children [256]voidptr
}

// ArtLeaf[V] contains zero fixed-size array fields (V 0.5.3 `vlang/v#33697` safe).
struct ArtLeaf[V] {
mut:
	kind       u8
	key_len    int
	key_inline u64
	key_ext    &u8 = unsafe { nil }
	value      V
}

struct ArtDfsFrame {
mut:
	node       voidptr = unsafe { nil }
	next_child int
}

struct ArtFrameStack {
mut:
	data &ArtDfsFrame = unsafe { nil }
	len  int
	cap  int
}

fn new_art_frame_stack(initial_cap int) !ArtFrameStack {
	cap := if initial_cap < 16 { 16 } else { initial_cap }
	buf := alloc_zeroed[ArtDfsFrame](cap, 'art dfs stack allocation failed')!
	return ArtFrameStack{
		data: buf
		len:  0
		cap:  cap
	}
}

fn (mut s ArtFrameStack) push(frame ArtDfsFrame) ! {
	if s.len >= s.cap {
		if s.cap > max_int / 2 {
			return errors.new_literal(err_overflow, .invalid_input, 'art dfs stack capacity overflow')
		}
		new_cap := s.cap * 2
		new_buf := alloc_zeroed[ArtDfsFrame](new_cap, 'art dfs stack growth failed')!
		for i in 0 .. s.len {
			unsafe {
				new_buf[i] = s.data[i]
			}
		}
		if s.data != unsafe { nil } {
			unsafe { free(s.data) }
		}
		s.data = new_buf
		s.cap = new_cap
	}
	unsafe {
		s.data[s.len] = frame
	}
	s.len++
}

fn (mut s ArtFrameStack) destroy() {
	if s.data != unsafe { nil } {
		unsafe { free(s.data) }
		s.data = unsafe { nil }
	}
	s.len = 0
	s.cap = 0
}

// Art[V] is a single-owner Adaptive Radix Tree (Node4/Node16/Node48/Node256)
// over arbitrary byte/string keys (including empty and binary keys with 0x00 bytes).
// Bounded by explicit `max_entries`, `max_nodes`, and `max_key_bytes`.
// Not thread-safe. Call `destroy()` idempotently under `-gc none`.
pub struct Art[V] {
mut:
	root          voidptr = unsafe { nil }
	count         int
	internal_cnt  int
	max_entries   int
	max_nodes     int
	max_key_bytes int
	alloc_bytes   u64
	initialized   bool
}

// new_art constructs an empty Adaptive Radix Tree with explicit bounds.
pub fn new_art[V](cfg ArtConfig) !Art[V] {
	if cfg.max_entries < 1 || cfg.max_nodes < 1 || cfg.max_key_bytes < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid art configuration')
	}
	return Art[V]{
		root:          unsafe { nil }
		count:         0
		internal_cnt:  0
		max_entries:   cfg.max_entries
		max_nodes:     cfg.max_nodes
		max_key_bytes: cfg.max_key_bytes
		alloc_bytes:   0
		initialized:   true
	}
}

@[inline]
fn art_node_kind(p voidptr) u8 {
	return unsafe { *(&u8(p)) }
}

@[inline]
fn art_node_hdr(p voidptr) &ArtNodeHdr {
	return unsafe { &ArtNodeHdr(p) }
}

@[inline]
fn art_pack_inline(src &u8, len int) u64 {
	mut v := u64(0)
	for i in 0 .. len {
		v |= u64(unsafe { src[i] }) << u64(i * 8)
	}
	return v
}

@[inline]
fn art_inline_byte(packed u64, idx int) u8 {
	return u8((packed >> u64(idx * 8)) & u64(0xff))
}

@[inline]
fn art_leaf_byte[V](leaf &ArtLeaf[V], idx int) u8 {
	if leaf.key_len <= 8 {
		return art_inline_byte(leaf.key_inline, idx)
	}
	return unsafe { leaf.key_ext[idx] }
}

@[inline]
fn art_hdr_prefix_byte(hdr &ArtNodeHdr, idx int) u8 {
	if hdr.prefix_len <= 8 {
		return art_inline_byte(hdr.prefix_inline, idx)
	}
	return unsafe { hdr.prefix_ext[idx] }
}

fn art_first_free_slot_48(used_mask u64) int {
	mut inv := (~used_mask) & ((u64(1) << 48) - 1)
	mut pos := 0
	if (inv & u64(0xffffffff)) == 0 {
		inv >>= 32
		pos += 32
	}
	if (inv & u64(0xffff)) == 0 {
		inv >>= 16
		pos += 16
	}
	if (inv & u64(0xff)) == 0 {
		inv >>= 8
		pos += 8
	}
	if (inv & u64(0xf)) == 0 {
		inv >>= 4
		pos += 4
	}
	if (inv & u64(0x3)) == 0 {
		inv >>= 2
		pos += 2
	}
	if (inv & u64(0x1)) == 0 {
		pos += 1
	}
	return pos
}

fn (mut a Art[V]) alloc_ext_bytes(src &u8, len int) !&u8 {
	if len <= 8 {
		return unsafe { &u8(nil) }
	}
	buf := alloc_zeroed[u8](len, 'art key/prefix buffer allocation failed')!
	for i in 0 .. len {
		unsafe {
			buf[i] = src[i]
		}
	}
	a.alloc_bytes += u64(len)
	return buf
}

fn (mut a Art[V]) free_ext_bytes(buf &u8, len int) {
	if buf != unsafe { nil } && len > 8 {
		unsafe { free(buf) }
		a.alloc_bytes -= u64(len)
	}
}

fn (mut a Art[V]) set_hdr_prefix(mut hdr ArtNodeHdr, src &u8, len int) ! {
	if len <= 8 {
		hdr.prefix_inline = art_pack_inline(src, len)
		hdr.prefix_ext = unsafe { nil }
		hdr.prefix_len = len
		return
	}
	ext := a.alloc_ext_bytes(src, len)!
	hdr.prefix_inline = 0
	hdr.prefix_ext = ext
	hdr.prefix_len = len
}

fn (mut a Art[V]) new_leaf(key string, val V) !&ArtLeaf[V] {
	mut l := alloc_zeroed[ArtLeaf[V]](1, 'art leaf allocation failed')!
	a.alloc_bytes += u64(sizeof(ArtLeaf[V]))
	l.kind = art_kind_leaf
	l.key_len = key.len
	l.value = val
	if key.len <= 8 {
		l.key_inline = art_pack_inline(key.str, key.len)
	} else {
		ext := a.alloc_ext_bytes(key.str, key.len) or {
			unsafe { free(l) }
			a.alloc_bytes -= u64(sizeof(ArtLeaf[V]))
			return err
		}
		l.key_ext = ext
	}
	return l
}

fn (mut a Art[V]) free_leaf(l &ArtLeaf[V]) {
	if l == unsafe { nil } {
		return
	}
	a.free_ext_bytes(l.key_ext, l.key_len)
	unsafe { free(l) }
	a.alloc_bytes -= u64(sizeof(ArtLeaf[V]))
}

fn (mut a Art[V]) alloc_n4() !&ArtNode4 {
	mut n := alloc_zeroed[ArtNode4](1, 'art node4 allocation failed')!
	n.hdr.kind = art_kind_node4
	a.internal_cnt++
	a.alloc_bytes += u64(sizeof(ArtNode4))
	return n
}

fn (mut a Art[V]) alloc_n16() !&ArtNode16 {
	mut n := alloc_zeroed[ArtNode16](1, 'art node16 allocation failed')!
	n.hdr.kind = art_kind_node16
	a.internal_cnt++
	a.alloc_bytes += u64(sizeof(ArtNode16))
	return n
}

fn (mut a Art[V]) alloc_n48() !&ArtNode48 {
	mut n := alloc_zeroed[ArtNode48](1, 'art node48 allocation failed')!
	n.hdr.kind = art_kind_node48
	a.internal_cnt++
	a.alloc_bytes += u64(sizeof(ArtNode48))
	return n
}

fn (mut a Art[V]) alloc_n256() !&ArtNode256 {
	mut n := alloc_zeroed[ArtNode256](1, 'art node256 allocation failed')!
	n.hdr.kind = art_kind_node256
	a.internal_cnt++
	a.alloc_bytes += u64(sizeof(ArtNode256))
	return n
}

fn (mut a Art[V]) free_internal_shallow(p voidptr) {
	if p == unsafe { nil } {
		return
	}
	k := art_node_kind(p)
	match k {
		art_kind_node4 {
			unsafe { free(p) }
			a.alloc_bytes -= u64(sizeof(ArtNode4))
		}
		art_kind_node16 {
			unsafe { free(p) }
			a.alloc_bytes -= u64(sizeof(ArtNode16))
		}
		art_kind_node48 {
			unsafe { free(p) }
			a.alloc_bytes -= u64(sizeof(ArtNode48))
		}
		art_kind_node256 {
			unsafe { free(p) }
			a.alloc_bytes -= u64(sizeof(ArtNode256))
		}
		else {
			return
		}
	}
	a.internal_cnt--
}

@[inline]
fn art_find_child(p voidptr, b u8) voidptr {
	k := art_node_kind(p)
	if k == art_kind_node4 {
		n := unsafe { &ArtNode4(p) }
		nc := int(n.hdr.num_children)
		for i in 0 .. nc {
			if n.keys[i] == b {
				return n.children[i]
			}
		}
		return unsafe { nil }
	} else if k == art_kind_node16 {
		n := unsafe { &ArtNode16(p) }
		mut lo := 0
		mut hi := int(n.hdr.num_children)
		for lo < hi {
			mid := (lo + hi) >> 1
			kb := n.keys[mid]
			if kb < b {
				lo = mid + 1
			} else if kb > b {
				hi = mid
			} else {
				return n.children[mid]
			}
		}
		return unsafe { nil }
	} else if k == art_kind_node48 {
		n := unsafe { &ArtNode48(p) }
		idx := n.child_index[b]
		if idx == 0 {
			return unsafe { nil }
		}
		return n.children[idx - 1]
	} else {
		n := unsafe { &ArtNode256(p) }
		return n.children[b]
	}
}

fn art_find_child_ref(p voidptr, b u8) &voidptr {
	k := art_node_kind(p)
	if k == art_kind_node4 {
		mut n := unsafe { &ArtNode4(p) }
		nc := int(n.hdr.num_children)
		for i in 0 .. nc {
			if n.keys[i] == b {
				return unsafe { &n.children[i] }
			}
		}
		return unsafe { nil }
	} else if k == art_kind_node16 {
		mut n := unsafe { &ArtNode16(p) }
		mut lo := 0
		mut hi := int(n.hdr.num_children)
		for lo < hi {
			mid := (lo + hi) >> 1
			kb := n.keys[mid]
			if kb < b {
				lo = mid + 1
			} else if kb > b {
				hi = mid
			} else {
				return unsafe { &n.children[mid] }
			}
		}
		return unsafe { nil }
	} else if k == art_kind_node48 {
		mut n := unsafe { &ArtNode48(p) }
		idx := n.child_index[b]
		if idx == 0 {
			return unsafe { nil }
		}
		return unsafe { &n.children[idx - 1] }
	} else {
		mut n := unsafe { &ArtNode256(p) }
		if n.children[b] == unsafe { nil } {
			return unsafe { nil }
		}
		return unsafe { &n.children[b] }
	}
}

@[inline]
fn art_match_prefix(hdr &ArtNodeHdr, key string, depth int) int {
	rem := key.len - depth
	limit := if hdr.prefix_len < rem { hdr.prefix_len } else { rem }
	if hdr.prefix_len <= 8 {
		packed := hdr.prefix_inline
		for i in 0 .. limit {
			if art_inline_byte(packed, i) != unsafe { key.str[depth + i] } {
				return i
			}
		}
		return limit
	}
	ext := hdr.prefix_ext
	for i in 0 .. limit {
		if unsafe { ext[i] != key.str[depth + i] } {
			return i
		}
	}
	return limit
}

@[inline]
fn art_leaf_matches[V](l &ArtLeaf[V], key string, start int) bool {
	if l.key_len != key.len {
		return false
	}
	if l.key_len <= 8 {
		packed := l.key_inline
		for i in start .. l.key_len {
			if art_inline_byte(packed, i) != unsafe { key.str[i] } {
				return false
			}
		}
		return true
	}
	ext := l.key_ext
	for i in start .. l.key_len {
		if unsafe { ext[i] != key.str[i] } {
			return false
		}
	}
	return true
}

fn (mut a Art[V]) add_child(parent_ptr voidptr, b u8, child voidptr) !voidptr {
	k := art_node_kind(parent_ptr)
	if k == art_kind_node4 {
		mut n4 := unsafe { &ArtNode4(parent_ptr) }
		nc := int(n4.hdr.num_children)
		if nc < 4 {
			mut idx := 0
			for idx < nc && n4.keys[idx] < b {
				idx++
			}
			for j := nc; j > idx; j-- {
				n4.keys[j] = n4.keys[j - 1]
				n4.children[j] = n4.children[j - 1]
			}
			n4.keys[idx] = b
			n4.children[idx] = child
			n4.hdr.num_children++
			return parent_ptr
		}
		mut n16 := a.alloc_n16()!
		n16.hdr = n4.hdr
		n16.hdr.kind = art_kind_node16
		mut idx := 0
		for idx < 4 && n4.keys[idx] < b {
			n16.keys[idx] = n4.keys[idx]
			n16.children[idx] = n4.children[idx]
			idx++
		}
		n16.keys[idx] = b
		n16.children[idx] = child
		for j := idx; j < 4; j++ {
			n16.keys[j + 1] = n4.keys[j]
			n16.children[j + 1] = n4.children[j]
		}
		n16.hdr.num_children = 5
		a.free_internal_shallow(parent_ptr)
		return voidptr(n16)
	} else if k == art_kind_node16 {
		mut n16 := unsafe { &ArtNode16(parent_ptr) }
		nc := int(n16.hdr.num_children)
		if nc < 16 {
			mut idx := 0
			for idx < nc && n16.keys[idx] < b {
				idx++
			}
			for j := nc; j > idx; j-- {
				n16.keys[j] = n16.keys[j - 1]
				n16.children[j] = n16.children[j - 1]
			}
			n16.keys[idx] = b
			n16.children[idx] = child
			n16.hdr.num_children++
			return parent_ptr
		}
		mut n48 := a.alloc_n48()!
		n48.hdr = n16.hdr
		n48.hdr.kind = art_kind_node48
		for i in 0 .. 16 {
			n48.children[i] = n16.children[i]
			n48.child_index[n16.keys[i]] = u8(i + 1)
		}
		n48.children[16] = child
		n48.child_index[b] = u8(17)
		n48.used_mask = (u64(1) << 17) - 1
		n48.hdr.num_children = 17
		a.free_internal_shallow(parent_ptr)
		return voidptr(n48)
	} else if k == art_kind_node48 {
		mut n48 := unsafe { &ArtNode48(parent_ptr) }
		nc := int(n48.hdr.num_children)
		if nc < 48 {
			free_slot := art_first_free_slot_48(n48.used_mask)
			n48.used_mask |= u64(1) << u64(free_slot)
			n48.children[free_slot] = child
			n48.child_index[b] = u8(free_slot + 1)
			n48.hdr.num_children++
			return parent_ptr
		}
		mut n256 := a.alloc_n256()!
		n256.hdr = n48.hdr
		n256.hdr.kind = art_kind_node256
		for i in 0 .. 256 {
			ci := n48.child_index[i]
			if ci != 0 {
				n256.children[i] = n48.children[ci - 1]
			}
		}
		n256.children[b] = child
		n256.hdr.num_children = 49
		a.free_internal_shallow(parent_ptr)
		return voidptr(n256)
	} else {
		mut n256 := unsafe { &ArtNode256(parent_ptr) }
		n256.children[b] = child
		n256.hdr.num_children++
		return parent_ptr
	}
}

fn (mut a Art[V]) inc_subtree_until(key string, stop_node voidptr, include_stop bool) {
	mut cur := a.root
	mut depth := 0
	for cur != unsafe { nil } {
		if art_node_kind(cur) == art_kind_leaf {
			break
		}
		if cur == stop_node {
			if include_stop {
				mut hdr := art_node_hdr(cur)
				hdr.subtree_vals++
			}
			break
		}
		mut hdr := art_node_hdr(cur)
		hdr.subtree_vals++
		depth += hdr.prefix_len
		if depth >= key.len {
			break
		}
		cur = art_find_child(cur, unsafe { key.str[depth] })
		depth++
	}
}

fn (mut a Art[V]) upsert(key string, value V, allow_overwrite bool) ! {
	if !a.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized art')
	}
	if key.len > a.max_key_bytes {
		return errors.new_literal(err_full, .limit_exceeded, 'art key exceeds max_key_bytes')
	}
	if a.root == unsafe { nil } {
		if a.count >= a.max_entries {
			return errors.new_literal(err_full, .limit_exceeded, 'art is full')
		}
		leaf := a.new_leaf(key, value)!
		a.root = voidptr(leaf)
		a.count = 1
		return
	}
	mut slot := &a.root
	mut depth := 0
	for {
		cur := unsafe { *slot }
		if art_node_kind(cur) == art_kind_leaf {
			mut l := unsafe { &ArtLeaf[V](cur) }
			if art_leaf_matches(l, key, depth) {
				if !allow_overwrite {
					return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in art')
				}
				l.value = value
				return
			}
			if a.count >= a.max_entries {
				return errors.new_literal(err_full, .limit_exceeded, 'art is full')
			}
			if a.internal_cnt >= a.max_nodes {
				return errors.new_literal(err_full, .limit_exceeded, 'art node limit exceeded')
			}
			min_len := if l.key_len < key.len { l.key_len } else { key.len }
			mut lcp := 0
			for depth + lcp < min_len {
				if art_leaf_byte(l, depth + lcp) != unsafe { key.str[depth + lcp] } {
					break
				}
				lcp++
			}
			mut n4 := a.alloc_n4()!
			if lcp > 0 {
				a.set_hdr_prefix(mut n4.hdr, unsafe { key.str + depth }, lcp) or {
					a.free_internal_shallow(voidptr(n4))
					return err
				}
			}
			new_l := a.new_leaf(key, value) or {
				a.free_ext_bytes(n4.hdr.prefix_ext, n4.hdr.prefix_len)
				a.free_internal_shallow(voidptr(n4))
				return err
			}
			n4.hdr.subtree_vals = 2
			split_pos := depth + lcp
			if split_pos == l.key_len {
				n4.hdr.term_leaf = voidptr(l)
				n4.keys[0] = unsafe { key.str[split_pos] }
				n4.children[0] = voidptr(new_l)
				n4.hdr.num_children = 1
			} else if split_pos == key.len {
				n4.hdr.term_leaf = voidptr(new_l)
				n4.keys[0] = art_leaf_byte(l, split_pos)
				n4.children[0] = voidptr(l)
				n4.hdr.num_children = 1
			} else {
				b_old := art_leaf_byte(l, split_pos)
				b_new := unsafe { key.str[split_pos] }
				if b_old < b_new {
					n4.keys[0] = b_old
					n4.children[0] = voidptr(l)
					n4.keys[1] = b_new
					n4.children[1] = voidptr(new_l)
				} else {
					n4.keys[0] = b_new
					n4.children[0] = voidptr(new_l)
					n4.keys[1] = b_old
					n4.children[1] = voidptr(l)
				}
				n4.hdr.num_children = 2
			}
			unsafe {
				*slot = voidptr(n4)
			}
			a.inc_subtree_until(key, voidptr(n4), false)
			a.count++
			return
		}
		mut hdr := art_node_hdr(cur)
		if hdr.prefix_len > 0 {
			m := art_match_prefix(hdr, key, depth)
			if m < hdr.prefix_len {
				if a.count >= a.max_entries {
					return errors.new_literal(err_full, .limit_exceeded, 'art is full')
				}
				if a.internal_cnt >= a.max_nodes {
					return errors.new_literal(err_full, .limit_exceeded, 'art node limit exceeded')
				}
				mut n4 := a.alloc_n4()!
				if m > 0 {
					a.set_hdr_prefix(mut n4.hdr, unsafe { key.str + depth }, m) or {
						a.free_internal_shallow(voidptr(n4))
						return err
					}
				}
				old_b := art_hdr_prefix_byte(hdr, m)
				old_rem := hdr.prefix_len - m - 1
				mut trimmed_ext := unsafe { &u8(nil) }
				if hdr.prefix_len > 8 && old_rem > 8 {
					trimmed_ext = a.alloc_ext_bytes(unsafe { hdr.prefix_ext + m + 1 },
						old_rem) or {
						a.free_ext_bytes(n4.hdr.prefix_ext, n4.hdr.prefix_len)
						a.free_internal_shallow(voidptr(n4))
						return err
					}
				}
				new_l := a.new_leaf(key, value) or {
					a.free_ext_bytes(trimmed_ext, old_rem)
					a.free_ext_bytes(n4.hdr.prefix_ext, n4.hdr.prefix_len)
					a.free_internal_shallow(voidptr(n4))
					return err
				}
				// All allocations succeeded; commit prefix trim and link split node atomically.
				if hdr.prefix_len <= 8 {
					hdr.prefix_inline = if old_rem > 0 {
						hdr.prefix_inline >> u64((m + 1) * 8)
					} else {
						u64(0)
					}
					hdr.prefix_len = old_rem
				} else {
					old_ext := hdr.prefix_ext
					old_len := hdr.prefix_len
					if old_rem <= 8 {
						hdr.prefix_inline = art_pack_inline(unsafe { old_ext + m + 1 },
							old_rem)
						hdr.prefix_ext = unsafe { nil }
						hdr.prefix_len = old_rem
					} else {
						hdr.prefix_ext = trimmed_ext
						hdr.prefix_inline = 0
						hdr.prefix_len = old_rem
					}
					a.free_ext_bytes(old_ext, old_len)
				}
				n4.hdr.subtree_vals = hdr.subtree_vals + 1
				if depth + m == key.len {
					n4.hdr.term_leaf = voidptr(new_l)
					n4.keys[0] = old_b
					n4.children[0] = cur
					n4.hdr.num_children = 1
				} else {
					new_b := unsafe { key.str[depth + m] }
					if old_b < new_b {
						n4.keys[0] = old_b
						n4.children[0] = cur
						n4.keys[1] = new_b
						n4.children[1] = voidptr(new_l)
					} else {
						n4.keys[0] = new_b
						n4.children[0] = voidptr(new_l)
						n4.keys[1] = old_b
						n4.children[1] = cur
					}
					n4.hdr.num_children = 2
				}
				unsafe {
					*slot = voidptr(n4)
				}
				a.inc_subtree_until(key, voidptr(n4), false)
				a.count++
				return
			}
			depth += hdr.prefix_len
		}
		if depth == key.len {
			if hdr.term_leaf != unsafe { nil } {
				if !allow_overwrite {
					return errors.new_literal(err_duplicate_key, .conflict, 'duplicate key in art')
				}
				mut tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
				tl.value = value
				return
			}
			if a.count >= a.max_entries {
				return errors.new_literal(err_full, .limit_exceeded, 'art is full')
			}
			new_l := a.new_leaf(key, value)!
			hdr.term_leaf = voidptr(new_l)
			a.inc_subtree_until(key, cur, true)
			a.count++
			return
		}
		b := unsafe { key.str[depth] }
		next_slot := art_find_child_ref(cur, b)
		if next_slot == unsafe { nil } {
			if a.count >= a.max_entries {
				return errors.new_literal(err_full, .limit_exceeded, 'art is full')
			}
			new_l := a.new_leaf(key, value)!
			new_cur := a.add_child(cur, b, voidptr(new_l)) or {
				a.free_leaf(new_l)
				return err
			}
			unsafe {
				*slot = new_cur
			}
			a.inc_subtree_until(key, new_cur, true)
			a.count++
			return
		}
		slot = next_slot
		depth++
	}
}

// insert adds key and value to a; fails atomically with err_duplicate_key or err_full.
pub fn (mut a Art[V]) insert(key string, value V) ! {
	a.upsert(key, value, false)!
}

// set upserts key and value in a; fails atomically with err_full on capacity/node/key-length limits.
pub fn (mut a Art[V]) set(key string, value V) ! {
	a.upsert(key, value, true)!
}

// get returns the value associated with key, or none.
pub fn (a &Art[V]) get(key string) ?V {
	if !a.initialized || key.len > a.max_key_bytes {
		return none
	}
	mut cur := a.root
	mut depth := 0
	for cur != unsafe { nil } {
		if art_node_kind(cur) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](cur) }
			if art_leaf_matches(l, key, depth) {
				return l.value
			}
			return none
		}
		hdr := art_node_hdr(cur)
		if hdr.prefix_len > 0 {
			if art_match_prefix(hdr, key, depth) != hdr.prefix_len {
				return none
			}
			depth += hdr.prefix_len
		}
		if depth == key.len {
			if hdr.term_leaf != unsafe { nil } {
				tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
				return tl.value
			}
			return none
		}
		cur = art_find_child(cur, unsafe { key.str[depth] })
		depth++
	}
	return none
}

// contains reports whether key exists in a.
pub fn (a &Art[V]) contains(key string) bool {
	if _ := a.get(key) {
		return true
	}
	return false
}

fn (mut a Art[V]) try_prepend_prefix_to_child(child voidptr, parent_hdr &ArtNodeHdr, edge_b u8) bool {
	if art_node_kind(child) == art_kind_leaf {
		// Leaves store their full key; no prefix update required.
		return true
	}
	mut ch := art_node_hdr(child)
	total_u64 := u64(parent_hdr.prefix_len) + u64(1) + u64(ch.prefix_len)
	if total_u64 > u64(max_int) {
		return false
	}
	total_len := int(total_u64)
	if total_len <= 8 {
		mut packed := u64(0)
		for i in 0 .. parent_hdr.prefix_len {
			packed |= u64(art_hdr_prefix_byte(parent_hdr, i)) << u64(i * 8)
		}
		packed |= u64(edge_b) << u64(parent_hdr.prefix_len * 8)
		for i in 0 .. ch.prefix_len {
			packed |= u64(art_hdr_prefix_byte(ch, i)) << u64((parent_hdr.prefix_len + 1 + i) * 8)
		}
		ch.prefix_inline = packed
		ch.prefix_len = total_len
		return true
	}
	buf := alloc_zeroed[u8](total_len, 'art merged prefix allocation failed') or {
		errors.destroy_error(err)
		return false
	}
	a.alloc_bytes += u64(total_len)
	for i in 0 .. parent_hdr.prefix_len {
		unsafe {
			buf[i] = art_hdr_prefix_byte(parent_hdr, i)
		}
	}
	unsafe {
		buf[parent_hdr.prefix_len] = edge_b
	}
	for i in 0 .. ch.prefix_len {
		unsafe {
			buf[parent_hdr.prefix_len + 1 + i] = art_hdr_prefix_byte(ch, i)
		}
	}
	a.free_ext_bytes(ch.prefix_ext, ch.prefix_len)
	ch.prefix_ext = buf
	ch.prefix_inline = 0
	ch.prefix_len = total_len
	return true
}

fn art_sole_child(p voidptr) (u8, voidptr) {
	k := art_node_kind(p)
	if k == art_kind_node4 {
		n := unsafe { &ArtNode4(p) }
		return n.keys[0], n.children[0]
	} else if k == art_kind_node16 {
		n := unsafe { &ArtNode16(p) }
		return n.keys[0], n.children[0]
	} else if k == art_kind_node48 {
		n := unsafe { &ArtNode48(p) }
		for i in 0 .. 256 {
			ci := n.child_index[i]
			if ci != 0 {
				return u8(i), n.children[ci - 1]
			}
		}
	} else {
		n := unsafe { &ArtNode256(p) }
		for i in 0 .. 256 {
			if n.children[i] != unsafe { nil } {
				return u8(i), n.children[i]
			}
		}
	}
	return u8(0), unsafe { nil }
}

// normalize_internal_node collapses any 0-child or single-child (without term_leaf)
// internal node regardless of size class (Node4/16/48/256), ensuring empty or
// redundant nodes are never stranded even if optional shrink allocations fail.
fn (mut a Art[V]) normalize_internal_node(p voidptr) voidptr {
	hdr := art_node_hdr(p)
	if hdr.num_children == 0 {
		tl := hdr.term_leaf
		a.free_ext_bytes(hdr.prefix_ext, hdr.prefix_len)
		a.free_internal_shallow(p)
		return tl
	}
	if hdr.num_children == 1 && hdr.term_leaf == unsafe { nil } {
		only_b, only_c := art_sole_child(p)
		if only_c != unsafe { nil } && a.try_prepend_prefix_to_child(only_c, hdr, only_b) {
			a.free_ext_bytes(hdr.prefix_ext, hdr.prefix_len)
			a.free_internal_shallow(p)
			return only_c
		}
	}
	return p
}

fn (mut a Art[V]) remove_child_with_shrink(parent_ptr voidptr, b u8, allow_shrink bool) voidptr {
	k := art_node_kind(parent_ptr)
	if k == art_kind_node4 {
		mut n4 := unsafe { &ArtNode4(parent_ptr) }
		nc := int(n4.hdr.num_children)
		for i in 0 .. nc {
			if n4.keys[i] == b {
				for j := i + 1; j < nc; j++ {
					n4.keys[j - 1] = n4.keys[j]
					n4.children[j - 1] = n4.children[j]
				}
				n4.children[nc - 1] = unsafe { nil }
				n4.hdr.num_children--
				break
			}
		}
		return a.normalize_internal_node(parent_ptr)
	} else if k == art_kind_node16 {
		mut n16 := unsafe { &ArtNode16(parent_ptr) }
		nc := int(n16.hdr.num_children)
		mut lo := 0
		mut hi := nc
		mut found := -1
		for lo < hi {
			mid := (lo + hi) >> 1
			if n16.keys[mid] < b {
				lo = mid + 1
			} else if n16.keys[mid] > b {
				hi = mid
			} else {
				found = mid
				break
			}
		}
		if found >= 0 {
			for j := found + 1; j < nc; j++ {
				n16.keys[j - 1] = n16.keys[j]
				n16.children[j - 1] = n16.children[j]
			}
			n16.children[nc - 1] = unsafe { nil }
			n16.hdr.num_children--
		}
		if n16.hdr.num_children == 0
			|| (n16.hdr.num_children == 1 && n16.hdr.term_leaf == unsafe { nil }) {
			return a.normalize_internal_node(parent_ptr)
		}
		if allow_shrink && int(n16.hdr.num_children) <= art_shrink_16_to_4 {
			mut n4 := a.alloc_n4() or {
				errors.destroy_error(err)
				return parent_ptr
			}
			n4.hdr = n16.hdr
			n4.hdr.kind = art_kind_node4
			rem := int(n16.hdr.num_children)
			for i in 0 .. rem {
				n4.keys[i] = n16.keys[i]
				n4.children[i] = n16.children[i]
			}
			a.free_internal_shallow(parent_ptr)
			return voidptr(n4)
		}
		return parent_ptr
	} else if k == art_kind_node48 {
		mut n48 := unsafe { &ArtNode48(parent_ptr) }
		idx := n48.child_index[b]
		if idx != 0 {
			slot := int(idx - 1)
			n48.child_index[b] = 0
			n48.children[slot] = unsafe { nil }
			n48.used_mask &= ~(u64(1) << u64(slot))
			n48.hdr.num_children--
		}
		if n48.hdr.num_children == 0
			|| (n48.hdr.num_children == 1 && n48.hdr.term_leaf == unsafe { nil }) {
			return a.normalize_internal_node(parent_ptr)
		}
		if allow_shrink && int(n48.hdr.num_children) <= art_shrink_48_to_16 {
			mut n16 := a.alloc_n16() or {
				errors.destroy_error(err)
				return parent_ptr
			}
			n16.hdr = n48.hdr
			n16.hdr.kind = art_kind_node16
			mut pos := 0
			for i in 0 .. 256 {
				ci := n48.child_index[i]
				if ci != 0 {
					n16.keys[pos] = u8(i)
					n16.children[pos] = n48.children[ci - 1]
					pos++
				}
			}
			n16.hdr.num_children = u16(pos)
			a.free_internal_shallow(parent_ptr)
			return voidptr(n16)
		}
		return parent_ptr
	} else {
		mut n256 := unsafe { &ArtNode256(parent_ptr) }
		if n256.children[b] != unsafe { nil } {
			n256.children[b] = unsafe { nil }
			if n256.hdr.num_children > 0 {
				n256.hdr.num_children--
			}
		}
		if n256.hdr.num_children == 0
			|| (n256.hdr.num_children == 1 && n256.hdr.term_leaf == unsafe { nil }) {
			return a.normalize_internal_node(parent_ptr)
		}
		if allow_shrink && int(n256.hdr.num_children) <= art_shrink_256_to_48 {
			mut n48 := a.alloc_n48() or {
				errors.destroy_error(err)
				return parent_ptr
			}
			n48.hdr = n256.hdr
			n48.hdr.kind = art_kind_node48
			mut pos := 0
			for i in 0 .. 256 {
				c := n256.children[i]
				if c != unsafe { nil } {
					n48.children[pos] = c
					n48.child_index[i] = u8(pos + 1)
					pos++
				}
			}
			n48.used_mask = (u64(1) << u64(pos)) - 1
			n48.hdr.num_children = u16(pos)
			a.free_internal_shallow(parent_ptr)
			return voidptr(n48)
		}
		return parent_ptr
	}
}

fn (mut a Art[V]) dec_subtree_until(key string, stop_node voidptr, include_stop bool) {
	mut cur := a.root
	mut depth := 0
	for cur != unsafe { nil } {
		if art_node_kind(cur) == art_kind_leaf {
			break
		}
		if cur == stop_node {
			if include_stop {
				mut hdr := art_node_hdr(cur)
				hdr.subtree_vals--
			}
			break
		}
		mut hdr := art_node_hdr(cur)
		hdr.subtree_vals--
		depth += hdr.prefix_len
		if depth >= key.len {
			break
		}
		cur = art_find_child(cur, unsafe { key.str[depth] })
		depth++
	}
}

// detach_empty_slot_along_path iteratively removes a freed child slot from its
// parent node (cascading upward if ancestors also become empty); traversal uses
// zero heap allocations, while optional shrink/prefix-merge inside
// remove_child_with_shrink falls back safely without losing keys on OOM.
fn (mut a Art[V]) detach_empty_slot_along_path(key string, start_slot &voidptr, allow_shrink bool) {
	mut target_slot := start_slot
	for target_slot != &a.root && a.root != unsafe { nil }
		&& art_node_kind(a.root) != art_kind_leaf {
		mut slot := &a.root
		mut depth := 0
		mut detached := false
		for {
			cur := unsafe { *slot }
			if cur == unsafe { nil } || art_node_kind(cur) == art_kind_leaf {
				break
			}
			hdr := art_node_hdr(cur)
			depth += hdr.prefix_len
			if depth >= key.len {
				break
			}
			b := unsafe { key.str[depth] }
			next_slot := art_find_child_ref(cur, b)
			if next_slot == unsafe { nil } {
				break
			}
			if next_slot == target_slot {
				new_cur := a.remove_child_with_shrink(cur, b, allow_shrink)
				if new_cur != unsafe { nil } || slot == &a.root {
					unsafe {
						*slot = new_cur
					}
					return
				}
				target_slot = slot
				detached = true
				break
			}
			slot = next_slot
			depth++
		}
		if !detached {
			break
		}
	}
}

fn (mut a Art[V]) remove_impl(key string, allow_shrink bool) ?V {
	if !a.initialized || a.root == unsafe { nil } || key.len > a.max_key_bytes {
		return none
	}
	// Single allocation-free descent capturing target and its immediate parent.
	mut slot := &a.root
	mut parent_slot := unsafe { &voidptr(nil) }
	mut parent_node := unsafe { nil }
	mut parent_byte := u8(0)
	mut depth := 0
	mut found_term := false
	for {
		cur := unsafe { *slot }
		if cur == unsafe { nil } {
			return none
		}
		if art_node_kind(cur) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](cur) }
			if !art_leaf_matches(l, key, depth) {
				return none
			}
			break
		}
		hdr := art_node_hdr(cur)
		if hdr.prefix_len > 0 {
			if art_match_prefix(hdr, key, depth) != hdr.prefix_len {
				return none
			}
			depth += hdr.prefix_len
		}
		if depth == key.len {
			if hdr.term_leaf == unsafe { nil } {
				return none
			}
			found_term = true
			break
		}
		b := unsafe { key.str[depth] }
		next_slot := art_find_child_ref(cur, b)
		if next_slot == unsafe { nil } {
			return none
		}
		parent_slot = slot
		parent_node = cur
		parent_byte = b
		slot = next_slot
		depth++
	}
	target := unsafe { *slot }
	// Root itself is the target leaf.
	if parent_node == unsafe { nil } && !found_term {
		l := unsafe { &ArtLeaf[V](target) }
		val := l.value
		a.free_leaf(l)
		a.root = unsafe { nil }
		a.count = 0
		return val
	}
	// Root itself is an internal node whose term_leaf matches key.
	if parent_node == unsafe { nil } && found_term {
		mut hdr := art_node_hdr(target)
		tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
		val := tl.value
		a.free_leaf(tl)
		hdr.term_leaf = unsafe { nil }
		hdr.subtree_vals--
		a.count--
		a.root = a.normalize_internal_node(target)
		return val
	}
	// Decrement subtree_vals on ancestors down to parent_node (0 allocations).
	a.dec_subtree_until(key, parent_node, true)
	if found_term {
		mut hdr := art_node_hdr(target)
		tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
		val := tl.value
		a.free_leaf(tl)
		hdr.term_leaf = unsafe { nil }
		hdr.subtree_vals--
		a.count--
		new_target := a.normalize_internal_node(target)
		if new_target != unsafe { nil } {
			unsafe {
				*slot = new_target
			}
		} else {
			new_parent := a.remove_child_with_shrink(parent_node, parent_byte, allow_shrink)
			if new_parent != unsafe { nil } || parent_slot == &a.root {
				unsafe {
					*parent_slot = new_parent
				}
			} else {
				a.detach_empty_slot_along_path(key, parent_slot, allow_shrink)
			}
		}
		return val
	}
	// Target is a leaf child of parent_node.
	l := unsafe { &ArtLeaf[V](target) }
	val := l.value
	a.free_leaf(l)
	a.count--
	new_parent := a.remove_child_with_shrink(parent_node, parent_byte, allow_shrink)
	if new_parent != unsafe { nil } || parent_slot == &a.root {
		unsafe {
			*parent_slot = new_parent
		}
	} else {
		a.detach_empty_slot_along_path(key, parent_slot, allow_shrink)
	}
	return val
}

// remove deletes key from a with zero heap allocations and zero recursion,
// collapsing redundant internal nodes and shrinking adaptive nodes with hysteresis.
pub fn (mut a Art[V]) remove(key string) ?V {
	return a.remove_impl(key, true)
}

// longest_prefix returns the longest stored prefix of key and its value, or none.
pub fn (a &Art[V]) longest_prefix(key string) ?PrefixMatch[V] {
	if !a.initialized || a.count == 0 {
		return none
	}
	mut cur := a.root
	mut depth := 0
	mut best_found := false
	mut best_len := 0
	mut best_val := V{}
	for cur != unsafe { nil } {
		if art_node_kind(cur) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](cur) }
			if l.key_len <= key.len {
				mut ok := true
				for i in depth .. l.key_len {
					if art_leaf_byte(l, i) != unsafe { key.str[i] } {
						ok = false
						break
					}
				}
				if ok {
					best_found = true
					best_len = l.key_len
					best_val = l.value
				}
			}
			break
		}
		hdr := art_node_hdr(cur)
		if hdr.prefix_len > 0 {
			if art_match_prefix(hdr, key, depth) != hdr.prefix_len {
				break
			}
			depth += hdr.prefix_len
		}
		if hdr.term_leaf != unsafe { nil } {
			tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
			best_found = true
			best_len = depth
			best_val = tl.value
		}
		if depth == key.len {
			break
		}
		cur = art_find_child(cur, unsafe { key.str[depth] })
		depth++
	}
	if best_found {
		return PrefixMatch[V]{
			matched_len: best_len
			value:       best_val
		}
	}
	return none
}

fn (a &Art[V]) find_prefix_subtree(prefix string) voidptr {
	mut cur := a.root
	mut depth := 0
	for cur != unsafe { nil } {
		if art_node_kind(cur) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](cur) }
			if l.key_len < prefix.len {
				return unsafe { nil }
			}
			for i in depth .. prefix.len {
				if art_leaf_byte(l, i) != unsafe { prefix.str[i] } {
					return unsafe { nil }
				}
			}
			return cur
		}
		hdr := art_node_hdr(cur)
		if hdr.prefix_len > 0 {
			m := art_match_prefix(hdr, prefix, depth)
			if m < hdr.prefix_len {
				if depth + m == prefix.len {
					return cur
				}
				return unsafe { nil }
			}
			depth += hdr.prefix_len
		}
		if depth == prefix.len {
			return cur
		}
		cur = art_find_child(cur, unsafe { prefix.str[depth] })
		depth++
	}
	return unsafe { nil }
}

// prefix_count returns the number of stored keys starting with prefix.
pub fn (a &Art[V]) prefix_count(prefix string) int {
	if !a.initialized || a.count == 0 {
		return 0
	}
	sub := a.find_prefix_subtree(prefix)
	if sub == unsafe { nil } {
		return 0
	}
	if art_node_kind(sub) == art_kind_leaf {
		return 1
	}
	return art_node_hdr(sub).subtree_vals
}

fn art_next_ordered_child(node voidptr, start_idx int) (voidptr, int) {
	k := art_node_kind(node)
	if k == art_kind_node4 {
		n := unsafe { &ArtNode4(node) }
		if start_idx < int(n.hdr.num_children) {
			return n.children[start_idx], start_idx + 1
		}
		return unsafe { nil }, int(n.hdr.num_children)
	} else if k == art_kind_node16 {
		n := unsafe { &ArtNode16(node) }
		if start_idx < int(n.hdr.num_children) {
			return n.children[start_idx], start_idx + 1
		}
		return unsafe { nil }, int(n.hdr.num_children)
	} else if k == art_kind_node48 {
		n := unsafe { &ArtNode48(node) }
		for i := start_idx; i < 256; i++ {
			ci := n.child_index[i]
			if ci != 0 {
				return n.children[ci - 1], i + 1
			}
		}
		return unsafe { nil }, 256
	} else {
		n := unsafe { &ArtNode256(node) }
		for i := start_idx; i < 256; i++ {
			if n.children[i] != unsafe { nil } {
				return n.children[i], i + 1
			}
		}
		return unsafe { nil }, 256
	}
}

fn (a &Art[V]) subtree_key_bytes_with_stack(sub voidptr, mut stack ArtFrameStack) !int {
	if sub == unsafe { nil } {
		return 0
	}
	if art_node_kind(sub) == art_kind_leaf {
		return unsafe { &ArtLeaf[V](sub) }.key_len
	}
	stack.len = 0
	stack.push(ArtDfsFrame{
		node:       sub
		next_child: -1
	})!
	mut total := u64(0)
	for stack.len > 0 {
		mut frame := unsafe { &stack.data[stack.len - 1] }
		if frame.next_child == -1 {
			frame.next_child = 0
			hdr := art_node_hdr(frame.node)
			if hdr.term_leaf != unsafe { nil } {
				tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
				if total > u64(max_int) - u64(tl.key_len) {
					return errors.new_literal(err_overflow, .invalid_input, 'prefix key bytes overflow')
				}
				total += u64(tl.key_len)
			}
			continue
		}
		child, next_idx := art_next_ordered_child(frame.node, frame.next_child)
		frame.next_child = next_idx
		if child == unsafe { nil } {
			stack.len--
			continue
		}
		if art_node_kind(child) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](child) }
			if total > u64(max_int) - u64(l.key_len) {
				return errors.new_literal(err_overflow, .invalid_input, 'prefix key bytes overflow')
			}
			total += u64(l.key_len)
		} else {
			stack.push(ArtDfsFrame{
				node:       child
				next_child: -1
			})!
		}
	}
	return int(total)
}

// prefix_key_bytes returns the total byte length of all stored keys starting with prefix.
pub fn (a &Art[V]) prefix_key_bytes(prefix string) !int {
	if !a.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized art')
	}
	if a.count == 0 {
		return 0
	}
	sub := a.find_prefix_subtree(prefix)
	if sub == unsafe { nil } {
		return 0
	}
	if art_node_kind(sub) == art_kind_leaf {
		return unsafe { &ArtLeaf[V](sub) }.key_len
	}
	mut stack := new_art_frame_stack(64)!
	defer {
		stack.destroy()
	}
	return a.subtree_key_bytes_with_stack(sub, mut stack)!
}

fn copy_leaf_key_into[V](l &ArtLeaf[V], mut key_buf []u8, key_off int) {
	if l.key_len <= 8 {
		packed := l.key_inline
		for i in 0 .. l.key_len {
			key_buf[key_off + i] = art_inline_byte(packed, i)
		}
		return
	}
	ext := l.key_ext
	for i in 0 .. l.key_len {
		key_buf[key_off + i] = unsafe { ext[i] }
	}
}

// prefix_scan_into writes all entries whose key starts with `prefix` in exact
// ascending lexicographical byte order into `out[0..n]` and copies their raw
// key bytes into `key_buf` (referenced via `ArtScanEntry.key_offset`/`key_len`).
// Preflight-allocates the full traversal stack and validates both buffer lengths
// before writing; fails atomically leaving `out` and `key_buf` untouched on any error.
pub fn (a &Art[V]) prefix_scan_into(prefix string, mut out []ArtScanEntry[V], mut key_buf []u8) !int {
	if !a.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized art')
	}
	if a.count == 0 {
		return 0
	}
	sub := a.find_prefix_subtree(prefix)
	if sub == unsafe { nil } {
		return 0
	}
	if art_node_kind(sub) == art_kind_leaf {
		l := unsafe { &ArtLeaf[V](sub) }
		if out.len < 1 {
			return errors.new_literal(err_buffer_too_small, .invalid_input, 'output slice too small for prefix_scan_into')
		}
		if key_buf.len < l.key_len {
			return errors.new_literal(err_buffer_too_small, .invalid_input, 'key buffer too small for prefix_scan_into')
		}
		copy_leaf_key_into(l, mut key_buf, 0)
		out[0] = ArtScanEntry[V]{
			key_offset: 0
			key_len:    l.key_len
			value:      l.value
		}
		return 1
	}
	match_count := art_node_hdr(sub).subtree_vals
	if out.len < match_count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output slice too small for prefix_scan_into')
	}
	// Allocate and grow the DFS stack during preflight so the write pass performs
	// zero heap allocations and cannot fail after modifying caller buffers.
	mut stack := new_art_frame_stack(64)!
	defer {
		stack.destroy()
	}
	need_bytes := a.subtree_key_bytes_with_stack(sub, mut stack)!
	if key_buf.len < need_bytes {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'key buffer too small for prefix_scan_into')
	}
	stack.len = 0
	unsafe {
		stack.data[0] = ArtDfsFrame{
			node:       sub
			next_child: -1
		}
	}
	stack.len = 1
	mut written := 0
	mut key_off := 0
	for stack.len > 0 {
		mut frame := unsafe { &stack.data[stack.len - 1] }
		if frame.next_child == -1 {
			frame.next_child = 0
			hdr := art_node_hdr(frame.node)
			if hdr.term_leaf != unsafe { nil } {
				tl := unsafe { &ArtLeaf[V](hdr.term_leaf) }
				copy_leaf_key_into(tl, mut key_buf, key_off)
				out[written] = ArtScanEntry[V]{
					key_offset: key_off
					key_len:    tl.key_len
					value:      tl.value
				}
				key_off += tl.key_len
				written++
			}
			continue
		}
		child, next_idx := art_next_ordered_child(frame.node, frame.next_child)
		frame.next_child = next_idx
		if child == unsafe { nil } {
			stack.len--
			continue
		}
		if art_node_kind(child) == art_kind_leaf {
			l := unsafe { &ArtLeaf[V](child) }
			copy_leaf_key_into(l, mut key_buf, key_off)
			out[written] = ArtScanEntry[V]{
				key_offset: key_off
				key_len:    l.key_len
				value:      l.value
			}
			key_off += l.key_len
			written++
		} else {
			unsafe {
				stack.data[stack.len] = ArtDfsFrame{
					node:       child
					next_child: -1
				}
			}
			stack.len++
		}
	}
	return written
}

// destroy_subtree destroys every node and leaf reachable from root using
// allocation-free, recursion-free pointer reversal: on first entry to each
// internal node, its term_leaf and prefix_ext are freed immediately so
// hdr.term_leaf stores the parent backlink and hdr.prefix_len stores the child cursor.
fn (mut a Art[V]) destroy_subtree(root voidptr) {
	if root == unsafe { nil } {
		return
	}
	if art_node_kind(root) == art_kind_leaf {
		a.free_leaf(unsafe { &ArtLeaf[V](root) })
		return
	}
	mut cur := root
	mut r_hdr := art_node_hdr(cur)
	if r_hdr.term_leaf != unsafe { nil } {
		a.free_leaf(unsafe { &ArtLeaf[V](r_hdr.term_leaf) })
	}
	r_hdr.term_leaf = unsafe { nil }
	a.free_ext_bytes(r_hdr.prefix_ext, r_hdr.prefix_len)
	r_hdr.prefix_ext = unsafe { nil }
	r_hdr.prefix_len = 0
	for cur != unsafe { nil } {
		mut hdr := art_node_hdr(cur)
		child, next_idx := art_next_ordered_child(cur, hdr.prefix_len)
		hdr.prefix_len = next_idx
		if child == unsafe { nil } {
			parent := hdr.term_leaf
			a.free_internal_shallow(cur)
			cur = parent
			continue
		}
		if art_node_kind(child) == art_kind_leaf {
			a.free_leaf(unsafe { &ArtLeaf[V](child) })
		} else {
			mut ch := art_node_hdr(child)
			if ch.term_leaf != unsafe { nil } {
				a.free_leaf(unsafe { &ArtLeaf[V](ch.term_leaf) })
			}
			ch.term_leaf = cur
			a.free_ext_bytes(ch.prefix_ext, ch.prefix_len)
			ch.prefix_ext = unsafe { nil }
			ch.prefix_len = 0
			cur = child
		}
	}
}

// len returns the number of keys stored in a.
pub fn (a &Art[V]) len() int {
	return if a.initialized { a.count } else { 0 }
}

// node_count returns the current number of live internal ART nodes.
pub fn (a &Art[V]) node_count() int {
	return if a.initialized { a.internal_cnt } else { 0 }
}

// byte_len returns the exact heap bytes owned by a's live nodes and key/prefix buffers.
pub fn (a &Art[V]) byte_len() u64 {
	return if a.initialized { a.alloc_bytes } else { u64(0) }
}

// is_empty reports whether a holds zero keys.
pub fn (a &Art[V]) is_empty() bool {
	return a.len() == 0
}

// clear removes all keys and internal nodes while keeping a initialized.
pub fn (mut a Art[V]) clear() {
	if !a.initialized {
		return
	}
	a.destroy_subtree(a.root)
	a.root = unsafe { nil }
	a.count = 0
}

// destroy frees all nodes and buffers owned by a; idempotent under `-gc none`.
pub fn (mut a Art[V]) destroy() {
	if a.root != unsafe { nil } {
		a.destroy_subtree(a.root)
		a.root = unsafe { nil }
	}
	a.count = 0
	a.internal_cnt = 0
	a.alloc_bytes = 0
	a.initialized = false
}
