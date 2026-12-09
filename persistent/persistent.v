// Module persistent provides immutable structurally shared collections with
// intrusive atomic reference counting (`sync.stdatomic`) for `-gc none`:
// `PersistentMap[K, V]`, `PersistentVector[T]`, `PersistentSet[T]`, and
// freeze-once `TransientMap[K, V]` / `TransientVector[T]` batch builders.
// Runtime dependencies: `collections.hash`, `base.errors`, `sync.stdatomic`.
module persistent

import collections.hash
import base.errors
import sync.stdatomic

// Local stable error codes for module persistent (20900..20999).
pub const err_invalid_config = 20901
pub const err_uninitialized = 20902
pub const err_limit_exceeded = 20903
pub const err_out_of_bounds = 20904
pub const err_empty = 20905
pub const err_frozen = 20906

const hamt_bits = 5
const hamt_mask = u64(0x1f)
const vec_branch = 32
const vec_mask = 31

struct EditIdCounter {
mut:
	next u64 = 1
}

const edit_id_counter = EditIdCounter{}

fn next_edit_id() !u64 {
	ptr := unsafe { &u64(&edit_id_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == max_u64 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'transient edit id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

fn popcount32(x u32) int {
	mut v := x
	v = v - ((v >> 1) & u32(0x55555555))
	v = (v & u32(0x33333333)) + ((v >> 2) & u32(0x33333333))
	v = (v + (v >> 4)) & u32(0x0f0f0f0f)
	return int((v * u32(0x01010101)) >> 24)
}

fn hamt_frag(h u64, shift int) u32 {
	return u32((h >> u64(shift)) & hamt_mask)
}

fn hamt_bit(frag u32) u32 {
	return u32(1) << frag
}

fn hamt_index(bitmap u32, bit u32) int {
	return popcount32(bitmap & (bit - u32(1)))
}

// ============================================================================
// PersistentMap[K, V] & TransientMap[K, V] (32-way HAMT)
// ============================================================================

enum HamtKind {
	leaf
	collision
	branch
}

struct HamtEntry[K, V] {
mut:
	key K
	val V
}

struct HamtChildSlot[K, V] {
mut:
	ptr &HamtNode[K, V] = unsafe { nil }
}

struct HamtNode[K, V] {
mut:
	ref_count u64
	edit_id   u64
	kind      HamtKind
	hash      u64
	key       K
	val       V
	bitmap    u32
	len       int
	entries   &HamtEntry[K, V]     = unsafe { nil }
	children  &HamtChildSlot[K, V] = unsafe { nil }
}

fn retain_hamt[K, V](node &HamtNode[K, V]) {
	if node == unsafe { nil } {
		return
	}
	mut n := unsafe { &HamtNode[K, V](node) }
	stdatomic.add_u64(&n.ref_count, 1)
}

fn free_hamt_node[K, V](mut n HamtNode[K, V]) {
	if n.kind == .collision {
		if n.entries != unsafe { nil } {
			unsafe { free(n.entries) }
			n.entries = unsafe { nil }
		}
	} else if n.kind == .branch {
		if n.children != unsafe { nil } {
			for i in 0 .. n.len {
				c := unsafe { n.children[i].ptr }
				if c != unsafe { nil } {
					release_hamt[K, V](c)
				}
			}
			unsafe { free(n.children) }
			n.children = unsafe { nil }
		}
	}
	unsafe { free(n) }
}

fn release_hamt[K, V](node &HamtNode[K, V]) {
	if node == unsafe { nil } {
		return
	}
	mut n := unsafe { &HamtNode[K, V](node) }
	if stdatomic.sub_u64(&n.ref_count, 1) == 0 {
		free_hamt_node[K, V](mut n)
	}
}

fn new_hamt_leaf[K, V](h u64, key K, val V, edit_id u64) &HamtNode[K, V] {
	return &HamtNode[K, V]{
		ref_count: 1
		edit_id:   edit_id
		kind:      .leaf
		hash:      h
		key:       key
		val:       val
	}
}

fn alloc_hamt_entries[K, V](count int) &HamtEntry[K, V] {
	if count <= 0 {
		panic('persistent: invalid hamt entry allocation count')
	}
	total_bytes := u64(count) * u64(sizeof(HamtEntry[K, V]))
	if total_bytes > u64(max_int) {
		panic('persistent: hamt entry allocation size overflow')
	}
	ptr := unsafe { &HamtEntry[K, V](vcalloc(int(total_bytes))) }
	if ptr == unsafe { nil } {
		panic('persistent: hamt entry allocation failed')
	}
	return ptr
}

fn alloc_hamt_children[K, V](count int) &HamtChildSlot[K, V] {
	if count <= 0 {
		panic('persistent: invalid hamt children allocation count')
	}
	total_bytes := u64(count) * u64(sizeof(HamtChildSlot[K, V]))
	if total_bytes > u64(max_int) {
		panic('persistent: hamt children allocation size overflow')
	}
	ptr := unsafe { &HamtChildSlot[K, V](vcalloc(int(total_bytes))) }
	if ptr == unsafe { nil } {
		panic('persistent: hamt children allocation failed')
	}
	return ptr
}

fn new_hamt_collision[K, V](h u64, entries &HamtEntry[K, V], len int, edit_id u64) &HamtNode[K, V] {
	return &HamtNode[K, V]{
		ref_count: 1
		edit_id:   edit_id
		kind:      .collision
		hash:      h
		len:       len
		entries:   entries
	}
}

fn new_hamt_branch[K, V](bitmap u32, children &HamtChildSlot[K, V], len int, edit_id u64) &HamtNode[K, V] {
	return &HamtNode[K, V]{
		ref_count: 1
		edit_id:   edit_id
		kind:      .branch
		bitmap:    bitmap
		len:       len
		children:  children
	}
}

fn hamt_get[K, V](node &HamtNode[K, V], h u64, key K, shift int, eq_fn hash.EqFn[K]) ?V {
	mut cur := unsafe { &HamtNode[K, V](node) }
	mut s := shift
	for cur != unsafe { nil } {
		match cur.kind {
			.leaf {
				if cur.hash == h && eq_fn(cur.key, key) {
					return cur.val
				}
				return none
			}
			.collision {
				if cur.hash != h {
					return none
				}
				for i in 0 .. cur.len {
					e := unsafe { cur.entries[i] }
					if eq_fn(e.key, key) {
						return e.val
					}
				}
				return none
			}
			.branch {
				bit := hamt_bit(hamt_frag(h, s))
				if (cur.bitmap & bit) == 0 {
					return none
				}
				idx := hamt_index(cur.bitmap, bit)
				cur = unsafe { cur.children[idx].ptr }
				s += hamt_bits
			}
		}
	}
	return none
}

// PersistentMapConfig configures a PersistentMap[K, V] or PersistentSet[T].
pub struct PersistentMapConfig {
pub:
	max_entries int
	seed        hash.HashSeed
}

// PersistentMap[K, V] is an immutable 32-way bitmap-compressed HAMT snapshot.
pub struct PersistentMap[K, V] {
mut:
	initialized bool
	max_entries int
	count       int
	builder     hash.HashBuilder
	hash_fn     hash.HasherFn[K] = unsafe { nil }
	eq_fn       hash.EqFn[K]     = unsafe { nil }
	root        &HamtNode[K, V]  = unsafe { nil }
}

// new_map constructs an empty PersistentMap[K, V] with explicit max_entries and hash/eq functions.
pub fn new_map[K, V](cfg PersistentMapConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !PersistentMap[K, V] {
	if cfg.max_entries < 1 || hash_fn == unsafe { nil } || eq_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_entries must be >= 1 and hash_fn/eq_fn must be non-nil')
	}
	return PersistentMap[K, V]{
		initialized: true
		max_entries: cfg.max_entries
		count:       0
		builder:     hash.new_hash_builder(cfg.seed)
		hash_fn:     hash_fn
		eq_fn:       eq_fn
		root:        unsafe { nil }
	}
}

fn (m &PersistentMap[K, V]) hash_key(key K) u64 {
	return m.hash_fn(m.builder, key)
}

fn hamt_merge_leaves[K, V](leaf_a &HamtNode[K, V], a_owned bool, h_b u64, key_b K, val_b V, shift int, edit_id u64) &HamtNode[K, V] {
	if shift >= 64 {
		mut entries := alloc_hamt_entries[K, V](2)
		unsafe {
			entries[0] = HamtEntry[K, V]{
				key: leaf_a.key
				val: leaf_a.val
			}
			entries[1] = HamtEntry[K, V]{
				key: key_b
				val: val_b
			}
		}
		if a_owned {
			release_hamt[K, V](leaf_a)
		}
		return new_hamt_collision[K, V](h_b, entries, 2, edit_id)
	}
	fa := hamt_frag(leaf_a.hash, shift)
	fb := hamt_frag(h_b, shift)
	if fa == fb {
		sub := hamt_merge_leaves[K, V](leaf_a, a_owned, h_b, key_b, val_b, shift + hamt_bits,
			edit_id)
		mut children := alloc_hamt_children[K, V](1)
		unsafe {
			children[0].ptr = sub
		}
		return new_hamt_branch[K, V](hamt_bit(fa), children, 1, edit_id)
	}
	if !a_owned {
		retain_hamt[K, V](leaf_a)
	}
	leaf_b := new_hamt_leaf[K, V](h_b, key_b, val_b, edit_id)
	mut children := alloc_hamt_children[K, V](2)
	if fa < fb {
		unsafe {
			children[0].ptr = leaf_a
			children[1].ptr = leaf_b
		}
	} else {
		unsafe {
			children[0].ptr = leaf_b
			children[1].ptr = leaf_a
		}
	}
	return new_hamt_branch[K, V](hamt_bit(fa) | hamt_bit(fb), children, 2, edit_id)
}

fn hamt_merge_collision_and_leaf[K, V](col &HamtNode[K, V], col_owned bool, h_b u64, key_b K, val_b V, shift int, edit_id u64) &HamtNode[K, V] {
	fa := hamt_frag(col.hash, shift)
	fb := hamt_frag(h_b, shift)
	if fa == fb && shift < 64 {
		sub := hamt_merge_collision_and_leaf[K, V](col, col_owned, h_b, key_b, val_b,
			shift + hamt_bits, edit_id)
		mut children := alloc_hamt_children[K, V](1)
		unsafe {
			children[0].ptr = sub
		}
		return new_hamt_branch[K, V](hamt_bit(fa), children, 1, edit_id)
	}
	if !col_owned {
		retain_hamt[K, V](col)
	}
	leaf_b := new_hamt_leaf[K, V](h_b, key_b, val_b, edit_id)
	mut children := alloc_hamt_children[K, V](2)
	if fa < fb {
		unsafe {
			children[0].ptr = col
			children[1].ptr = leaf_b
		}
	} else {
		unsafe {
			children[0].ptr = leaf_b
			children[1].ptr = col
		}
	}
	return new_hamt_branch[K, V](hamt_bit(fa) | hamt_bit(fb), children, 2, edit_id)
}

fn hamt_assoc_persistent[K, V](node &HamtNode[K, V], h u64, key K, val V, shift int, eq_fn hash.EqFn[K]) (&HamtNode[K, V], bool) {
	if node == unsafe { nil } {
		return new_hamt_leaf[K, V](h, key, val, 0), true
	}
	match node.kind {
		.leaf {
			if node.hash == h && eq_fn(node.key, key) {
				return new_hamt_leaf[K, V](h, key, val, 0), false
			}
			return hamt_merge_leaves[K, V](node, false, h, key, val, shift, 0), true
		}
		.collision {
			if node.hash != h {
				return hamt_merge_collision_and_leaf[K, V](node, false, h, key, val, shift,
					0), true
			}
			for i in 0 .. node.len {
				e := unsafe { node.entries[i] }
				if eq_fn(e.key, key) {
					mut entries := alloc_hamt_entries[K, V](node.len)
					for j in 0 .. node.len {
						unsafe {
							entries[j] = node.entries[j]
						}
					}
					unsafe {
						entries[i].val = val
					}
					return new_hamt_collision[K, V](node.hash, entries, node.len, 0), false
				}
			}
			mut entries := alloc_hamt_entries[K, V](node.len + 1)
			for j in 0 .. node.len {
				unsafe {
					entries[j] = node.entries[j]
				}
			}
			unsafe {
				entries[node.len] = HamtEntry[K, V]{
					key: key
					val: val
				}
			}
			return new_hamt_collision[K, V](node.hash, entries, node.len + 1, 0), true
		}
		.branch {
			frag := hamt_frag(h, shift)
			bit := hamt_bit(frag)
			idx := hamt_index(node.bitmap, bit)
			if (node.bitmap & bit) != 0 {
				new_child, added := hamt_assoc_persistent[K, V](unsafe { node.children[idx].ptr },
					h, key, val, shift + hamt_bits, eq_fn)
				mut children := alloc_hamt_children[K, V](node.len)
				for i in 0 .. node.len {
					if i == idx {
						unsafe {
							children[i].ptr = new_child
						}
					} else {
						c := unsafe { node.children[i].ptr }
						retain_hamt[K, V](c)
						unsafe {
							children[i].ptr = c
						}
					}
				}
				return new_hamt_branch[K, V](node.bitmap, children, node.len, 0), added
			}
			leaf := new_hamt_leaf[K, V](h, key, val, 0)
			mut children := alloc_hamt_children[K, V](node.len + 1)
			for i in 0 .. idx {
				c := unsafe { node.children[i].ptr }
				retain_hamt[K, V](c)
				unsafe {
					children[i].ptr = c
				}
			}
			unsafe {
				children[idx].ptr = leaf
			}
			for i in idx .. node.len {
				c := unsafe { node.children[i].ptr }
				retain_hamt[K, V](c)
				unsafe {
					children[i + 1].ptr = c
				}
			}
			return new_hamt_branch[K, V](node.bitmap | bit, children, node.len + 1, 0), true
		}
	}
}

fn hamt_without_persistent[K, V](node &HamtNode[K, V], h u64, key K, shift int, eq_fn hash.EqFn[K]) (&HamtNode[K, V], bool) {
	if node == unsafe { nil } {
		return unsafe { nil }, false
	}
	match node.kind {
		.leaf {
			if node.hash == h && eq_fn(node.key, key) {
				return unsafe { nil }, true
			}
			return unsafe { nil }, false
		}
		.collision {
			mut found := -1
			for i in 0 .. node.len {
				e := unsafe { node.entries[i] }
				if eq_fn(e.key, key) {
					found = i
					break
				}
			}
			if found < 0 {
				return unsafe { nil }, false
			}
			if node.len == 2 {
				surv := unsafe { node.entries[1 - found] }
				return new_hamt_leaf[K, V](node.hash, surv.key, surv.val, 0), true
			}
			mut entries := alloc_hamt_entries[K, V](node.len - 1)
			mut dst := 0
			for i in 0 .. node.len {
				if i != found {
					unsafe {
						entries[dst] = node.entries[i]
					}
					dst++
				}
			}
			return new_hamt_collision[K, V](node.hash, entries, node.len - 1, 0), true
		}
		.branch {
			frag := hamt_frag(h, shift)
			bit := hamt_bit(frag)
			if (node.bitmap & bit) == 0 {
				return unsafe { nil }, false
			}
			idx := hamt_index(node.bitmap, bit)
			new_child, removed := hamt_without_persistent[K, V](unsafe { node.children[idx].ptr },
				h, key, shift + hamt_bits, eq_fn)
			if !removed {
				return unsafe { nil }, false
			}
			if new_child == unsafe { nil } {
				if node.len == 1 {
					return unsafe { nil }, true
				}
				if node.len == 2 {
					surv := unsafe { node.children[1 - idx].ptr }
					if surv.kind == .leaf {
						retain_hamt[K, V](surv)
						return surv, true
					}
				}
				mut children := alloc_hamt_children[K, V](node.len - 1)
				mut dst := 0
				for i in 0 .. node.len {
					if i != idx {
						c := unsafe { node.children[i].ptr }
						retain_hamt[K, V](c)
						unsafe {
							children[dst].ptr = c
						}
						dst++
					}
				}
				return new_hamt_branch[K, V](node.bitmap & ~bit, children, node.len - 1,
					0), true
			}
			if node.len == 1 && new_child.kind == .leaf {
				return new_child, true
			}
			mut children := alloc_hamt_children[K, V](node.len)
			for i in 0 .. node.len {
				if i == idx {
					unsafe {
						children[i].ptr = new_child
					}
				} else {
					c := unsafe { node.children[i].ptr }
					retain_hamt[K, V](c)
					unsafe {
						children[i].ptr = c
					}
				}
			}
			return new_hamt_branch[K, V](node.bitmap, children, node.len, 0), true
		}
	}
}

// with returns a new PersistentMap[K, V] containing (key, value), leaving m unchanged.
pub fn (m &PersistentMap[K, V]) with(key K, value V) !PersistentMap[K, V] {
	if !m.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent map')
	}
	h := m.hash_key(key)
	if m.count >= m.max_entries {
		if _ := hamt_get[K, V](m.root, h, key, 0, m.eq_fn) {
		} else {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'persistent map max_entries exceeded')
		}
	}
	new_root, added := hamt_assoc_persistent[K, V](m.root, h, key, value, 0, m.eq_fn)
	new_count := if added { m.count + 1 } else { m.count }
	return PersistentMap[K, V]{
		initialized: true
		max_entries: m.max_entries
		count:       new_count
		builder:     m.builder
		hash_fn:     m.hash_fn
		eq_fn:       m.eq_fn
		root:        new_root
	}
}

// without returns a new PersistentMap[K, V] with key removed, leaving m unchanged.
pub fn (m &PersistentMap[K, V]) without(key K) !PersistentMap[K, V] {
	if !m.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent map')
	}
	h := m.hash_key(key)
	new_root, removed := hamt_without_persistent[K, V](m.root, h, key, 0, m.eq_fn)
	if !removed {
		return m.clone_handle()!
	}
	return PersistentMap[K, V]{
		initialized: true
		max_entries: m.max_entries
		count:       m.count - 1
		builder:     m.builder
		hash_fn:     m.hash_fn
		eq_fn:       m.eq_fn
		root:        new_root
	}
}

