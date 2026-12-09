// Module text provides UTF-8 validated text structures with explicit byte vs
// rune offsets: `Rope`, `TextIndex`, bounded `Interner` (`SymbolId`), and
// `GapBuffer`.
// Runtime dependencies: `collections.hash`, `memory`, `base.errors`, `sync.stdatomic`.
module text

import collections.hash
import memory
import base.errors
import sync.stdatomic

// Local stable error codes for module text (20700..20799).
pub const err_invalid_config = 20701
pub const err_uninitialized = 20702
pub const err_invalid_utf8 = 20703
pub const err_not_char_boundary = 20704
pub const err_out_of_bounds = 20705
pub const err_limit_exceeded = 20706
pub const err_invalid_symbol = 20707
pub const err_store_mismatch = 20708
pub const err_buffer_too_small = 20709

struct InternerIdCounter {
mut:
	next u64 = 1
}

const interner_id_counter = InternerIdCounter{}

fn next_interner_store_id() !u64 {
	ptr := unsafe { &u64(&interner_id_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == max_u64 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'interner store id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

fn alloc_buffer[T](count int) !memory.Buffer[T] {
	if buf := memory.buffer[T](count) {
		return buf
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		if code == memory.err_overflow {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'allocation size overflow')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'buffer allocation failed')
	}
}

// =============================================================================
// Shared UTF-8 Helpers (strict RFC 3629, 0 allocations)
// =============================================================================

fn is_valid_utf8_ptr(ptr &u8, len int) bool {
	if len <= 0 {
		return len == 0
	}
	mut i := 0
	for i < len {
		b0 := unsafe { ptr[i] }
		if b0 < 0x80 {
			i++
			continue
		}
		if b0 >= 0xc2 && b0 <= 0xdf {
			if len - i < 2 {
				return false
			}
			b1 := unsafe { ptr[i + 1] }
			if (b1 & 0xc0) != 0x80 {
				return false
			}
			i += 2
			continue
		}
		if b0 >= 0xe0 && b0 <= 0xef {
			if len - i < 3 {
				return false
			}
			b1 := unsafe { ptr[i + 1] }
			b2 := unsafe { ptr[i + 2] }
			if (b2 & 0xc0) != 0x80 {
				return false
			}
			if b0 == 0xe0 {
				if b1 < 0xa0 || b1 > 0xbf {
					return false
				}
			} else if b0 == 0xed {
				if b1 < 0x80 || b1 > 0x9f {
					return false
				}
			} else if (b1 & 0xc0) != 0x80 {
				return false
			}
			i += 3
			continue
		}
		if b0 >= 0xf0 && b0 <= 0xf4 {
			if len - i < 4 {
				return false
			}
			b1 := unsafe { ptr[i + 1] }
			b2 := unsafe { ptr[i + 2] }
			b3 := unsafe { ptr[i + 3] }
			if (b2 & 0xc0) != 0x80 || (b3 & 0xc0) != 0x80 {
				return false
			}
			if b0 == 0xf0 {
				if b1 < 0x90 || b1 > 0xbf {
					return false
				}
			} else if b0 == 0xf4 {
				if b1 < 0x80 || b1 > 0x8f {
					return false
				}
			} else if (b1 & 0xc0) != 0x80 {
				return false
			}
			i += 4
			continue
		}
		return false
	}
	return true
}

fn count_runes_ptr(ptr &u8, len int) int {
	mut count := 0
	for i in 0 .. len {
		b := unsafe { ptr[i] }
		if (b & 0xc0) != 0x80 {
			count++
		}
	}
	return count
}

fn count_lines_ptr(ptr &u8, len int) int {
	mut count := 0
	for i in 0 .. len {
		if unsafe { ptr[i] } == `\n` {
			count++
		}
	}
	return count
}

fn is_char_boundary_ptr(ptr &u8, len int, pos int) bool {
	if pos < 0 || pos > len {
		return false
	}
	if pos == 0 || pos == len {
		return true
	}
	return (unsafe { ptr[pos] } & 0xc0) != 0x80
}

// is_valid_utf8 validates `bytes` against strict RFC 3629 UTF-8 with 0 allocations.
pub fn is_valid_utf8(bytes []u8) bool {
	return is_valid_utf8_ptr(bytes.data, bytes.len)
}

// count_runes validates UTF-8 and returns the exact Unicode scalar value count.
pub fn count_runes(s string) !int {
	if !is_valid_utf8_ptr(s.str, s.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	return count_runes_ptr(s.str, s.len)
}

// =============================================================================
// Rope
// =============================================================================

// RopeConfig configures `Rope` chunk granularity and maximum byte capacity.
pub struct RopeConfig {
pub:
	chunk_size int
	max_bytes  int
}

struct RopeNode {
mut:
	left        &RopeNode = unsafe { nil }
	right       &RopeNode = unsafe { nil }
	data        &u8       = unsafe { nil }
	data_cap    int
	total_bytes int
	total_runes int
	total_lines int
	height      int
}

fn (n &RopeNode) is_leaf() bool {
	return n.left == unsafe { nil } && n.right == unsafe { nil }
}

fn rope_node_height(n &RopeNode) int {
	if n == unsafe { nil } {
		return 0
	}
	return n.height
}

fn rope_update_node(n_in &RopeNode) {
	mut n := unsafe { n_in }
	if n.is_leaf() {
		n.height = 1
		return
	}
	lh := rope_node_height(n.left)
	rh := rope_node_height(n.right)
	n.height = if lh > rh { lh + 1 } else { rh + 1 }
	n.total_bytes = n.left.total_bytes + n.right.total_bytes
	n.total_runes = n.left.total_runes + n.right.total_runes
	n.total_lines = n.left.total_lines + n.right.total_lines
}

fn rope_rotate_right(y_in &RopeNode) &RopeNode {
	mut y := unsafe { y_in }
	mut x := y.left
	t2 := x.right
	x.right = y
	y.left = t2
	rope_update_node(y)
	rope_update_node(x)
	return x
}

fn rope_rotate_left(x_in &RopeNode) &RopeNode {
	mut x := unsafe { x_in }
	mut y := x.right
	t2 := y.left
	y.left = x
	x.right = t2
	rope_update_node(x)
	rope_update_node(y)
	return y
}

fn rope_balance(n_in &RopeNode) &RopeNode {
	mut n := unsafe { n_in }
	rope_update_node(n)
	if n.is_leaf() {
		return n
	}
	bf := rope_node_height(n.left) - rope_node_height(n.right)
	if bf > 1 {
		if rope_node_height(n.left.left) < rope_node_height(n.left.right) {
			n.left = rope_rotate_left(n.left)
		}
		return rope_rotate_right(n)
	}
	if bf < -1 {
		if rope_node_height(n.right.right) < rope_node_height(n.right.left) {
			n.right = rope_rotate_right(n.right)
		}
		return rope_rotate_left(n)
	}
	return n
}

fn rope_new_leaf(src &u8, len int, cap_bytes int) &RopeNode {
	alloc_cap := if cap_bytes > len { cap_bytes } else { len }
	mut data := unsafe { nil }
	if alloc_cap > 0 {
		data = unsafe { malloc_noscan(alloc_cap) }
		if len > 0 {
			unsafe { C.memcpy(data, src, len) }
		}
	}
	mut node := unsafe { &RopeNode(malloc(sizeof(RopeNode))) }
	unsafe {
		*node = RopeNode{
			data:        data
			data_cap:    alloc_cap
			total_bytes: len
			total_runes: count_runes_ptr(src, len)
			total_lines: count_lines_ptr(src, len)
			height:      1
		}
	}
	return node
}

fn rope_new_internal(left &RopeNode, right &RopeNode) &RopeNode {
	mut node := unsafe { &RopeNode(malloc(sizeof(RopeNode))) }
	unsafe {
		*node = RopeNode{
			left:  left
			right: right
		}
	}
	rope_update_node(node)
	return node
}

fn rope_free_node(node &RopeNode) {
	if node == unsafe { nil } {
		return
	}
	if node.left != unsafe { nil } {
		rope_free_node(node.left)
	}
	if node.right != unsafe { nil } {
		rope_free_node(node.right)
	}
	if node.data != unsafe { nil } {
		unsafe { free(node.data) }
	}
	unsafe { free(node) }
}

fn rope_clone_node(node &RopeNode) &RopeNode {
	if node == unsafe { nil } {
		return unsafe { nil }
	}
	if node.is_leaf() {
		return rope_new_leaf(node.data, node.total_bytes, node.data_cap)
	}
	l := rope_clone_node(node.left)
	r := rope_clone_node(node.right)
	return rope_new_internal(l, r)
}

fn rope_join(l_in &RopeNode, r_in &RopeNode, chunk_size int) &RopeNode {
	mut l := unsafe { l_in }
	mut r := unsafe { r_in }
	if l == unsafe { nil } {
		return r
	}
	if r == unsafe { nil } {
		return l
	}
	if l.is_leaf() && r.is_leaf() && l.total_bytes + r.total_bytes <= chunk_size {
		new_len := l.total_bytes + r.total_bytes
		if l.data_cap < new_len {
			new_cap := if chunk_size > new_len { chunk_size } else { new_len }
			new_data := unsafe { malloc_noscan(new_cap) }
			if l.total_bytes > 0 {
				unsafe { C.memcpy(new_data, l.data, l.total_bytes) }
			}
			if l.data != unsafe { nil } {
				unsafe { free(l.data) }
			}
			l.data = new_data
			l.data_cap = new_cap
		}
		if r.total_bytes > 0 {
			unsafe { C.memcpy(l.data + l.total_bytes, r.data, r.total_bytes) }
		}
		l.total_bytes = new_len
		l.total_runes += r.total_runes
		l.total_lines += r.total_lines
		rope_free_node(r)
		return l
	}
	if l.height > r.height + 1 {
		l.right = rope_join(l.right, r, chunk_size)
		return rope_balance(l)
	}
	if r.height > l.height + 1 {
		r.left = rope_join(l, r.left, chunk_size)
		return rope_balance(r)
	}
	return rope_new_internal(l, r)
}

fn rope_split(node_in &RopeNode, pos int, chunk_size int) (&RopeNode, &RopeNode) {
	node := unsafe { node_in }
	if node == unsafe { nil } {
		return unsafe { nil }, unsafe { nil }
	}
	if node.is_leaf() {
		if pos <= 0 {
			return unsafe { nil }, node
		}
		if pos >= node.total_bytes {
			return node, unsafe { nil }
		}
		l := rope_new_leaf(node.data, pos, chunk_size)
		r := rope_new_leaf(unsafe { node.data + pos }, node.total_bytes - pos, chunk_size)
		rope_free_node(node)
		return l, r
	}
	l := node.left
	r := node.right
	lw := l.total_bytes
	unsafe { free(node) }
	if pos < lw {
		ll, lr := rope_split(l, pos, chunk_size)
		return ll, rope_join(lr, r, chunk_size)
	}
	if pos > lw {
		rl, rr := rope_split(r, pos - lw, chunk_size)
		return rope_join(l, rl, chunk_size), rr
	}
	return l, r
}

fn rope_build_range(ptr &u8, len int, chunk_size int) &RopeNode {
	if len <= 0 {
		return unsafe { nil }
	}
	if len <= chunk_size {
		return rope_new_leaf(ptr, len, chunk_size)
	}
	mut mid := len / 2
	for mid > 0 && (unsafe { ptr[mid] } & 0xc0) == 0x80 {
		mid--
	}
	if mid == 0 {
		mid = len / 2
		for mid < len && (unsafe { ptr[mid] } & 0xc0) == 0x80 {
			mid++
		}
	}
	l := rope_build_range(ptr, mid, chunk_size)
	r := rope_build_range(unsafe { ptr + mid }, len - mid, chunk_size)
	return rope_join(l, r, chunk_size)
}

fn rope_is_char_boundary_node(node &RopeNode, pos int) bool {
	mut cur := unsafe { node }
	mut off := pos
	for cur != unsafe { nil } {
		if cur.is_leaf() {
			return is_char_boundary_ptr(cur.data, cur.total_bytes, off)
		}
		lw := cur.left.total_bytes
		if off < lw {
			cur = cur.left
		} else if off == lw {
			return true
		} else {
			off -= lw
			cur = cur.right
		}
	}
	return false
}

fn rope_copy_range_node(node &RopeNode, start int, end int, dst &u8, dst_off int) {
	if node == unsafe { nil } || start >= end {
		return
	}
	if node.is_leaf() {
		n := end - start
		unsafe { C.memcpy(dst + dst_off, node.data + start, n) }
		return
	}
	lw := node.left.total_bytes
	if end <= lw {
		rope_copy_range_node(node.left, start, end, dst, dst_off)
	} else if start >= lw {
		rope_copy_range_node(node.right, start - lw, end - lw, dst, dst_off)
	} else {
		left_len := lw - start
		rope_copy_range_node(node.left, start, lw, dst, dst_off)
		rope_copy_range_node(node.right, 0, end - lw, dst, dst_off + left_len)
	}
}

// Rope is a balanced chunk-tree of validated UTF-8 bytes with explicit
// `chunk_size` and `max_bytes` ceiling. Single owner (`destroy()` idempotent).
pub struct Rope {
mut:
	root        &RopeNode = unsafe { nil }
	chunk_size  int
	max_bytes   int
	initialized bool
}

// new_rope constructs a `Rope` from `cfg` and validated UTF-8 `initial` text.
pub fn new_rope(cfg RopeConfig, initial string) !Rope {
	if cfg.chunk_size < 8 || cfg.max_bytes < cfg.chunk_size {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid rope config')
	}
	if !is_valid_utf8_ptr(initial.str, initial.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	if initial.len > cfg.max_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'rope max_bytes exceeded')
	}
	root := rope_build_range(initial.str, initial.len, cfg.chunk_size)
	return Rope{
		root:        root
		chunk_size:  cfg.chunk_size
		max_bytes:   cfg.max_bytes
		initialized: true
	}
}

// byte_len returns the total UTF-8 byte length of the rope.
pub fn (r &Rope) byte_len() int {
	if !r.initialized || r.root == unsafe { nil } {
		return 0
	}
	return r.root.total_bytes
}

// rune_len returns the total Unicode scalar value count of the rope.
pub fn (r &Rope) rune_len() int {
	if !r.initialized || r.root == unsafe { nil } {
		return 0
	}
	return r.root.total_runes
}

// line_count returns the number of LF-delimited lines (`1 + count('\n')`).
pub fn (r &Rope) line_count() int {
	if !r.initialized {
		return 0
	}
	if r.root == unsafe { nil } {
		return 1
	}
	return 1 + r.root.total_lines
}

// insert validates `s` and `byte_pos` (bounds, UTF-8 boundary, and `max_bytes`)
// atomically before inserting `s` at `byte_pos`.
pub fn (mut r Rope) insert(byte_pos int, s string) ! {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'rope is uninitialized')
	}
	if !is_valid_utf8_ptr(s.str, s.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	cur_len := r.byte_len()
	if byte_pos < 0 || byte_pos > cur_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'rope insert offset out of bounds')
	}
	if byte_pos != 0 && byte_pos != cur_len && !rope_is_char_boundary_node(r.root, byte_pos) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'rope insert offset not on char boundary')
	}
	if s.len > r.max_bytes - cur_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'rope max_bytes exceeded')
	}
	if s == '' {
		return
	}
	mid := rope_build_range(s.str, s.len, r.chunk_size)
	if r.root == unsafe { nil } {
		r.root = mid
		return
	}
	left, right := rope_split(r.root, byte_pos, r.chunk_size)
	joined := rope_join(left, mid, r.chunk_size)
	r.root = rope_join(joined, right, r.chunk_size)
}

// delete_range deletes `[start_byte, end_byte)` after validating bounds and
// UTF-8 code-point boundaries on both endpoints.
pub fn (mut r Rope) delete_range(start_byte int, end_byte int) ! {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'rope is uninitialized')
	}
	cur_len := r.byte_len()
	if start_byte < 0 || start_byte > end_byte || end_byte > cur_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'rope delete range out of bounds')
	}
	if start_byte != 0 && start_byte != cur_len
		&& !rope_is_char_boundary_node(r.root, start_byte) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'rope delete start not on char boundary')
	}
	if end_byte != 0 && end_byte != cur_len && !rope_is_char_boundary_node(r.root, end_byte) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'rope delete end not on char boundary')
	}
	if start_byte == end_byte {
		return
	}
	left, rest := rope_split(r.root, start_byte, r.chunk_size)
	mid, right := rope_split(rest, end_byte - start_byte, r.chunk_size)
	rope_free_node(mid)
	r.root = rope_join(left, right, r.chunk_size)
}

// slice_into copies `[start_byte, end_byte)` into `out[0..n]`. Fails atomically
// with `err_buffer_too_small` leaving `out` unchanged if `out.len < n`.
pub fn (r &Rope) slice_into(start_byte int, end_byte int, mut out []u8) !int {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'rope is uninitialized')
	}
	cur_len := r.byte_len()
	if start_byte < 0 || start_byte > end_byte || end_byte > cur_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'rope slice range out of bounds')
	}
	if start_byte != 0 && start_byte != cur_len
		&& !rope_is_char_boundary_node(r.root, start_byte) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'rope slice start not on char boundary')
	}
	if end_byte != 0 && end_byte != cur_len && !rope_is_char_boundary_node(r.root, end_byte) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'rope slice end not on char boundary')
	}
	need := end_byte - start_byte
	if out.len < need {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if need == 0 {
		return 0
	}
	rope_copy_range_node(r.root, start_byte, end_byte, out.data, 0)
	return need
}