// get returns the value associated with key, or none if absent.
pub fn (m &PersistentMap[K, V]) get(key K) ?V {
	if !m.initialized || m.root == unsafe { nil } {
		return none
	}
	h := m.hash_key(key)
	return hamt_get[K, V](m.root, h, key, 0, m.eq_fn)
}

// contains reports whether key is present in m.
pub fn (m &PersistentMap[K, V]) contains(key K) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

// len returns the number of entries in m.
pub fn (m &PersistentMap[K, V]) len() int {
	return m.count
}

// is_empty reports whether m contains zero entries.
pub fn (m &PersistentMap[K, V]) is_empty() bool {
	return m.count == 0
}

// clone_handle retains the underlying root and returns an independent owned handle.
pub fn (m &PersistentMap[K, V]) clone_handle() !PersistentMap[K, V] {
	if !m.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent map')
	}
	retain_hamt[K, V](m.root)
	return PersistentMap[K, V]{
		initialized: true
		max_entries: m.max_entries
		count:       m.count
		builder:     m.builder
		hash_fn:     m.hash_fn
		eq_fn:       m.eq_fn
		root:        m.root
	}
}

// destroy releases this handle's reference to the shared HAMT idempotently.
pub fn (mut m PersistentMap[K, V]) destroy() {
	if !m.initialized {
		return
	}
	release_hamt[K, V](m.root)
	m.root = unsafe { nil }
	m.count = 0
	m.initialized = false
}