// to_string allocates a caller-owned NUL-terminated UTF-8 `string`.
pub fn (r &Rope) to_string() !string {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'rope is uninitialized')
	}
	n := r.byte_len()
	buf := unsafe { malloc_noscan(n + 1) }
	if buf == unsafe { nil } {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'allocation failed')
	}
	if n > 0 {
		rope_copy_range_node(r.root, 0, n, buf, 0)
	}
	unsafe {
		buf[n] = 0
		return tos(buf, n)
	}
}

// snapshot produces an independent isolated copy of the current rope state.
pub fn (r &Rope) snapshot() !Rope {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'rope is uninitialized')
	}
	return Rope{
		root:        rope_clone_node(r.root)
		chunk_size:  r.chunk_size
		max_bytes:   r.max_bytes
		initialized: true
	}
}

// destroy releases all heap storage owned by `r` (idempotent).
pub fn (mut r Rope) destroy() {
	if r.root != unsafe { nil } {
		rope_free_node(r.root)
		r.root = unsafe { nil }
	}
	r.chunk_size = 0
	r.max_bytes = 0
	r.initialized = false
}

// =============================================================================
// TextIndex
// =============================================================================

// LinePos represents a 0-based line and byte/rune column position.
pub struct LinePos {
pub:
	line      int
	col_bytes int
	col_runes int
}

// ByteRange represents a half-open byte range `[start, end)`.
pub struct ByteRange {
pub:
	start int
	end   int
}

// TextIndex is an immutable owned UTF-8 text buffer with an LF-only line table.
pub struct TextIndex {
mut:
	data        &u8 = unsafe { nil }
	b_len       int
	r_len       int
	line_starts memory.Buffer[int]
	line_cnt    int
	initialized bool
}

// new_text_index validates UTF-8 `content`, clones it, and builds the LF line table.
pub fn new_text_index(content string) !TextIndex {
	if !is_valid_utf8_ptr(content.str, content.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	n := content.len
	mut data := unsafe { nil }
	if n > 0 {
		data = unsafe { malloc_noscan(n) }
		if data == unsafe { nil } {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'allocation failed')
		}
		unsafe { C.memcpy(data, content.str, n) }
	}
	nl_count := count_lines_ptr(content.str, n)
	line_cnt := 1 + nl_count
	mut line_starts := alloc_buffer[int](line_cnt) or {
		if data != unsafe { nil } {
			unsafe { free(data) }
		}
		return err
	}
	line_starts.set(0, 0) or {
		line_starts.destroy()
		if data != unsafe { nil } {
			unsafe { free(data) }
		}
		return err
	}
	mut line_idx := 1
	for i in 0 .. n {
		if unsafe { content.str[i] } == `\n` {
			line_starts.set(line_idx, i + 1) or {
				line_starts.destroy()
				if data != unsafe { nil } {
					unsafe { free(data) }
				}
				return err
			}
			line_idx++
		}
	}
	return TextIndex{
		data:        data
		b_len:       n
		r_len:       count_runes_ptr(content.str, n)
		line_starts: line_starts
		line_cnt:    line_cnt
		initialized: true
	}
}