// TransientMap[K, V] is a single-threaded, freeze-once batch builder for PersistentMap[K, V].
pub struct TransientMap[K, V] {
mut:
	initialized bool
	frozen      bool
	edit_id     u64
	max_entries int
	count       int
	builder     hash.HashBuilder
	hash_fn     hash.HasherFn[K] = unsafe { nil }
	eq_fn       hash.EqFn[K]     = unsafe { nil }
	root        &HamtNode[K, V]  = unsafe { nil }
}

// as_transient creates a uniquely owned TransientMap[K, V] starting from m without mutating m.
pub fn (m &PersistentMap[K, V]) as_transient() !TransientMap[K, V] {
	if !m.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent map')
	}
	eid := next_edit_id()!
	retain_hamt[K, V](m.root)
	return TransientMap[K, V]{
		initialized: true
		frozen:      false
		edit_id:     eid
		max_entries: m.max_entries
		count:       m.count
		builder:     m.builder
		hash_fn:     m.hash_fn
		eq_fn:       m.eq_fn
		root:        m.root
	}
}

fn hamt_assoc_transient[K, V](node &HamtNode[K, V], h u64, key K, val V, shift int, edit_id u64, eq_fn hash.EqFn[K]) (&HamtNode[K, V], bool) {
	if node == unsafe { nil } {
		return new_hamt_leaf[K, V](h, key, val, edit_id), true
	}
	mut n := unsafe { &HamtNode[K, V](node) }
	editable := n.edit_id == edit_id && stdatomic.load_u64(&n.ref_count) == 1
	match n.kind {
		.leaf {
			if n.hash == h && eq_fn(n.key, key) {
				if editable {
					n.val = val
					return n, false
				}
				release_hamt[K, V](n)
				return new_hamt_leaf[K, V](h, key, val, edit_id), false
			}
			return hamt_merge_leaves[K, V](n, true, h, key, val, shift, edit_id), true
		}
		.collision {
			if n.hash != h {
				return hamt_merge_collision_and_leaf[K, V](n, true, h, key, val, shift,
					edit_id), true
			}
			for i in 0 .. n.len {
				e := unsafe { n.entries[i] }
				if eq_fn(e.key, key) {
					if editable {
						unsafe {
							n.entries[i].val = val
						}
						return n, false
					}
					mut entries := alloc_hamt_entries[K, V](n.len)
					for j in 0 .. n.len {
						unsafe {
							entries[j] = n.entries[j]
						}
					}
					unsafe {
						entries[i].val = val
					}
					n_hash := n.hash
					n_len := n.len
					release_hamt[K, V](n)
					return new_hamt_collision[K, V](n_hash, entries, n_len, edit_id), false
				}
			}
			mut entries := alloc_hamt_entries[K, V](n.len + 1)
			for j in 0 .. n.len {
				unsafe {
					entries[j] = n.entries[j]
				}
			}
			unsafe {
				entries[n.len] = HamtEntry[K, V]{
					key: key
					val: val
				}
			}
			if editable {
				unsafe { free(n.entries) }
				n.entries = entries
				n.len++
				return n, true
			}
			h_col := n.hash
			new_len := n.len + 1
			release_hamt[K, V](n)
			return new_hamt_collision[K, V](h_col, entries, new_len, edit_id), true
		}
		.branch {
			frag := hamt_frag(h, shift)
			bit := hamt_bit(frag)
			idx := hamt_index(n.bitmap, bit)
			if (n.bitmap & bit) != 0 {
				old_child := unsafe { n.children[idx].ptr }
				if editable {
					new_child, added := hamt_assoc_transient[K, V](old_child, h, key, val,
						shift + hamt_bits, edit_id, eq_fn)
					unsafe {
						n.children[idx].ptr = new_child
					}
					return n, added
				}
				retain_hamt[K, V](old_child)
				new_child, added := hamt_assoc_transient[K, V](old_child, h, key, val,
					shift + hamt_bits, edit_id, eq_fn)
				mut children := alloc_hamt_children[K, V](n.len)
				for i in 0 .. n.len {
					if i == idx {
						unsafe {
							children[i].ptr = new_child
						}
					} else {
						c := unsafe { n.children[i].ptr }
						retain_hamt[K, V](c)
						unsafe {
							children[i].ptr = c
						}
					}
				}
				bm := n.bitmap
				nlen := n.len
				release_hamt[K, V](n)
				return new_hamt_branch[K, V](bm, children, nlen, edit_id), added
			}
			leaf := new_hamt_leaf[K, V](h, key, val, edit_id)
			mut children := alloc_hamt_children[K, V](n.len + 1)
			if editable {
				for i in 0 .. idx {
					unsafe {
						children[i].ptr = n.children[i].ptr
					}
				}
				unsafe {
					children[idx].ptr = leaf
				}
				for i in idx .. n.len {
					unsafe {
						children[i + 1].ptr = n.children[i].ptr
					}
				}
				unsafe { free(n.children) }
				n.children = children
				n.bitmap |= bit
				n.len++
				return n, true
			}
			for i in 0 .. idx {
				c := unsafe { n.children[i].ptr }
				retain_hamt[K, V](c)
				unsafe {
					children[i].ptr = c
				}
			}
			unsafe {
				children[idx].ptr = leaf
			}
			for i in idx .. n.len {
				c := unsafe { n.children[i].ptr }
				retain_hamt[K, V](c)
				unsafe {
					children[i + 1].ptr = c
				}
			}
			bm := n.bitmap | bit
			nlen := n.len + 1
			release_hamt[K, V](n)
			return new_hamt_branch[K, V](bm, children, nlen, edit_id), true
		}
	}
}