// line_at maps a valid UTF-8 `byte_offset` in `[0, byte_len]` to `LinePos`.
pub fn (t &TextIndex) line_at(byte_offset int) !LinePos {
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'text index is uninitialized')
	}
	if byte_offset < 0 || byte_offset > t.b_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'byte offset out of bounds')
	}
	if !is_char_boundary_ptr(t.data, t.b_len, byte_offset) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'byte offset not on char boundary')
	}
	mut lo := 0
	mut hi := t.line_cnt - 1
	for lo < hi {
		mid := lo + (hi - lo + 1) / 2
		start_mid := t.line_starts.at(mid) or { 0 }
		if start_mid <= byte_offset {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	line_start := t.line_starts.at(lo) or { 0 }
	col_bytes := byte_offset - line_start
	col_runes := if col_bytes > 0 {
		count_runes_ptr(unsafe { t.data + line_start }, col_bytes)
	} else {
		0
	}
	return LinePos{
		line:      lo
		col_bytes: col_bytes
		col_runes: col_runes
	}
}

// line_bounds returns the half-open `[start, end)` byte range of `line` (excluding `\n`).
pub fn (t &TextIndex) line_bounds(line int) !ByteRange {
	if !t.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'text index is uninitialized')
	}
	if line < 0 || line >= t.line_cnt {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'line index out of bounds')
	}
	start := t.line_starts.at(line) or { 0 }
	end := if line + 1 < t.line_cnt {
		(t.line_starts.at(line + 1) or { 0 }) - 1
	} else {
		t.b_len
	}
	return ByteRange{
		start: start
		end:   end
	}
}

// byte_len returns the total UTF-8 byte length.
pub fn (t &TextIndex) byte_len() int {
	if !t.initialized {
		return 0
	}
	return t.b_len
}

// rune_len returns the total Unicode scalar value count.
pub fn (t &TextIndex) rune_len() int {
	if !t.initialized {
		return 0
	}
	return t.r_len
}

// line_count returns the number of LF-delimited lines.
pub fn (t &TextIndex) line_count() int {
	if !t.initialized {
		return 0
	}
	return t.line_cnt
}

// destroy releases all heap storage owned by `t` (idempotent).
pub fn (mut t TextIndex) destroy() {
	if t.data != unsafe { nil } {
		unsafe { free(t.data) }
		t.data = unsafe { nil }
	}
	t.line_starts.destroy()
	t.b_len = 0
	t.r_len = 0
	t.line_cnt = 0
	t.initialized = false
}

// =============================================================================
// Interner & SymbolId
// =============================================================================

// SymbolId is an opaque handle bound to its originating `Interner` store.
pub struct SymbolId {
	store_id u64
	index    u32
}

// is_valid reports whether `id` has a non-zero `store_id`.
pub fn (id SymbolId) is_valid() bool {
	return id.store_id != 0
}

// index returns the 0-based symbol index encoded in `id`.
pub fn (id SymbolId) index() u32 {
	return id.index
}

// equals reports whether `id` and `other` have identical `store_id` and `index`.
pub fn (id SymbolId) equals(other SymbolId) bool {
	return id.store_id == other.store_id && id.index == other.index
}

// InternerConfig configures `Interner` symbol capacity, byte arena size, and hash seed.
pub struct InternerConfig {
pub:
	max_symbols int
	max_bytes   int
	seed        hash.HashSeed
}

// Interner is a bounded UTF-8 string deduplicator with a pre-allocated byte arena.
pub struct Interner {
mut:
	id          u64
	max_symbols int
	max_bytes   int
	count       int
	used        int
	phys_used   int
	bucket_cap  int
	hasher      hash.HashBuilder
	arena       memory.Buffer[u8]
	arena_ptr   &u8 = unsafe { nil }
	offsets     memory.Buffer[int]
	lengths     memory.Buffer[int]
	hashes      memory.Buffer[u64]
	buckets     memory.Buffer[int]
	initialized bool
}

fn next_pow2_at_least(n int) int {
	mut p := 4
	for p < n && p < (1 << 30) {
		p <<= 1
	}
	return p
}

// new_interner constructs an `Interner` with pre-allocated `max_bytes` arena and open-addressing index.
pub fn new_interner(cfg InternerConfig) !Interner {
	if cfg.max_symbols < 1 || cfg.max_bytes < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid interner config')
	}
	if cfg.max_symbols > (1 << 29) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_symbols too large')
	}
	id := next_interner_store_id()!
	bucket_cap := next_pow2_at_least(cfg.max_symbols * 2)
	mut phys_cap_u64 := u64(0)
	if sum := memory.checked_add_u64(u64(cfg.max_bytes), u64(cfg.max_symbols)) {
		phys_cap_u64 = sum
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'interner arena size overflow')
	}
	if phys_cap_u64 > u64(max_int) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'interner arena size overflow')
	}

	mut arena := alloc_buffer[u8](int(phys_cap_u64))!
	mut ok := false
	defer {
		if !ok {
			arena.destroy()
		}
	}
	arena_v := arena.as_view()!
	arena_addr := arena_v.address()!
	arena_ptr := unsafe { &u8(voidptr(arena_addr)) }

	mut offsets := alloc_buffer[int](cfg.max_symbols)!
	defer {
		if !ok {
			offsets.destroy()
		}
	}
	mut lengths := alloc_buffer[int](cfg.max_symbols)!
	defer {
		if !ok {
			lengths.destroy()
		}
	}
	mut hashes := alloc_buffer[u64](cfg.max_symbols)!
	defer {
		if !ok {
			hashes.destroy()
		}
	}
	mut buckets := alloc_buffer[int](bucket_cap)!
	defer {
		if !ok {
			buckets.destroy()
		}
	}
	buckets.fill(-1)!
	ok = true

	return Interner{
		id:          id
		max_symbols: cfg.max_symbols
		max_bytes:   cfg.max_bytes
		bucket_cap:  bucket_cap
		hasher:      hash.new_hash_builder(cfg.seed)
		arena:       arena
		arena_ptr:   arena_ptr
		offsets:     offsets
		lengths:     lengths
		hashes:      hashes
		buckets:     buckets
		initialized: true
	}
}

fn (it &Interner) match_symbol(sym_idx int, h u64, s string) bool {
	sym_h := it.hashes.at(sym_idx) or { return false }
	if sym_h != h {
		return false
	}
	sym_len := it.lengths.at(sym_idx) or { return false }
	if sym_len != s.len {
		return false
	}
	if sym_len == 0 {
		return true
	}
	sym_off := it.offsets.at(sym_idx) or { return false }
	for i in 0 .. sym_len {
		if unsafe { it.arena_ptr[sym_off + i] != s.str[i] } {
			return false
		}
	}
	return true
}

// intern validates UTF-8 `s`, returning an existing `SymbolId` or storing a new symbol.
pub fn (mut it Interner) intern(s string) !SymbolId {
	if !it.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'interner is uninitialized')
	}
	if !is_valid_utf8_ptr(s.str, s.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	h := it.hasher.hash_string(s)
	mask := u64(it.bucket_cap - 1)
	mut slot := int(h & mask)
	for {
		b := it.buckets.at(slot) or { -1 }
		if b == -1 {
			break
		}
		if it.match_symbol(b, h, s) {
			return SymbolId{
				store_id: it.id
				index:    u32(b)
			}
		}
		slot = (slot + 1) & int(mask)
	}
	if it.count >= it.max_symbols {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'interner max_symbols exceeded')
	}
	if s.len > it.max_bytes - it.used {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'interner max_bytes exceeded')
	}
	idx := it.count
	if s != '' {
		unsafe { C.memcpy(it.arena_ptr + it.phys_used, s.str, s.len) }
	}
	unsafe {
		it.arena_ptr[it.phys_used + s.len] = 0
	}
	it.offsets.set(idx, it.phys_used)!
	it.lengths.set(idx, s.len)!
	it.hashes.set(idx, h)!
	it.buckets.set(slot, idx)!
	it.phys_used += s.len + 1
	it.used += s.len
	it.count++
	return SymbolId{
		store_id: it.id
		index:    u32(idx)
	}
}

// lookup returns the `SymbolId` for `s` if present without mutating `it`.
pub fn (it &Interner) lookup(s string) ?SymbolId {
	if !it.initialized || !is_valid_utf8_ptr(s.str, s.len) {
		return none
	}
	h := it.hasher.hash_string(s)
	mask := u64(it.bucket_cap - 1)
	mut slot := int(h & mask)
	for {
		b := it.buckets.at(slot) or { return none }
		if b == -1 {
			return none
		}
		if it.match_symbol(b, h, s) {
			return SymbolId{
				store_id: it.id
				index:    u32(b)
			}
		}
		slot = (slot + 1) & int(mask)
	}
	return none
}

fn (it &Interner) validate_id(id SymbolId) !int {
	if !it.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'interner is uninitialized')
	}
	if !id.is_valid() {
		return errors.new_literal(err_invalid_symbol, .invalid_input, 'invalid symbol id')
	}
	if id.store_id != it.id {
		return errors.new_literal(err_store_mismatch, .conflict, 'symbol id belongs to another interner')
	}
	idx := int(id.index)
	if idx < 0 || idx >= it.count {
		return errors.new_literal(err_invalid_symbol, .invalid_input, 'symbol id out of range')
	}
	return idx
}

// resolve returns a borrowed `string` view into the interner arena (never free;
// valid until `Interner.destroy()`).
pub fn (it &Interner) resolve(id SymbolId) !string {
	idx := it.validate_id(id)!
	sym_len := it.lengths.at(idx)!
	if sym_len == 0 {
		return ''
	}
	sym_off := it.offsets.at(idx)!
	return unsafe { tos(it.arena_ptr + sym_off, sym_len) }
}