fn hamt_without_transient[K, V](node &HamtNode[K, V], h u64, key K, shift int, edit_id u64, eq_fn hash.EqFn[K]) (&HamtNode[K, V], bool) {
	if node == unsafe { nil } {
		return unsafe { nil }, false
	}
	mut n := unsafe { &HamtNode[K, V](node) }
	editable := n.edit_id == edit_id && stdatomic.load_u64(&n.ref_count) == 1
	match n.kind {
		.leaf {
			if n.hash == h && eq_fn(n.key, key) {
				release_hamt[K, V](n)
				return unsafe { nil }, true
			}
			return n, false
		}
		.collision {
			mut found := -1
			for i in 0 .. n.len {
				e := unsafe { n.entries[i] }
				if eq_fn(e.key, key) {
					found = i
					break
				}
			}
			if found < 0 {
				return n, false
			}
			if n.len == 2 {
				surv := unsafe { n.entries[1 - found] }
				leaf := new_hamt_leaf[K, V](n.hash, surv.key, surv.val, edit_id)
				release_hamt[K, V](n)
				return leaf, true
			}
			mut entries := alloc_hamt_entries[K, V](n.len - 1)
			mut dst := 0
			for i in 0 .. n.len {
				if i != found {
					unsafe {
						entries[dst] = n.entries[i]
					}
					dst++
				}
			}
			if editable {
				unsafe { free(n.entries) }
				n.entries = entries
				n.len--
				return n, true
			}
			h_col := n.hash
			new_len := n.len - 1
			release_hamt[K, V](n)
			return new_hamt_collision[K, V](h_col, entries, new_len, edit_id), true
		}
		.branch {
			frag := hamt_frag(h, shift)
			bit := hamt_bit(frag)
			if (n.bitmap & bit) == 0 {
				return n, false
			}
			idx := hamt_index(n.bitmap, bit)
			old_child := unsafe { n.children[idx].ptr }
			if editable {
				new_child, removed := hamt_without_transient[K, V](old_child, h, key,
					shift + hamt_bits, edit_id, eq_fn)
				if !removed {
					unsafe {
						n.children[idx].ptr = new_child
					}
					return n, false
				}
				if new_child == unsafe { nil } {
					if n.len == 1 {
						unsafe {
							n.children[0].ptr = nil
						}
						release_hamt[K, V](n)
						return unsafe { nil }, true
					}
					if n.len == 2 {
						surv := unsafe { n.children[1 - idx].ptr }
						if surv.kind == .leaf {
							retain_hamt[K, V](surv)
							unsafe {
								n.children[idx].ptr = nil
							}
							release_hamt[K, V](n)
							return surv, true
						}
					}
					mut children := alloc_hamt_children[K, V](n.len - 1)
					mut dst := 0
					for i in 0 .. n.len {
						if i != idx {
							unsafe {
								children[dst].ptr = n.children[i].ptr
							}
							dst++
						}
					}
					unsafe { free(n.children) }
					n.children = children
					n.bitmap &= ~bit
					n.len--
					return n, true
				}
				if n.len == 1 && new_child.kind == .leaf {
					unsafe {
						n.children[0].ptr = nil
					}
					release_hamt[K, V](n)
					return new_child, true
				}
				unsafe {
					n.children[idx].ptr = new_child
				}
				return n, true
			}
			retain_hamt[K, V](old_child)
			new_child, removed := hamt_without_transient[K, V](old_child, h, key, shift + hamt_bits,
				edit_id, eq_fn)
			if !removed {
				release_hamt[K, V](new_child)
				return n, false
			}
			if new_child == unsafe { nil } {
				if n.len == 1 {
					release_hamt[K, V](n)
					return unsafe { nil }, true
				}
				if n.len == 2 {
					surv := unsafe { n.children[1 - idx].ptr }
					if surv.kind == .leaf {
						retain_hamt[K, V](surv)
						release_hamt[K, V](n)
						return surv, true
					}
				}
				mut children := alloc_hamt_children[K, V](n.len - 1)
				mut dst := 0
				for i in 0 .. n.len {
					if i != idx {
						c := unsafe { n.children[i].ptr }
						retain_hamt[K, V](c)
						unsafe {
							children[dst].ptr = c
						}
						dst++
					}
				}
				bm := n.bitmap & ~bit
				nlen := n.len - 1
				release_hamt[K, V](n)
				return new_hamt_branch[K, V](bm, children, nlen, edit_id), true
			}
			if n.len == 1 && new_child.kind == .leaf {
				release_hamt[K, V](n)
				return new_child, true
			}
			mut children := alloc_hamt_children[K, V](n.len)
			for i in 0 .. n.len {
				if i == idx {
					unsafe {
						children[i].ptr = new_child
					}
				} else {
					c := unsafe { n.children[i].ptr }
					retain_hamt[K, V](c)
					unsafe {
						children[i].ptr = c
					}
				}
			}
			bm := n.bitmap
			nlen := n.len
			release_hamt[K, V](n)
			return new_hamt_branch[K, V](bm, children, nlen, edit_id), true
		}
	}
}

// set inserts or updates (key, value) in t, mutating uniquely owned nodes in place.
pub fn (mut t TransientMap[K, V]) set(key K, value V) ! {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient map is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient map')
	}
	h := t.hash_fn(t.builder, key)
	if t.count >= t.max_entries {
		if _ := hamt_get[K, V](t.root, h, key, 0, t.eq_fn) {
		} else {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'transient map max_entries exceeded')
		}
	}
	new_root, added := hamt_assoc_transient[K, V](t.root, h, key, value, 0, t.edit_id,
		t.eq_fn)
	t.root = new_root
	if added {
		t.count++
	}
}

// remove deletes key from t, returning true if key was present.
pub fn (mut t TransientMap[K, V]) remove(key K) !bool {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient map is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient map')
	}
	h := t.hash_fn(t.builder, key)
	new_root, removed := hamt_without_transient[K, V](t.root, h, key, 0, t.edit_id, t.eq_fn)
	t.root = new_root
	if removed {
		t.count--
	}
	return removed
}

// get returns the value associated with key in t, or none if absent.
pub fn (t &TransientMap[K, V]) get(key K) ?V {
	if !t.initialized || t.frozen || t.root == unsafe { nil } {
		return none
	}
	h := t.hash_fn(t.builder, key)
	return hamt_get[K, V](t.root, h, key, 0, t.eq_fn)
}

// len returns the current entry count in t.
pub fn (t &TransientMap[K, V]) len() int {
	return t.count
}

// is_frozen reports whether t has been frozen.
pub fn (t &TransientMap[K, V]) is_frozen() bool {
	return t.frozen
}

// freeze transfers ownership into an immutable PersistentMap[K, V] and permanently freezes t.
pub fn (mut t TransientMap[K, V]) freeze() !PersistentMap[K, V] {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient map is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient map')
	}
	snap := PersistentMap[K, V]{
		initialized: true
		max_entries: t.max_entries
		count:       t.count
		builder:     t.builder
		hash_fn:     t.hash_fn
		eq_fn:       t.eq_fn
		root:        t.root
	}
	t.root = unsafe { nil }
	t.edit_id = 0
	t.count = 0
	t.frozen = true
	return snap
}

// destroy releases any un-frozen transient state idempotently.
pub fn (mut t TransientMap[K, V]) destroy() {
	if !t.initialized {
		return
	}
	if t.root != unsafe { nil } {
		release_hamt[K, V](t.root)
		t.root = unsafe { nil }
	}
	t.edit_id = 0
	t.count = 0
	t.initialized = false
}

// ============================================================================
// PersistentVector[T] & TransientVector[T] (32-way Vector Trie)
// ============================================================================

struct VecChildSlot[T] {
mut:
	ptr &VecNode[T] = unsafe { nil }
}

struct VecNode[T] {
mut:
	ref_count u64
	edit_id   u64
	is_leaf   bool
	len       int
	cap       int
	children  &VecChildSlot[T] = unsafe { nil }
	elems     &T               = unsafe { nil }
}

fn retain_vec[T](node &VecNode[T]) {
	if node == unsafe { nil } {
		return
	}
	mut n := unsafe { &VecNode[T](node) }
	stdatomic.add_u64(&n.ref_count, 1)
}

fn free_vec_node[T](mut n VecNode[T]) {
	if n.is_leaf {
		if n.elems != unsafe { nil } {
			unsafe { free(n.elems) }
			n.elems = unsafe { nil }
		}
	} else {
		if n.children != unsafe { nil } {
			for i in 0 .. n.len {
				c := unsafe { n.children[i].ptr }
				if c != unsafe { nil } {
					release_vec[T](c)
				}
			}
			unsafe { free(n.children) }
			n.children = unsafe { nil }
		}
	}
	unsafe { free(n) }
}

fn release_vec[T](node &VecNode[T]) {
	if node == unsafe { nil } {
		return
	}
	mut n := unsafe { &VecNode[T](node) }
	if stdatomic.sub_u64(&n.ref_count, 1) == 0 {
		free_vec_node[T](mut n)
	}
}

fn alloc_vec_elems[T](cap int) &T {
	if cap <= 0 {
		panic('persistent: invalid vector elements allocation capacity')
	}
	total_bytes := u64(cap) * u64(sizeof(T))
	if total_bytes > u64(max_int) {
		panic('persistent: vector elements allocation size overflow')
	}
	ptr := unsafe { &T(vcalloc(int(total_bytes))) }
	if ptr == unsafe { nil } {
		panic('persistent: vector elements allocation failed')
	}
	return ptr
}

fn alloc_vec_children[T](cap int) &VecChildSlot[T] {
	if cap <= 0 {
		panic('persistent: invalid vector children allocation capacity')
	}
	total_bytes := u64(cap) * u64(sizeof(VecChildSlot[T]))
	if total_bytes > u64(max_int) {
		panic('persistent: vector children allocation size overflow')
	}
	ptr := unsafe { &VecChildSlot[T](vcalloc(int(total_bytes))) }
	if ptr == unsafe { nil } {
		panic('persistent: vector children allocation failed')
	}
	return ptr
}

fn new_vec_leaf[T](len int, cap int, edit_id u64) &VecNode[T] {
	return &VecNode[T]{
		ref_count: 1
		edit_id:   edit_id
		is_leaf:   true
		len:       len
		cap:       cap
		elems:     alloc_vec_elems[T](cap)
	}
}