// copy_into copies the symbol's UTF-8 bytes into `out[0..n]`. Fails atomically
// with `err_buffer_too_small` leaving `out` unchanged if `out.len < n`.
pub fn (it &Interner) copy_into(id SymbolId, mut out []u8) !int {
	idx := it.validate_id(id)!
	sym_len := it.lengths.at(idx)!
	if out.len < sym_len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if sym_len > 0 {
		sym_off := it.offsets.at(idx)!
		unsafe { C.memcpy(out.data, it.arena_ptr + sym_off, sym_len) }
	}
	return sym_len
}

// contains_id reports whether `id` is a live symbol in `it`.
pub fn (it &Interner) contains_id(id SymbolId) bool {
	if !it.initialized || !id.is_valid() || id.store_id != it.id {
		return false
	}
	idx := int(id.index)
	return idx >= 0 && idx < it.count
}

// len returns the number of distinct interned symbols.
pub fn (it &Interner) len() int {
	if !it.initialized {
		return 0
	}
	return it.count
}

// used_bytes returns the number of arena bytes currently used.
pub fn (it &Interner) used_bytes() int {
	if !it.initialized {
		return 0
	}
	return it.used
}

// store_id returns the process-unique store identifier of `it`.
pub fn (it &Interner) store_id() u64 {
	if !it.initialized {
		return 0
	}
	return it.id
}

// destroy releases all heap storage owned by `it` (idempotent).
pub fn (mut it Interner) destroy() {
	it.arena.destroy()
	it.offsets.destroy()
	it.lengths.destroy()
	it.hashes.destroy()
	it.buckets.destroy()
	it.arena_ptr = unsafe { nil }
	it.id = 0
	it.max_symbols = 0
	it.max_bytes = 0
	it.count = 0
	it.used = 0
	it.phys_used = 0
	it.bucket_cap = 0
	it.initialized = false
}

// =============================================================================
// GapBuffer
// =============================================================================

// GapBufferConfig configures `GapBuffer` initial and maximum byte capacities.
pub struct GapBufferConfig {
pub:
	initial_cap int
	max_bytes   int
}

// GapBuffer is a cursor-centric editable UTF-8 buffer. Single owner (`destroy()` idempotent).
pub struct GapBuffer {
mut:
	buf         memory.Buffer[u8]
	buf_ptr     &u8 = unsafe { nil }
	cap_bytes   int
	max_bytes   int
	gap_start   int
	gap_end     int
	initialized bool
}

// new_gap_buffer constructs an empty `GapBuffer` with `1 <= initial_cap <= max_bytes`.
pub fn new_gap_buffer(cfg GapBufferConfig) !GapBuffer {
	if cfg.initial_cap < 1 || cfg.initial_cap > cfg.max_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid gap buffer config')
	}
	mut buf := alloc_buffer[u8](cfg.initial_cap)!
	mut ok := false
	defer {
		if !ok {
			buf.destroy()
		}
	}
	v := buf.as_view()!
	addr := v.address()!
	buf_ptr := unsafe { &u8(voidptr(addr)) }
	ok = true
	return GapBuffer{
		buf:         buf
		buf_ptr:     buf_ptr
		cap_bytes:   cfg.initial_cap
		max_bytes:   cfg.max_bytes
		gap_start:   0
		gap_end:     cfg.initial_cap
		initialized: true
	}
}

// cursor returns the current cursor byte offset.
pub fn (g &GapBuffer) cursor() int {
	if !g.initialized {
		return 0
	}
	return g.gap_start
}

// byte_len returns the current UTF-8 byte length.
pub fn (g &GapBuffer) byte_len() int {
	if !g.initialized {
		return 0
	}
	return g.gap_start + (g.cap_bytes - g.gap_end)
}

// cap returns the current allocated capacity in bytes.
pub fn (g &GapBuffer) cap() int {
	if !g.initialized {
		return 0
	}
	return g.cap_bytes
}

fn (g &GapBuffer) is_boundary(byte_pos int) bool {
	total := g.byte_len()
	if byte_pos == 0 || byte_pos == total {
		return true
	}
	if byte_pos < g.gap_start {
		return (unsafe { g.buf_ptr[byte_pos] } & 0xc0) != 0x80
	}
	phys := g.gap_end + (byte_pos - g.gap_start)
	return (unsafe { g.buf_ptr[phys] } & 0xc0) != 0x80
}

// move_cursor moves the cursor to `byte_pos` after validating bounds and UTF-8 boundary.
pub fn (mut g GapBuffer) move_cursor(byte_pos int) ! {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	total := g.byte_len()
	if byte_pos < 0 || byte_pos > total {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'cursor offset out of bounds')
	}
	if !g.is_boundary(byte_pos) {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'cursor offset not on char boundary')
	}
	if byte_pos < g.gap_start {
		delta := g.gap_start - byte_pos
		unsafe { C.memmove(g.buf_ptr + (g.gap_end - delta), g.buf_ptr + byte_pos, delta) }
		g.gap_start = byte_pos
		g.gap_end -= delta
	} else if byte_pos > g.gap_start {
		delta := byte_pos - g.gap_start
		unsafe { C.memmove(g.buf_ptr + g.gap_start, g.buf_ptr + g.gap_end, delta) }
		g.gap_start += delta
		g.gap_end += delta
	}
}