fn new_vec_internal[T](len int, cap int, edit_id u64) &VecNode[T] {
	return &VecNode[T]{
		ref_count: 1
		edit_id:   edit_id
		is_leaf:   false
		len:       len
		cap:       cap
		children:  alloc_vec_children[T](cap)
	}
}

fn new_vec_path[T](shift int, value T, edit_id u64) &VecNode[T] {
	node_cap := if edit_id != 0 { vec_branch } else { 1 }
	if shift == 0 {
		mut leaf := new_vec_leaf[T](1, node_cap, edit_id)
		unsafe {
			leaf.elems[0] = value
		}
		return leaf
	}
	mut internal := new_vec_internal[T](1, node_cap, edit_id)
	unsafe {
		internal.children[0].ptr = new_vec_path[T](shift - hamt_bits, value, edit_id)
	}
	return internal
}

fn vec_at_node[T](root &VecNode[T], shift int, index int) T {
	mut cur := unsafe { &VecNode[T](root) }
	mut s := shift
	for s > 0 {
		slot := (index >> s) & vec_mask
		cur = unsafe { cur.children[slot].ptr }
		s -= hamt_bits
	}
	return unsafe { cur.elems[index & vec_mask] }
}

// PersistentVectorConfig configures a PersistentVector[T].
pub struct PersistentVectorConfig {
pub:
	max_entries int
}

// PersistentVector[T] is an immutable 32-way branching persistent vector trie.
pub struct PersistentVector[T] {
mut:
	initialized bool
	max_entries int
	count       int
	shift       int
	root        &VecNode[T] = unsafe { nil }
}

// new_vector constructs an empty PersistentVector[T] with an explicit max_entries ceiling.
pub fn new_vector[T](cfg PersistentVectorConfig) !PersistentVector[T] {
	if cfg.max_entries < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_entries must be >= 1')
	}
	return PersistentVector[T]{
		initialized: true
		max_entries: cfg.max_entries
		count:       0
		shift:       0
		root:        unsafe { nil }
	}
}

fn vec_push_tail_persistent[T](node &VecNode[T], shift int, idx int, value T) &VecNode[T] {
	if shift == 0 {
		mut leaf := new_vec_leaf[T](node.len + 1, node.len + 1, 0)
		for i in 0 .. node.len {
			unsafe {
				leaf.elems[i] = node.elems[i]
			}
		}
		unsafe {
			leaf.elems[node.len] = value
		}
		return leaf
	}
	slot := (idx >> shift) & vec_mask
	if slot < node.len {
		new_child := vec_push_tail_persistent[T](unsafe { node.children[slot].ptr }, shift - hamt_bits,
			idx, value)
		mut internal := new_vec_internal[T](node.len, node.len, 0)
		for i in 0 .. node.len {
			if i == slot {
				unsafe {
					internal.children[i].ptr = new_child
				}
			} else {
				c := unsafe { node.children[i].ptr }
				retain_vec[T](c)
				unsafe {
					internal.children[i].ptr = c
				}
			}
		}
		return internal
	}
	new_child := new_vec_path[T](shift - hamt_bits, value, 0)
	mut internal := new_vec_internal[T](node.len + 1, node.len + 1, 0)
	for i in 0 .. node.len {
		c := unsafe { node.children[i].ptr }
		retain_vec[T](c)
		unsafe {
			internal.children[i].ptr = c
		}
	}
	unsafe {
		internal.children[node.len].ptr = new_child
	}
	return internal
}

fn vec_set_at_persistent[T](node &VecNode[T], shift int, index int, value T) &VecNode[T] {
	if shift == 0 {
		mut leaf := new_vec_leaf[T](node.len, node.len, 0)
		for i in 0 .. node.len {
			unsafe {
				leaf.elems[i] = node.elems[i]
			}
		}
		unsafe {
			leaf.elems[index & vec_mask] = value
		}
		return leaf
	}
	slot := (index >> shift) & vec_mask
	new_child := vec_set_at_persistent[T](unsafe { node.children[slot].ptr }, shift - hamt_bits,
		index, value)
	mut internal := new_vec_internal[T](node.len, node.len, 0)
	for i in 0 .. node.len {
		if i == slot {
			unsafe {
				internal.children[i].ptr = new_child
			}
		} else {
			c := unsafe { node.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
	}
	return internal
}

fn vec_pop_tail_persistent[T](node &VecNode[T], shift int, last_idx int) &VecNode[T] {
	if shift == 0 {
		mut leaf := new_vec_leaf[T](node.len - 1, node.len - 1, 0)
		for i in 0 .. node.len - 1 {
			unsafe {
				leaf.elems[i] = node.elems[i]
			}
		}
		return leaf
	}
	slot := (last_idx >> shift) & vec_mask
	if (last_idx & ((1 << shift) - 1)) == 0 {
		mut internal := new_vec_internal[T](node.len - 1, node.len - 1, 0)
		for i in 0 .. node.len - 1 {
			c := unsafe { node.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
		return internal
	}
	new_child := vec_pop_tail_persistent[T](unsafe { node.children[slot].ptr }, shift - hamt_bits,
		last_idx)
	mut internal := new_vec_internal[T](node.len, node.len, 0)
	for i in 0 .. node.len {
		if i == slot {
			unsafe {
				internal.children[i].ptr = new_child
			}
		} else {
			c := unsafe { node.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
	}
	return internal
}

// append returns a new PersistentVector[T] with value appended, leaving v unchanged.
pub fn (v &PersistentVector[T]) append(value T) !PersistentVector[T] {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	if v.count >= v.max_entries {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'persistent vector max_entries exceeded')
	}
	if v.count == 0 {
		mut leaf := new_vec_leaf[T](1, 1, 0)
		unsafe {
			leaf.elems[0] = value
		}
		return PersistentVector[T]{
			initialized: true
			max_entries: v.max_entries
			count:       1
			shift:       0
			root:        leaf
		}
	}
	if u64(v.count) == (u64(1) << u64(v.shift + hamt_bits)) {
		new_shift := v.shift + hamt_bits
		tail_path := new_vec_path[T](new_shift - hamt_bits, value, 0)
		mut new_root := new_vec_internal[T](2, 2, 0)
		retain_vec[T](v.root)
		unsafe {
			new_root.children[0].ptr = v.root
			new_root.children[1].ptr = tail_path
		}
		return PersistentVector[T]{
			initialized: true
			max_entries: v.max_entries
			count:       v.count + 1
			shift:       new_shift
			root:        new_root
		}
	}
	new_root := vec_push_tail_persistent[T](v.root, v.shift, v.count, value)
	return PersistentVector[T]{
		initialized: true
		max_entries: v.max_entries
		count:       v.count + 1
		shift:       v.shift
		root:        new_root
	}
}

// with_at returns a new PersistentVector[T] with element at index updated to value.
pub fn (v &PersistentVector[T]) with_at(index int, value T) !PersistentVector[T] {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'vector index out of bounds')
	}
	new_root := vec_set_at_persistent[T](v.root, v.shift, index, value)
	return PersistentVector[T]{
		initialized: true
		max_entries: v.max_entries
		count:       v.count
		shift:       v.shift
		root:        new_root
	}
}

// pop returns a new PersistentVector[T] without the last element, or err_empty if empty.
pub fn (v &PersistentVector[T]) pop() !PersistentVector[T] {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	if v.count == 0 {
		return errors.new_literal(err_empty, .not_found, 'cannot pop from empty persistent vector')
	}
	if v.count == 1 {
		return PersistentVector[T]{
			initialized: true
			max_entries: v.max_entries
			count:       0
			shift:       0
			root:        unsafe { nil }
		}
	}
	mut new_root := vec_pop_tail_persistent[T](v.root, v.shift, v.count - 1)
	mut new_shift := v.shift
	if new_shift > 0 && new_root.len == 1 {
		collapsed := unsafe { new_root.children[0].ptr }
		retain_vec[T](collapsed)
		release_vec[T](new_root)
		new_root = collapsed
		new_shift -= hamt_bits
	}
	return PersistentVector[T]{
		initialized: true
		max_entries: v.max_entries
		count:       v.count - 1
		shift:       new_shift
		root:        new_root
	}
}

// at returns the element at index, or err_out_of_bounds if outside [0, len).
pub fn (v &PersistentVector[T]) at(index int) !T {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	if index < 0 || index >= v.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'vector index out of bounds')
	}
	return vec_at_node[T](v.root, v.shift, index)
}

// len returns the number of elements in v.
pub fn (v &PersistentVector[T]) len() int {
	return v.count
}

// is_empty reports whether v contains zero elements.
pub fn (v &PersistentVector[T]) is_empty() bool {
	return v.count == 0
}

// clone_handle retains the underlying root and returns an independent owned handle.
pub fn (v &PersistentVector[T]) clone_handle() !PersistentVector[T] {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	retain_vec[T](v.root)
	return PersistentVector[T]{
		initialized: true
		max_entries: v.max_entries
		count:       v.count
		shift:       v.shift
		root:        v.root
	}
}

// destroy releases this handle's reference to the shared vector trie idempotently.
pub fn (mut v PersistentVector[T]) destroy() {
	if !v.initialized {
		return
	}
	release_vec[T](v.root)
	v.root = unsafe { nil }
	v.count = 0
	v.shift = 0
	v.initialized = false
}

// TransientVector[T] is a single-threaded, freeze-once batch builder for PersistentVector[T].
pub struct TransientVector[T] {
mut:
	initialized bool
	frozen      bool
	edit_id     u64
	max_entries int
	count       int
	shift       int
	root        &VecNode[T] = unsafe { nil }
}

// as_transient creates a uniquely owned TransientVector[T] starting from v without mutating v.
pub fn (v &PersistentVector[T]) as_transient() !TransientVector[T] {
	if !v.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized persistent vector')
	}
	eid := next_edit_id()!
	retain_vec[T](v.root)
	return TransientVector[T]{
		initialized: true
		frozen:      false
		edit_id:     eid
		max_entries: v.max_entries
		count:       v.count
		shift:       v.shift
		root:        v.root
	}
}