fn (mut g GapBuffer) ensure_gap(needed int) ! {
	gap_len := g.gap_end - g.gap_start
	if gap_len >= needed {
		return
	}
	cur_len := g.byte_len()
	min_cap := cur_len + needed
	mut new_cap := g.cap_bytes
	for new_cap < min_cap {
		if new_cap > g.max_bytes / 2 {
			new_cap = g.max_bytes
			break
		}
		new_cap *= 2
	}
	if new_cap < min_cap {
		new_cap = min_cap
	}
	mut new_buf := alloc_buffer[u8](new_cap)!
	mut ok := false
	defer {
		if !ok {
			new_buf.destroy()
		}
	}
	nv := new_buf.as_view()!
	naddr := nv.address()!
	new_ptr := unsafe { &u8(voidptr(naddr)) }
	if g.gap_start > 0 {
		unsafe { C.memcpy(new_ptr, g.buf_ptr, g.gap_start) }
	}
	after_len := g.cap_bytes - g.gap_end
	new_gap_end := new_cap - after_len
	if after_len > 0 {
		unsafe { C.memcpy(new_ptr + new_gap_end, g.buf_ptr + g.gap_end, after_len) }
	}
	ok = true
	g.buf.destroy()
	g.buf = new_buf
	g.buf_ptr = new_ptr
	g.cap_bytes = new_cap
	g.gap_end = new_gap_end
}

// insert validates UTF-8 `s` and `max_bytes`, inserts `s` at cursor, and advances cursor.
pub fn (mut g GapBuffer) insert(s string) ! {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	if !is_valid_utf8_ptr(s.str, s.len) {
		return errors.new_literal(err_invalid_utf8, .invalid_input, 'invalid utf-8 sequence')
	}
	cur_len := g.byte_len()
	if s.len > g.max_bytes - cur_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'gap buffer max_bytes exceeded')
	}
	if s == '' {
		return
	}
	g.ensure_gap(s.len)!
	unsafe { C.memcpy(g.buf_ptr + g.gap_start, s.str, s.len) }
	g.gap_start += s.len
}

// delete_before deletes `byte_count` bytes before the cursor if `cursor - byte_count` is a UTF-8 boundary.
pub fn (mut g GapBuffer) delete_before(byte_count int) ! {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	if byte_count < 0 || byte_count > g.gap_start {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'delete_before count out of bounds')
	}
	if byte_count == 0 {
		return
	}
	new_start := g.gap_start - byte_count
	if new_start > 0 && (unsafe { g.buf_ptr[new_start] } & 0xc0) == 0x80 {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'delete_before lands inside code point')
	}
	g.gap_start = new_start
}

// delete_after deletes `byte_count` bytes after the cursor if `cursor + byte_count` is a UTF-8 boundary.
pub fn (mut g GapBuffer) delete_after(byte_count int) ! {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	after_len := g.cap_bytes - g.gap_end
	if byte_count < 0 || byte_count > after_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'delete_after count out of bounds')
	}
	if byte_count == 0 {
		return
	}
	if byte_count < after_len && (unsafe { g.buf_ptr[g.gap_end + byte_count] } & 0xc0) == 0x80 {
		return errors.new_literal(err_not_char_boundary, .invalid_input, 'delete_after lands inside code point')
	}
	g.gap_end += byte_count
}

// copy_into copies all bytes into `out[0..byte_len]`. Fails atomically with
// `err_buffer_too_small` leaving `out` unchanged if `out.len < byte_len`.
pub fn (g &GapBuffer) copy_into(mut out []u8) !int {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	n := g.byte_len()
	if out.len < n {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if g.gap_start > 0 {
		unsafe { C.memcpy(out.data, g.buf_ptr, g.gap_start) }
	}
	after_len := g.cap_bytes - g.gap_end
	if after_len > 0 {
		unsafe { C.memcpy(&u8(out.data) + g.gap_start, g.buf_ptr + g.gap_end, after_len) }
	}
	return n
}

// to_string allocates a caller-owned NUL-terminated UTF-8 `string`.
pub fn (g &GapBuffer) to_string() !string {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'gap buffer is uninitialized')
	}
	n := g.byte_len()
	ptr := unsafe { malloc_noscan(n + 1) }
	if ptr == unsafe { nil } {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'allocation failed')
	}
	if g.gap_start > 0 {
		unsafe { C.memcpy(ptr, g.buf_ptr, g.gap_start) }
	}
	after_len := g.cap_bytes - g.gap_end
	if after_len > 0 {
		unsafe { C.memcpy(ptr + g.gap_start, g.buf_ptr + g.gap_end, after_len) }
	}
	unsafe {
		ptr[n] = 0
		return tos(ptr, n)
	}
}

// clear resets the gap buffer to empty while retaining allocated capacity.
pub fn (mut g GapBuffer) clear() {
	if !g.initialized {
		return
	}
	g.gap_start = 0
	g.gap_end = g.cap_bytes
}

// destroy releases all heap storage owned by `g` (idempotent).
pub fn (mut g GapBuffer) destroy() {
	g.buf.destroy()
	g.buf_ptr = unsafe { nil }
	g.cap_bytes = 0
	g.max_bytes = 0
	g.gap_start = 0
	g.gap_end = 0
	g.initialized = false
}