fn vec_push_tail_transient[T](node &VecNode[T], shift int, idx int, value T, edit_id u64) &VecNode[T] {
	mut n := unsafe { &VecNode[T](node) }
	editable := n.edit_id == edit_id && stdatomic.load_u64(&n.ref_count) == 1
	if shift == 0 {
		if editable && n.len < n.cap {
			unsafe {
				n.elems[n.len] = value
			}
			n.len++
			return n
		}
		mut leaf := new_vec_leaf[T](n.len + 1, vec_branch, edit_id)
		for i in 0 .. n.len {
			unsafe {
				leaf.elems[i] = n.elems[i]
			}
		}
		unsafe {
			leaf.elems[n.len] = value
		}
		release_vec[T](n)
		return leaf
	}
	slot := (idx >> shift) & vec_mask
	if slot < n.len {
		old_child := unsafe { n.children[slot].ptr }
		if editable {
			new_child := vec_push_tail_transient[T](old_child, shift - hamt_bits, idx,
				value, edit_id)
			unsafe {
				n.children[slot].ptr = new_child
			}
			return n
		}
		retain_vec[T](old_child)
		new_child := vec_push_tail_transient[T](old_child, shift - hamt_bits, idx, value,
			edit_id)
		mut internal := new_vec_internal[T](n.len, vec_branch, edit_id)
		for i in 0 .. n.len {
			if i == slot {
				unsafe {
					internal.children[i].ptr = new_child
				}
			} else {
				c := unsafe { n.children[i].ptr }
				retain_vec[T](c)
				unsafe {
					internal.children[i].ptr = c
				}
			}
		}
		release_vec[T](n)
		return internal
	}
	new_child := new_vec_path[T](shift - hamt_bits, value, edit_id)
	if editable && n.len < n.cap {
		unsafe {
			n.children[n.len].ptr = new_child
		}
		n.len++
		return n
	}
	mut internal := new_vec_internal[T](n.len + 1, vec_branch, edit_id)
	for i in 0 .. n.len {
		c := unsafe { n.children[i].ptr }
		retain_vec[T](c)
		unsafe {
			internal.children[i].ptr = c
		}
	}
	unsafe {
		internal.children[n.len].ptr = new_child
	}
	release_vec[T](n)
	return internal
}

fn vec_set_at_transient[T](node &VecNode[T], shift int, index int, value T, edit_id u64) &VecNode[T] {
	mut n := unsafe { &VecNode[T](node) }
	editable := n.edit_id == edit_id && stdatomic.load_u64(&n.ref_count) == 1
	if shift == 0 {
		if editable {
			unsafe {
				n.elems[index & vec_mask] = value
			}
			return n
		}
		mut leaf := new_vec_leaf[T](n.len, vec_branch, edit_id)
		for i in 0 .. n.len {
			unsafe {
				leaf.elems[i] = n.elems[i]
			}
		}
		unsafe {
			leaf.elems[index & vec_mask] = value
		}
		release_vec[T](n)
		return leaf
	}
	slot := (index >> shift) & vec_mask
	old_child := unsafe { n.children[slot].ptr }
	if editable {
		new_child := vec_set_at_transient[T](old_child, shift - hamt_bits, index, value,
			edit_id)
		unsafe {
			n.children[slot].ptr = new_child
		}
		return n
	}
	retain_vec[T](old_child)
	new_child := vec_set_at_transient[T](old_child, shift - hamt_bits, index, value, edit_id)
	mut internal := new_vec_internal[T](n.len, vec_branch, edit_id)
	for i in 0 .. n.len {
		if i == slot {
			unsafe {
				internal.children[i].ptr = new_child
			}
		} else {
			c := unsafe { n.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
	}
	release_vec[T](n)
	return internal
}

fn vec_pop_tail_transient[T](node &VecNode[T], shift int, last_idx int, edit_id u64) &VecNode[T] {
	mut n := unsafe { &VecNode[T](node) }
	editable := n.edit_id == edit_id && stdatomic.load_u64(&n.ref_count) == 1
	if shift == 0 {
		if editable {
			n.len--
			return n
		}
		mut leaf := new_vec_leaf[T](n.len - 1, vec_branch, edit_id)
		for i in 0 .. n.len - 1 {
			unsafe {
				leaf.elems[i] = n.elems[i]
			}
		}
		release_vec[T](n)
		return leaf
	}
	slot := (last_idx >> shift) & vec_mask
	if (last_idx & ((1 << shift) - 1)) == 0 {
		if editable {
			old_child := unsafe { n.children[slot].ptr }
			unsafe {
				n.children[slot].ptr = nil
			}
			release_vec[T](old_child)
			n.len--
			return n
		}
		mut internal := new_vec_internal[T](n.len - 1, vec_branch, edit_id)
		for i in 0 .. n.len - 1 {
			c := unsafe { n.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
		release_vec[T](n)
		return internal
	}
	old_child := unsafe { n.children[slot].ptr }
	if editable {
		new_child := vec_pop_tail_transient[T](old_child, shift - hamt_bits, last_idx,
			edit_id)
		unsafe {
			n.children[slot].ptr = new_child
		}
		return n
	}
	retain_vec[T](old_child)
	new_child := vec_pop_tail_transient[T](old_child, shift - hamt_bits, last_idx, edit_id)
	mut internal := new_vec_internal[T](n.len, vec_branch, edit_id)
	for i in 0 .. n.len {
		if i == slot {
			unsafe {
				internal.children[i].ptr = new_child
			}
		} else {
			c := unsafe { n.children[i].ptr }
			retain_vec[T](c)
			unsafe {
				internal.children[i].ptr = c
			}
		}
	}
	release_vec[T](n)
	return internal
}

// append adds value to the end of t, mutating uniquely owned nodes in place.
pub fn (mut t TransientVector[T]) append(value T) ! {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient vector is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient vector')
	}
	if t.count >= t.max_entries {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'transient vector max_entries exceeded')
	}
	if t.count == 0 {
		mut leaf := new_vec_leaf[T](1, vec_branch, t.edit_id)
		unsafe {
			leaf.elems[0] = value
		}
		t.root = leaf
		t.count = 1
		t.shift = 0
		return
	}
	if u64(t.count) == (u64(1) << u64(t.shift + hamt_bits)) {
		new_shift := t.shift + hamt_bits
		tail_path := new_vec_path[T](new_shift - hamt_bits, value, t.edit_id)
		mut new_root := new_vec_internal[T](2, vec_branch, t.edit_id)
		unsafe {
			new_root.children[0].ptr = t.root
			new_root.children[1].ptr = tail_path
		}
		t.root = new_root
		t.shift = new_shift
		t.count++
		return
	}
	t.root = vec_push_tail_transient[T](t.root, t.shift, t.count, value, t.edit_id)
	t.count++
}

// set_at updates the element at index in t, or fails with err_out_of_bounds.
pub fn (mut t TransientVector[T]) set_at(index int, value T) ! {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient vector is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient vector')
	}
	if index < 0 || index >= t.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'vector index out of bounds')
	}
	t.root = vec_set_at_transient[T](t.root, t.shift, index, value, t.edit_id)
}

// pop removes and returns the last element from t, or (T{}, false) when empty.
pub fn (mut t TransientVector[T]) pop() !(T, bool) {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient vector is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient vector')
	}
	if t.count == 0 {
		return T{}, false
	}
	val := vec_at_node[T](t.root, t.shift, t.count - 1)
	if t.count == 1 {
		release_vec[T](t.root)
		t.root = unsafe { nil }
		t.count = 0
		t.shift = 0
		return val, true
	}
	mut new_root := vec_pop_tail_transient[T](t.root, t.shift, t.count - 1, t.edit_id)
	mut new_shift := t.shift
	if new_shift > 0 && new_root.len == 1 {
		collapsed := unsafe { new_root.children[0].ptr }
		retain_vec[T](collapsed)
		release_vec[T](new_root)
		new_root = collapsed
		new_shift -= hamt_bits
	}
	t.root = new_root
	t.shift = new_shift
	t.count--
	return val, true
}

// at returns the element at index in t, or err_out_of_bounds if outside [0, len).
pub fn (t &TransientVector[T]) at(index int) !T {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient vector is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient vector')
	}
	if index < 0 || index >= t.count {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'vector index out of bounds')
	}
	return vec_at_node[T](t.root, t.shift, index)
}

// len returns the current number of elements in t.
pub fn (t &TransientVector[T]) len() int {
	return t.count
}

// is_frozen reports whether t has been frozen.
pub fn (t &TransientVector[T]) is_frozen() bool {
	return t.frozen
}

// freeze transfers ownership into an immutable PersistentVector[T] and permanently freezes t.
pub fn (mut t TransientVector[T]) freeze() !PersistentVector[T] {
	if t.frozen {
		return errors.new_literal(err_frozen, .conflict, 'transient vector is already frozen')
	}
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized transient vector')
	}
	snap := PersistentVector[T]{
		initialized: true
		max_entries: t.max_entries
		count:       t.count
		shift:       t.shift
		root:        t.root
	}
	t.root = unsafe { nil }
	t.edit_id = 0
	t.count = 0
	t.shift = 0
	t.frozen = true
	return snap
}

// destroy releases any un-frozen transient state idempotently.
pub fn (mut t TransientVector[T]) destroy() {
	if !t.initialized {
		return
	}
	if t.root != unsafe { nil } {
		release_vec[T](t.root)
		t.root = unsafe { nil }
	}
	t.edit_id = 0
	t.count = 0
	t.shift = 0
	t.initialized = false
}

// ============================================================================
// PersistentSet[T] (wraps PersistentMap[T, u8])
// ============================================================================

// PersistentSet[T] is an immutable hash-trie set backed by PersistentMap[T, u8].
pub struct PersistentSet[T] {
mut:
	inner PersistentMap[T, u8]
}

// new_set constructs an empty PersistentSet[T] from PersistentMapConfig and hash/eq functions.
pub fn new_set[T](cfg PersistentMapConfig, hash_fn hash.HasherFn[T], eq_fn hash.EqFn[T]) !PersistentSet[T] {
	inner := new_map[T, u8](cfg, hash_fn, eq_fn)!
	return PersistentSet[T]{
		inner: inner
	}
}

// with returns a new PersistentSet[T] containing value, leaving s unchanged.
pub fn (s &PersistentSet[T]) with(value T) !PersistentSet[T] {
	next := s.inner.with(value, u8(1))!
	return PersistentSet[T]{
		inner: next
	}
}

// without returns a new PersistentSet[T] without value, leaving s unchanged.
pub fn (s &PersistentSet[T]) without(value T) !PersistentSet[T] {
	next := s.inner.without(value)!
	return PersistentSet[T]{
		inner: next
	}
}

// contains reports whether value is present in s.
pub fn (s &PersistentSet[T]) contains(value T) bool {
	return s.inner.contains(value)
}

// len returns the number of elements in s.
pub fn (s &PersistentSet[T]) len() int {
	return s.inner.len()
}

// is_empty reports whether s contains zero elements.
pub fn (s &PersistentSet[T]) is_empty() bool {
	return s.inner.is_empty()
}

// clone_handle retains the underlying trie and returns an independent owned handle.
pub fn (s &PersistentSet[T]) clone_handle() !PersistentSet[T] {
	cloned := s.inner.clone_handle()!
	return PersistentSet[T]{
		inner: cloned
	}
}

// destroy releases this handle's reference to the shared set idempotently.
pub fn (mut s PersistentSet[T]) destroy() {
	s.inner.destroy()
}
