// Module spatial provides UI-independent spatial indexes (SpatialGrid[T],
// bounded QuadTree[T], conservative Bvh[T]) and checked Morton Z-order
// encoding over minimal self-contained coordinate descriptors.
// Runtime dependencies: `memory`, `base.errors`, `math` only.
module spatial

import memory
import base.errors
import math

// Local stable error codes for module spatial (21000..21099).
pub const err_invalid_config = 21001
pub const err_uninitialized = 21002
pub const err_invalid_coords = 21003
pub const err_out_of_bounds = 21004
pub const err_limit_exceeded = 21005
pub const err_overflow = 21006
pub const err_buffer_too_small = 21007

pub const morton2_max_coord = u32(0xFFFF_FFFF)
pub const morton3_max_coord = u32(0x001F_FFFF)

const max_int_val = 0x7FFF_FFFF
const max_quad_depth = 20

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

fn is_finite_f64(x f64) bool {
	return !math.is_nan(x) && !math.is_inf(x, 0)
}

fn validate_bounds2(b Bounds2) ! {
	if !is_finite_f64(b.min_x) || !is_finite_f64(b.min_y) || !is_finite_f64(b.max_x)
		|| !is_finite_f64(b.max_y) {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'non-finite bounds2 coordinate')
	}
	if b.min_x > b.max_x || b.min_y > b.max_y {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'inverted bounds2')
	}
}

fn validate_world2(b Bounds2) ! {
	validate_bounds2(b)!
	dx := b.max_x - b.min_x
	dy := b.max_y - b.min_y
	if b.max_x <= b.min_x || b.max_y <= b.min_y || !is_finite_f64(dx) || !is_finite_f64(dy) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'world bounds must have strictly positive finite extent')
	}
}

fn validate_bounds3(b Bounds3) ! {
	if !is_finite_f64(b.min_x) || !is_finite_f64(b.min_y) || !is_finite_f64(b.min_z)
		|| !is_finite_f64(b.max_x) || !is_finite_f64(b.max_y) || !is_finite_f64(b.max_z) {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'non-finite bounds3 coordinate')
	}
	if b.min_x > b.max_x || b.min_y > b.max_y || b.min_z > b.max_z {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'inverted bounds3')
	}
}

fn validate_ray3(r Ray3) ! {
	if !is_finite_f64(r.ox) || !is_finite_f64(r.oy) || !is_finite_f64(r.oz)
		|| !is_finite_f64(r.dx) || !is_finite_f64(r.dy) || !is_finite_f64(r.dz)
		|| !is_finite_f64(r.t_min) || !is_finite_f64(r.t_max) {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'non-finite ray3 coordinate')
	}
	if r.dx == 0.0 && r.dy == 0.0 && r.dz == 0.0 {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'zero-length ray direction')
	}
	if r.t_min < 0.0 || r.t_min > r.t_max {
		return errors.new_literal(err_invalid_coords, .invalid_input, 'invalid ray t range')
	}
}

// Point2 is a 2D coordinate descriptor.
pub struct Point2 {
pub:
	x f64
	y f64
}

// Bounds2 is a 2D axis-aligned bounding box.
pub struct Bounds2 {
pub:
	min_x f64
	min_y f64
	max_x f64
	max_y f64
}

// new_bounds2 constructs a validated Bounds2, rejecting NaN/Inf and min > max.
pub fn new_bounds2(min_x f64, min_y f64, max_x f64, max_y f64) !Bounds2 {
	b := Bounds2{
		min_x: min_x
		min_y: min_y
		max_x: max_x
		max_y: max_y
	}
	validate_bounds2(b)!
	return b
}

// intersects reports closed inclusive overlap [min, max] between b and other.
pub fn (b Bounds2) intersects(other Bounds2) bool {
	return b.min_x <= other.max_x && b.max_x >= other.min_x && b.min_y <= other.max_y
		&& b.max_y >= other.min_y
}

// Bounds3 is a 3D axis-aligned bounding box.
pub struct Bounds3 {
pub:
	min_x f64
	min_y f64
	min_z f64
	max_x f64
	max_y f64
	max_z f64
}

// new_bounds3 constructs a validated Bounds3, rejecting NaN/Inf and min > max.
pub fn new_bounds3(min_x f64, min_y f64, min_z f64, max_x f64, max_y f64, max_z f64) !Bounds3 {
	b := Bounds3{
		min_x: min_x
		min_y: min_y
		min_z: min_z
		max_x: max_x
		max_y: max_y
		max_z: max_z
	}
	validate_bounds3(b)!
	return b
}

// intersects reports closed inclusive overlap [min, max] between b and other.
pub fn (b Bounds3) intersects(other Bounds3) bool {
	return b.min_x <= other.max_x && b.max_x >= other.min_x && b.min_y <= other.max_y
		&& b.max_y >= other.min_y && b.min_z <= other.max_z && b.max_z >= other.min_z
}

// Ray3 is a 3D ray with scalar fields for 0-leak -gc none compatibility.
pub struct Ray3 {
pub:
	ox    f64
	oy    f64
	oz    f64
	dx    f64
	dy    f64
	dz    f64
	t_min f64
	t_max f64
}

// new_ray3 constructs a validated Ray3, rejecting NaN/Inf, zero direction, and invalid t range.
pub fn new_ray3(ox f64, oy f64, oz f64, dx f64, dy f64, dz f64, t_min f64, t_max f64) !Ray3 {
	r := Ray3{
		ox:    ox
		oy:    oy
		oz:    oz
		dx:    dx
		dy:    dy
		dz:    dz
		t_min: t_min
		t_max: t_max
	}
	validate_ray3(r)!
	return r
}

fn part1by1(n u32) u64 {
	mut x := u64(n)
	x = (x | (x << 16)) & u64(0x0000_FFFF_0000_FFFF)
	x = (x | (x << 8)) & u64(0x00FF_00FF_00FF_00FF)
	x = (x | (x << 4)) & u64(0x0F0F_0F0F_0F0F_0F0F)
	x = (x | (x << 2)) & u64(0x3333_3333_3333_3333)
	x = (x | (x << 1)) & u64(0x5555_5555_5555_5555)
	return x
}

fn compact1by1(n u64) u32 {
	mut x := n & u64(0x5555_5555_5555_5555)
	x = (x | (x >> 1)) & u64(0x3333_3333_3333_3333)
	x = (x | (x >> 2)) & u64(0x0F0F_0F0F_0F0F_0F0F)
	x = (x | (x >> 4)) & u64(0x00FF_00FF_00FF_00FF)
	x = (x | (x >> 8)) & u64(0x0000_FFFF_0000_FFFF)
	x = (x | (x >> 16)) & u64(0x0000_0000_FFFF_FFFF)
	return u32(x)
}

fn part1by2(n u32) u64 {
	mut x := u64(n) & u64(0x1F_FFFF)
	x = (x | (x << 32)) & u64(0x001F_0000_0000_FFFF)
	x = (x | (x << 16)) & u64(0x001F_0000_FF00_00FF)
	x = (x | (x << 8)) & u64(0x100F_00F0_0F00_F00F)
	x = (x | (x << 4)) & u64(0x10C3_0C30_C30C_30C3)
	x = (x | (x << 2)) & u64(0x1249_2492_4924_9249)
	return x
}

fn compact1by2(n u64) u32 {
	mut x := n & u64(0x1249_2492_4924_9249)
	x = (x | (x >> 2)) & u64(0x10C3_0C30_C30C_30C3)
	x = (x | (x >> 4)) & u64(0x100F_00F0_0F00_F00F)
	x = (x | (x >> 8)) & u64(0x001F_0000_FF00_00FF)
	x = (x | (x >> 16)) & u64(0x001F_0000_0000_FFFF)
	x = (x | (x >> 32)) & u64(0x0000_0000_001F_FFFF)
	return u32(x)
}

// morton2 interleaves x (even bits) and y (odd bits) into a 64-bit Morton code.
pub fn morton2(x u32, y u32) u64 {
	return part1by1(x) | (part1by1(y) << 1)
}

// unmorton2 decodes a 64-bit Morton2 code into (x, y).
pub fn unmorton2(code u64) (u32, u32) {
	return compact1by1(code), compact1by1(code >> 1)
}

// morton2_bounded interleaves (x, y) after enforcing 1 <= bits <= 32 and axis limits.
pub fn morton2_bounded(x u32, y u32, bits u8) !u64 {
	if bits < 1 || bits > 32 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'morton2 bits must be in 1..32')
	}
	limit := u64(1) << bits
	if u64(x) >= limit || u64(y) >= limit {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'morton2 coordinate exceeds bit limit')
	}
	return morton2(x, y)
}

// morton3 interleaves x (3k), y (3k+1), z (3k+2) for 21-bit coordinates.
pub fn morton3(x u32, y u32, z u32) !u64 {
	if x > morton3_max_coord || y > morton3_max_coord || z > morton3_max_coord {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'morton3 coordinate exceeds 21-bit limit')
	}
	return part1by2(x) | (part1by2(y) << 1) | (part1by2(z) << 2)
}

// unmorton3 decodes a 63-bit Morton3 code into (x, y, z).
pub fn unmorton3(code u64) (u32, u32, u32) {
	return compact1by2(code), compact1by2(code >> 1), compact1by2(code >> 2)
}

// SpatialGridConfig configures a SpatialGrid[T].
pub struct SpatialGridConfig {
pub:
	world     Bounds2
	cols      int
	rows      int
	max_items int
}

// SpatialHit2 is a 2D spatial index entry returned by SpatialGrid and QuadTree.
pub struct SpatialHit2[T] {
pub:
	bounds Bounds2
	item   T
}

struct GridNode {
	item_idx int
	next     int
}

// SpatialGrid is a uniform 2D grid index with insertion-ID deduplication.
pub struct SpatialGrid[T] {
mut:
	world       Bounds2
	cols        int
	rows        int
	max_items   int
	item_len    int
	node_len    int
	node_cap    int
	items       memory.Buffer[SpatialHit2[T]]
	head        memory.Buffer[int]
	nodes       memory.Buffer[GridNode]
	initialized bool
}

// new_spatial_grid constructs a SpatialGrid[T] with validated world and dimensions.
pub fn new_spatial_grid[T](cfg SpatialGridConfig) !SpatialGrid[T] {
	validate_world2(cfg.world)!
	if cfg.cols < 1 || cfg.rows < 1 || cfg.max_items < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'spatial grid dimensions and max_items must be >= 1')
	}
	mut cell_count_u64 := u64(0)
	if prod := memory.checked_mul_u64(u64(cfg.cols), u64(cfg.rows)) {
		cell_count_u64 = prod
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'grid cell count overflow')
	}
	if cell_count_u64 > u64(max_int_val)
		|| !memory.check_array_metadata_cap(int(cell_count_u64), u64(sizeof(int))) {
		return errors.new_literal(err_overflow, .invalid_input, 'grid cell count overflow')
	}
	cell_count := int(cell_count_u64)
	mut items := alloc_buffer[SpatialHit2[T]](cfg.max_items)!
	mut ok := false
	defer {
		if !ok {
			items.destroy()
		}
	}
	mut head := alloc_buffer[int](cell_count)!
	defer {
		if !ok {
			head.destroy()
		}
	}
	head.fill(-1)!
	mut nodes := alloc_buffer[GridNode](cfg.max_items)!
	defer {
		if !ok {
			nodes.destroy()
		}
	}
	ok = true
	return SpatialGrid[T]{
		world:       cfg.world
		cols:        cfg.cols
		rows:        cfg.rows
		max_items:   cfg.max_items
		item_len:    0
		node_len:    0
		node_cap:    cfg.max_items
		items:       items
		head:        head
		nodes:       nodes
		initialized: true
	}
}

fn (g &SpatialGrid[T]) cell_range(b Bounds2) (int, int, int, int) {
	w := g.world.max_x - g.world.min_x
	h := g.world.max_y - g.world.min_y
	cx0 := if b.min_x < g.world.min_x { g.world.min_x } else { b.min_x }
	cy0 := if b.min_y < g.world.min_y { g.world.min_y } else { b.min_y }
	cx1 := if b.max_x > g.world.max_x { g.world.max_x } else { b.max_x }
	cy1 := if b.max_y > g.world.max_y { g.world.max_y } else { b.max_y }

	fx0 := math.floor(((cx0 - g.world.min_x) / w) * f64(g.cols))
	fx1 := math.floor(((cx1 - g.world.min_x) / w) * f64(g.cols))
	fy0 := math.floor(((cy0 - g.world.min_y) / h) * f64(g.rows))
	fy1 := math.floor(((cy1 - g.world.min_y) / h) * f64(g.rows))

	mut c0 := if is_finite_f64(fx0) { int(fx0) } else { 0 }
	mut c1 := if is_finite_f64(fx1) { int(fx1) } else { g.cols - 1 }
	mut r0 := if is_finite_f64(fy0) { int(fy0) } else { 0 }
	mut r1 := if is_finite_f64(fy1) { int(fy1) } else { g.rows - 1 }

	if c0 < 0 {
		c0 = 0
	} else if c0 >= g.cols {
		c0 = g.cols - 1
	}
	if c1 < 0 {
		c1 = 0
	} else if c1 >= g.cols {
		c1 = g.cols - 1
	}
	if c1 < c0 {
		c1 = c0
	}
	if r0 < 0 {
		r0 = 0
	} else if r0 >= g.rows {
		r0 = g.rows - 1
	}
	if r1 < 0 {
		r1 = 0
	} else if r1 >= g.rows {
		r1 = g.rows - 1
	}
	if r1 < r0 {
		r1 = r0
	}
	return c0, c1, r0, r1
}

fn (mut g SpatialGrid[T]) ensure_node_cap(needed int) ! {
	if needed <= g.node_cap {
		return
	}
	mut new_cap := g.node_cap
	if new_cap < 16 {
		new_cap = 16
	}
	for new_cap < needed {
		if doubled := memory.checked_mul_u64(u64(new_cap), 2) {
			if doubled > u64(max_int_val) {
				new_cap = max_int_val
				break
			}
			new_cap = int(doubled)
		} else {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'grid node capacity overflow')
		}
	}
	if new_cap < needed {
		return errors.new_literal(err_overflow, .invalid_input, 'grid node capacity overflow')
	}
	mut new_nodes := alloc_buffer[GridNode](new_cap)!
	for i in 0 .. g.node_len {
		n := g.nodes.at(i)!
		new_nodes.set(i, n)!
	}
	g.nodes.destroy()
	g.nodes = new_nodes
	g.node_cap = new_cap
}

// insert adds an item whose bounds intersect world into the grid.
pub fn (mut g SpatialGrid[T]) insert(bounds Bounds2, item T) ! {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'spatial grid is uninitialized')
	}
	validate_bounds2(bounds)!
	if !bounds.intersects(g.world) {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'item bounds outside grid world')
	}
	if g.item_len >= g.max_items {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'spatial grid max_items exceeded')
	}
	c0, c1, r0, r1 := g.cell_range(bounds)
	mut span_u64 := u64(0)
	if sp := memory.checked_mul_u64(u64(c1 - c0 + 1), u64(r1 - r0 + 1)) {
		span_u64 = sp
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'grid cell span overflow')
	}
	mut needed_u64 := u64(0)
	if nd := memory.checked_add_u64(u64(g.node_len), span_u64) {
		needed_u64 = nd
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'grid node count overflow')
	}
	if needed_u64 > u64(max_int_val) {
		return errors.new_literal(err_overflow, .invalid_input, 'grid node count overflow')
	}
	g.ensure_node_cap(int(needed_u64))!

	id := g.item_len
	g.items.set(id, SpatialHit2[T]{
		bounds: bounds
		item:   item
	})!
	g.item_len = id + 1

	for r := r0; r <= r1; r++ {
		row_base := r * g.cols
		for c := c0; c <= c1; c++ {
			cell := row_base + c
			prev_head := g.head.at(cell)!
			node_idx := g.node_len
			g.nodes.set(node_idx, GridNode{
				item_idx: id
				next:     prev_head
			})!
			g.head.set(cell, node_idx)!
			g.node_len = node_idx + 1
		}
	}
}

// query_into writes all unique matching items into out[0..n], failing atomically if out is too small.
pub fn (g &SpatialGrid[T]) query_into(query Bounds2, mut out []SpatialHit2[T]) !int {
	if !g.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'spatial grid is uninitialized')
	}
	validate_bounds2(query)!
	if g.item_len == 0 || !query.intersects(g.world) {
		return 0
	}
	c0, c1, r0, r1 := g.cell_range(query)
	words := (g.item_len + 63) / 64
	mut seen := alloc_buffer[u64](words)!
	defer {
		seen.destroy()
	}
	seen.fill(0)!

	mut count := 0
	for r := r0; r <= r1; r++ {
		row_base := r * g.cols
		for c := c0; c <= c1; c++ {
			mut node_idx := g.head.at(row_base + c)!
			for node_idx >= 0 {
				node := g.nodes.at(node_idx)!
				id := node.item_idx
				word_idx := id >> 6
				bit := u64(1) << u64(id & 63)
				w := seen.at(word_idx)!
				if (w & bit) == 0 {
					seen.set(word_idx, w | bit)!
					hit := g.items.at(id)!
					if hit.bounds.intersects(query) {
						count++
					}
				}
				node_idx = node.next
			}
		}
	}
	if out.len < count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if count == 0 {
		return 0
	}

	seen.fill(0)!
	mut written := 0
	for r := r0; r <= r1; r++ {
		row_base := r * g.cols
		for c := c0; c <= c1; c++ {
			mut node_idx := g.head.at(row_base + c)!
			for node_idx >= 0 {
				node := g.nodes.at(node_idx)!
				id := node.item_idx
				word_idx := id >> 6
				bit := u64(1) << u64(id & 63)
				w := seen.at(word_idx)!
				if (w & bit) == 0 {
					seen.set(word_idx, w | bit)!
					hit := g.items.at(id)!
					if hit.bounds.intersects(query) {
						out[written] = hit
						written++
					}
				}
				node_idx = node.next
			}
		}
	}
	return written
}

// len returns the number of inserted items.
pub fn (g &SpatialGrid[T]) len() int {
	if !g.initialized {
		return 0
	}
	return g.item_len
}

// cols returns the configured column count.
pub fn (g &SpatialGrid[T]) cols() int {
	if !g.initialized {
		return 0
	}
	return g.cols
}

// rows returns the configured row count.
pub fn (g &SpatialGrid[T]) rows() int {
	if !g.initialized {
		return 0
	}
	return g.rows
}

// clear removes all items while retaining allocated buffers.
pub fn (mut g SpatialGrid[T]) clear() {
	if !g.initialized {
		return
	}
	g.item_len = 0
	g.node_len = 0
	if _ := g.head.fill(-1) {
	} else {
		errors.destroy_error(err)
	}
}

// destroy releases all owned memory; idempotent.
pub fn (mut g SpatialGrid[T]) destroy() {
	if !g.initialized {
		return
	}
	g.items.destroy()
	g.head.destroy()
	g.nodes.destroy()
	g.item_len = 0
	g.node_len = 0
	g.node_cap = 0
	g.cols = 0
	g.rows = 0
	g.max_items = 0
	g.initialized = false
}

// QuadTreeConfig configures a bounded-depth QuadTree[T].
pub struct QuadTreeConfig {
pub:
	world      Bounds2
	max_depth  int
	bucket_cap int
	max_items  int
}

struct QuadNode {
mut:
	bounds Bounds2
	depth  int
	c0     int = -1
	c1     int = -1
	c2     int = -1
	c3     int = -1
	head   int = -1
	count  int
	split  bool
}

struct QuadEntry {
mut:
	item_idx int
	next     int
}

// QuadTree is a bounded-depth 2D quadtree with exact recall.
pub struct QuadTree[T] {
mut:
	world       Bounds2
	max_depth   int
	bucket_cap  int
	max_items   int
	item_len    int
	node_len    int
	node_cap    int
	items       memory.Buffer[SpatialHit2[T]]
	entries     memory.Buffer[QuadEntry]
	nodes       memory.Buffer[QuadNode]
	initialized bool
}

// new_quad_tree constructs a QuadTree[T] with validated world and depth bounds.
pub fn new_quad_tree[T](cfg QuadTreeConfig) !QuadTree[T] {
	validate_world2(cfg.world)!
	if cfg.max_depth < 1 || cfg.max_depth > max_quad_depth || cfg.bucket_cap < 1
		|| cfg.max_items < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid quadtree configuration')
	}
	mut items := alloc_buffer[SpatialHit2[T]](cfg.max_items)!
	mut ok := false
	defer {
		if !ok {
			items.destroy()
		}
	}
	mut entries := alloc_buffer[QuadEntry](cfg.max_items)!
	defer {
		if !ok {
			entries.destroy()
		}
	}
	init_nodes := if cfg.max_items < 16 { 16 } else { 64 }
	mut nodes := alloc_buffer[QuadNode](init_nodes)!
	defer {
		if !ok {
			nodes.destroy()
		}
	}
	nodes.set(0, QuadNode{
		bounds: cfg.world
		depth:  0
		c0:     -1
		c1:     -1
		c2:     -1
		c3:     -1
		head:   -1
		count:  0
		split:  false
	})!
	ok = true
	return QuadTree[T]{
		world:       cfg.world
		max_depth:   cfg.max_depth
		bucket_cap:  cfg.bucket_cap
		max_items:   cfg.max_items
		item_len:    0
		node_len:    1
		node_cap:    init_nodes
		items:       items
		entries:     entries
		nodes:       nodes
		initialized: true
	}
}

fn (mut q QuadTree[T]) ensure_node_cap(needed int) ! {
	if needed <= q.node_cap {
		return
	}
	mut new_cap := q.node_cap
	if new_cap < 16 {
		new_cap = 16
	}
	for new_cap < needed {
		if doubled := memory.checked_mul_u64(u64(new_cap), 2) {
			if doubled > u64(max_int_val) {
				new_cap = max_int_val
				break
			}
			new_cap = int(doubled)
		} else {
			errors.destroy_error(err)
			return errors.new_literal(err_overflow, .invalid_input, 'quadtree node capacity overflow')
		}
	}
	if new_cap < needed {
		return errors.new_literal(err_overflow, .invalid_input, 'quadtree node capacity overflow')
	}
	mut new_nodes := alloc_buffer[QuadNode](new_cap)!
	for i in 0 .. q.node_len {
		n := q.nodes.at(i)!
		new_nodes.set(i, n)!
	}
	q.nodes.destroy()
	q.nodes = new_nodes
	q.node_cap = new_cap
}

@[inline]
fn finite_midpoint(a f64, b f64) f64 {
	m := (a + b) * 0.5
	if is_finite_f64(m) {
		return m
	}
	return a * 0.5 + b * 0.5
}

fn quad_child_index(node Bounds2, item Bounds2) int {
	mid_x := finite_midpoint(node.min_x, node.max_x)
	mid_y := finite_midpoint(node.min_y, node.max_y)
	in_left := item.max_x <= mid_x
	in_right := !in_left && item.min_x >= mid_x
	in_bottom := item.max_y <= mid_y
	in_top := !in_bottom && item.min_y >= mid_y

	if in_left && in_bottom {
		return 0
	}
	if in_right && in_bottom {
		return 1
	}
	if in_left && in_top {
		return 2
	}
	if in_right && in_top {
		return 3
	}
	return -1
}

fn (mut q QuadTree[T]) split_node(node_idx int) ! {
	mut cur_idx := node_idx
	for {
		mut node := q.nodes.at(cur_idx)!
		if node.split || node.depth >= q.max_depth || node.count <= q.bucket_cap {
			return
		}
		q.ensure_node_cap(q.node_len + 4)!
		node = q.nodes.at(cur_idx)!
		mid_x := finite_midpoint(node.bounds.min_x, node.bounds.max_x)
		mid_y := finite_midpoint(node.bounds.min_y, node.bounds.max_y)
		child_depth := node.depth + 1
		base := q.node_len

		q.nodes.set(base + 0, QuadNode{
			bounds: Bounds2{node.bounds.min_x, node.bounds.min_y, mid_x, mid_y}
			depth:  child_depth
		})!
		q.nodes.set(base + 1, QuadNode{
			bounds: Bounds2{mid_x, node.bounds.min_y, node.bounds.max_x, mid_y}
			depth:  child_depth
		})!
		q.nodes.set(base + 2, QuadNode{
			bounds: Bounds2{node.bounds.min_x, mid_y, mid_x, node.bounds.max_y}
			depth:  child_depth
		})!
		q.nodes.set(base + 3, QuadNode{
			bounds: Bounds2{mid_x, mid_y, node.bounds.max_x, node.bounds.max_y}
			depth:  child_depth
		})!
		q.node_len = base + 4

		mut stay_head := -1
		mut stay_count := 0
		mut ent_idx := node.head
		for ent_idx >= 0 {
			mut ent := q.entries.at(ent_idx)!
			next_ent := ent.next
			hit := q.items.at(ent.item_idx)!
			ci := quad_child_index(node.bounds, hit.bounds)
			if ci < 0 {
				ent.next = stay_head
				q.entries.set(ent_idx, ent)!
				stay_head = ent_idx
				stay_count++
			} else {
				child_node_idx := base + ci
				mut child := q.nodes.at(child_node_idx)!
				ent.next = child.head
				q.entries.set(ent_idx, ent)!
				child.head = ent_idx
				child.count++
				q.nodes.set(child_node_idx, child)!
			}
			ent_idx = next_ent
		}

		node.c0 = base + 0
		node.c1 = base + 1
		node.c2 = base + 2
		node.c3 = base + 3
		node.head = stay_head
		node.count = stay_count
		node.split = true
		q.nodes.set(cur_idx, node)!

		mut next_split := -1
		for k in 0 .. 4 {
			c := q.nodes.at(base + k)!
			if c.count > q.bucket_cap && c.depth < q.max_depth {
				next_split = base + k
				break
			}
		}
		if next_split < 0 {
			return
		}
		cur_idx = next_split
	}
}

// insert adds an item whose bounds intersect world into the quadtree.
pub fn (mut q QuadTree[T]) insert(bounds Bounds2, item T) ! {
	if !q.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'quadtree is uninitialized')
	}
	validate_bounds2(bounds)!
	if !bounds.intersects(q.world) {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'item bounds outside quadtree world')
	}
	if q.item_len >= q.max_items {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'quadtree max_items exceeded')
	}

	mut cur_idx := 0
	for {
		node := q.nodes.at(cur_idx)!
		if !node.split {
			break
		}
		ci := quad_child_index(node.bounds, bounds)
		if ci < 0 {
			break
		}
		match ci {
			0 { cur_idx = node.c0 }
			1 { cur_idx = node.c1 }
			2 { cur_idx = node.c2 }
			else { cur_idx = node.c3 }
		}
	}

	mut target := q.nodes.at(cur_idx)!
	will_split := !target.split && target.count + 1 > q.bucket_cap && target.depth < q.max_depth
	if will_split {
		// Pre-ensure worst-case node capacity before mutating items/entries so failure is atomic.
		worst_case_nodes := 4 * (q.max_depth - target.depth)
		q.ensure_node_cap(q.node_len + worst_case_nodes)!
		target = q.nodes.at(cur_idx)!
	}

	id := q.item_len
	q.items.set(id, SpatialHit2[T]{
		bounds: bounds
		item:   item
	})!
	q.entries.set(id, QuadEntry{
		item_idx: id
		next:     target.head
	})!
	q.item_len = id + 1
	target.head = id
	target.count++
	q.nodes.set(cur_idx, target)!

	if will_split {
		q.split_node(cur_idx)!
	}
}

// query_into writes all matching items into out[0..n], failing atomically if out is too small.
pub fn (q &QuadTree[T]) query_into(query Bounds2, mut out []SpatialHit2[T]) !int {
	if !q.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'quadtree is uninitialized')
	}
	validate_bounds2(query)!
	if q.item_len == 0 || !query.intersects(q.world) {
		return 0
	}
	stack_cap := 4 * q.max_depth + 4
	mut stack := alloc_buffer[int](stack_cap)!
	defer {
		stack.destroy()
	}

	mut sp := 0
	stack.set(sp, 0)!
	sp++
	mut count := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := q.nodes.at(node_idx)!
		if !node.bounds.intersects(query) {
			continue
		}
		mut ent_idx := node.head
		for ent_idx >= 0 {
			ent := q.entries.at(ent_idx)!
			hit := q.items.at(ent.item_idx)!
			if hit.bounds.intersects(query) {
				count++
			}
			ent_idx = ent.next
		}
		if node.split {
			if node.c0 >= 0 && q.nodes.at(node.c0)!.bounds.intersects(query) {
				stack.set(sp, node.c0)!
				sp++
			}
			if node.c1 >= 0 && q.nodes.at(node.c1)!.bounds.intersects(query) {
				stack.set(sp, node.c1)!
				sp++
			}
			if node.c2 >= 0 && q.nodes.at(node.c2)!.bounds.intersects(query) {
				stack.set(sp, node.c2)!
				sp++
			}
			if node.c3 >= 0 && q.nodes.at(node.c3)!.bounds.intersects(query) {
				stack.set(sp, node.c3)!
				sp++
			}
		}
	}
	if out.len < count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if count == 0 {
		return 0
	}

	sp = 0
	stack.set(sp, 0)!
	sp++
	mut written := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := q.nodes.at(node_idx)!
		if !node.bounds.intersects(query) {
			continue
		}
		mut ent_idx := node.head
		for ent_idx >= 0 {
			ent := q.entries.at(ent_idx)!
			hit := q.items.at(ent.item_idx)!
			if hit.bounds.intersects(query) {
				out[written] = hit
				written++
			}
			ent_idx = ent.next
		}
		if node.split {
			if node.c0 >= 0 && q.nodes.at(node.c0)!.bounds.intersects(query) {
				stack.set(sp, node.c0)!
				sp++
			}
			if node.c1 >= 0 && q.nodes.at(node.c1)!.bounds.intersects(query) {
				stack.set(sp, node.c1)!
				sp++
			}
			if node.c2 >= 0 && q.nodes.at(node.c2)!.bounds.intersects(query) {
				stack.set(sp, node.c2)!
				sp++
			}
			if node.c3 >= 0 && q.nodes.at(node.c3)!.bounds.intersects(query) {
				stack.set(sp, node.c3)!
				sp++
			}
		}
	}
	return written
}

// len returns the number of inserted items.
pub fn (q &QuadTree[T]) len() int {
	if !q.initialized {
		return 0
	}
	return q.item_len
}

// max_depth returns the configured maximum split depth.
pub fn (q &QuadTree[T]) max_depth() int {
	if !q.initialized {
		return 0
	}
	return q.max_depth
}

// clear removes all items and resets the root node while retaining allocated buffers.
pub fn (mut q QuadTree[T]) clear() {
	if !q.initialized {
		return
	}
	q.item_len = 0
	q.node_len = 1
	if _ := q.nodes.set(0, QuadNode{
		bounds: q.world
		depth:  0
	}) {
	} else {
		errors.destroy_error(err)
	}
}

// destroy releases all owned memory; idempotent.
pub fn (mut q QuadTree[T]) destroy() {
	if !q.initialized {
		return
	}
	q.items.destroy()
	q.entries.destroy()
	q.nodes.destroy()
	q.item_len = 0
	q.node_len = 0
	q.node_cap = 0
	q.max_depth = 0
	q.bucket_cap = 0
	q.max_items = 0
	q.initialized = false
}

// BvhItem is an input 3D bounded item for Bvh[T].
pub struct BvhItem[T] {
pub:
	bounds Bounds3
	item   T
}

// BvhHit is a ray intersection hit returned by Bvh.intersect_into.
pub struct BvhHit[T] {
pub:
	t_near f64
	bounds Bounds3
	item   T
}

struct BvhEntry[T] {
	bounds   Bounds3
	item     T
	orig_idx int
}

struct BvhNode {
mut:
	bounds Bounds3
	left   int = -1
	right  int = -1
	start  int
	count  int
}

// Bvh is an immutable static 3D Bounding Volume Hierarchy.
pub struct Bvh[T] {
mut:
	item_len       int
	node_len       int
	max_leaf_items int
	entries        memory.Buffer[BvhEntry[T]]
	nodes          memory.Buffer[BvhNode]
	initialized    bool
}

fn bounds3_union(a Bounds3, b Bounds3) Bounds3 {
	return Bounds3{
		min_x: if a.min_x < b.min_x { a.min_x } else { b.min_x }
		min_y: if a.min_y < b.min_y { a.min_y } else { b.min_y }
		min_z: if a.min_z < b.min_z { a.min_z } else { b.min_z }
		max_x: if a.max_x > b.max_x { a.max_x } else { b.max_x }
		max_y: if a.max_y > b.max_y { a.max_y } else { b.max_y }
		max_z: if a.max_z > b.max_z { a.max_z } else { b.max_z }
	}
}

fn centroid_axis(b Bounds3, axis int) f64 {
	match axis {
		0 { return finite_midpoint(b.min_x, b.max_x) }
		1 { return finite_midpoint(b.min_y, b.max_y) }
		else { return finite_midpoint(b.min_z, b.max_z) }
	}
}

fn sort_bvh_entries_by_axis[T](mut entries memory.Buffer[BvhEntry[T]], start int, end int, axis int) ! {
	// In-place insertion sort / Shell sort over [start, end) to avoid extra heap allocation.
	n := end - start
	mut gap := n / 2
	for gap > 0 {
		for i := start + gap; i < end; i++ {
			temp := entries.at(i)!
			temp_c := centroid_axis(temp.bounds, axis)
			mut j := i
			for j >= start + gap {
				prev := entries.at(j - gap)!
				prev_c := centroid_axis(prev.bounds, axis)
				if prev_c < temp_c || (prev_c == temp_c && prev.orig_idx <= temp.orig_idx) {
					break
				}
				entries.set(j, prev)!
				j -= gap
			}
			entries.set(j, temp)!
		}
		gap /= 2
	}
}

struct BvhBuildState {
mut:
	node_len int
}

fn build_bvh_node[T](mut entries memory.Buffer[BvhEntry[T]], mut nodes memory.Buffer[BvhNode], mut st BvhBuildState, start int, end int, max_leaf_items int) !int {
	first := entries.at(start)!
	mut box := first.bounds
	for i := start + 1; i < end; i++ {
		e := entries.at(i)!
		box = bounds3_union(box, e.bounds)
	}
	count := end - start
	if count <= max_leaf_items {
		idx := st.node_len
		st.node_len = idx + 1
		nodes.set(idx, BvhNode{
			bounds: box
			left:   -1
			right:  -1
			start:  start
			count:  count
		})!
		return idx
	}

	dx := box.max_x - box.min_x
	dy := box.max_y - box.min_y
	dz := box.max_z - box.min_z
	mut axis := 0
	if dy > dx && dy >= dz {
		axis = 1
	} else if dz > dx && dz > dy {
		axis = 2
	}
	sort_bvh_entries_by_axis[T](mut entries, start, end, axis)!

	mid := start + count / 2
	idx := st.node_len
	st.node_len = idx + 1
	nodes.set(idx, BvhNode{
		bounds: box
	})!
	left_idx := build_bvh_node[T](mut entries, mut nodes, mut st, start, mid, max_leaf_items)!
	right_idx := build_bvh_node[T](mut entries, mut nodes, mut st, mid, end, max_leaf_items)!
	nodes.set(idx, BvhNode{
		bounds: box
		left:   left_idx
		right:  right_idx
		start:  0
		count:  0
	})!
	return idx
}

// new_bvh builds an immutable Bvh[T] over validated items.
pub fn new_bvh[T](items []BvhItem[T], max_leaf_items int) !Bvh[T] {
	if max_leaf_items < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_leaf_items must be >= 1')
	}
	for it in items {
		validate_bounds3(it.bounds)!
	}
	if items.len == 0 {
		return Bvh[T]{
			item_len:       0
			node_len:       0
			max_leaf_items: max_leaf_items
			initialized:    true
		}
	}
	mut max_nodes_u64 := u64(0)
	if prod := memory.checked_mul_u64(u64(items.len), 2) {
		max_nodes_u64 = prod
	} else {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'bvh node count overflow')
	}
	if max_nodes_u64 > u64(max_int_val) {
		return errors.new_literal(err_overflow, .invalid_input, 'bvh node count overflow')
	}
	mut entries := alloc_buffer[BvhEntry[T]](items.len)!
	mut ok := false
	defer {
		if !ok {
			entries.destroy()
		}
	}
	mut nodes := alloc_buffer[BvhNode](int(max_nodes_u64))!
	defer {
		if !ok {
			nodes.destroy()
		}
	}
	for i, it in items {
		entries.set(i, BvhEntry[T]{
			bounds:   it.bounds
			item:     it.item
			orig_idx: i
		})!
	}
	mut st := BvhBuildState{}
	_ = build_bvh_node[T](mut entries, mut nodes, mut st, 0, items.len, max_leaf_items)!
	ok = true
	return Bvh[T]{
		item_len:       items.len
		node_len:       st.node_len
		max_leaf_items: max_leaf_items
		entries:        entries
		nodes:          nodes
		initialized:    true
	}
}

fn ray_intersects_bounds3(r Ray3, b Bounds3) (bool, f64) {
	mut tmin := r.t_min
	mut tmax := r.t_max

	if r.dx == 0.0 {
		if r.ox < b.min_x || r.ox > b.max_x {
			return false, 0.0
		}
	} else {
		inv_x := 1.0 / r.dx
		mut t1 := if math.is_inf(inv_x, 0) {
			(b.min_x - r.ox) / r.dx
		} else {
			(b.min_x - r.ox) * inv_x
		}
		mut t2 := if math.is_inf(inv_x, 0) {
			(b.max_x - r.ox) / r.dx
		} else {
			(b.max_x - r.ox) * inv_x
		}
		if t1 > t2 {
			tmp := t1
			t1 = t2
			t2 = tmp
		}
		if t1 > tmin {
			tmin = t1
		}
		if t2 < tmax {
			tmax = t2
		}
		if tmin > tmax {
			return false, 0.0
		}
	}

	if r.dy == 0.0 {
		if r.oy < b.min_y || r.oy > b.max_y {
			return false, 0.0
		}
	} else {
		inv_y := 1.0 / r.dy
		mut t1 := if math.is_inf(inv_y, 0) {
			(b.min_y - r.oy) / r.dy
		} else {
			(b.min_y - r.oy) * inv_y
		}
		mut t2 := if math.is_inf(inv_y, 0) {
			(b.max_y - r.oy) / r.dy
		} else {
			(b.max_y - r.oy) * inv_y
		}
		if t1 > t2 {
			tmp := t1
			t1 = t2
			t2 = tmp
		}
		if t1 > tmin {
			tmin = t1
		}
		if t2 < tmax {
			tmax = t2
		}
		if tmin > tmax {
			return false, 0.0
		}
	}

	if r.dz == 0.0 {
		if r.oz < b.min_z || r.oz > b.max_z {
			return false, 0.0
		}
	} else {
		inv_z := 1.0 / r.dz
		mut t1 := if math.is_inf(inv_z, 0) {
			(b.min_z - r.oz) / r.dz
		} else {
			(b.min_z - r.oz) * inv_z
		}
		mut t2 := if math.is_inf(inv_z, 0) {
			(b.max_z - r.oz) / r.dz
		} else {
			(b.max_z - r.oz) * inv_z
		}
		if t1 > t2 {
			tmp := t1
			t1 = t2
			t2 = tmp
		}
		if t1 > tmin {
			tmin = t1
		}
		if t2 < tmax {
			tmax = t2
		}
		if tmin > tmax {
			return false, 0.0
		}
	}

	return true, tmin
}

fn sort_bvh_hits[T](mut out []BvhHit[T], mut orig_indices memory.Buffer[int], count int) ! {
	mut gap := count / 2
	for gap > 0 {
		for i := gap; i < count; i++ {
			hit_tmp := out[i]
			idx_tmp := orig_indices.at(i)!
			mut j := i
			for j >= gap {
				prev_hit := out[j - gap]
				prev_idx := orig_indices.at(j - gap)!
				if prev_hit.t_near < hit_tmp.t_near
					|| (prev_hit.t_near == hit_tmp.t_near && prev_idx <= idx_tmp) {
					break
				}
				out[j] = prev_hit
				orig_indices.set(j, prev_idx)!
				j -= gap
			}
			out[j] = hit_tmp
			orig_indices.set(j, idx_tmp)!
		}
		gap /= 2
	}
}

// intersect_into writes all ray hits in [ray.t_min, ray.t_max] into out[0..n]
// in deterministic ascending t_near order (ties broken by original input index).
pub fn (b &Bvh[T]) intersect_into(ray Ray3, mut out []BvhHit[T]) !int {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'bvh is uninitialized')
	}
	validate_ray3(ray)!
	if b.item_len == 0 {
		return 0
	}
	stack_cap := if b.node_len < 128 { 128 } else { b.node_len }
	mut stack := alloc_buffer[int](stack_cap)!
	defer {
		stack.destroy()
	}

	mut sp := 0
	stack.set(sp, 0)!
	sp++
	mut count := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := b.nodes.at(node_idx)!
		hit_box, _ := ray_intersects_bounds3(ray, node.bounds)
		if !hit_box {
			continue
		}
		if node.count > 0 {
			for i in node.start .. node.start + node.count {
				e := b.entries.at(i)!
				hit_item, _ := ray_intersects_bounds3(ray, e.bounds)
				if hit_item {
					count++
				}
			}
		} else {
			if node.right >= 0 {
				stack.set(sp, node.right)!
				sp++
			}
			if node.left >= 0 {
				stack.set(sp, node.left)!
				sp++
			}
		}
	}
	if out.len < count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if count == 0 {
		return 0
	}

	mut orig_indices := alloc_buffer[int](count)!
	defer {
		orig_indices.destroy()
	}
	sp = 0
	stack.set(sp, 0)!
	sp++
	mut written := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := b.nodes.at(node_idx)!
		hit_box, _ := ray_intersects_bounds3(ray, node.bounds)
		if !hit_box {
			continue
		}
		if node.count > 0 {
			for i in node.start .. node.start + node.count {
				e := b.entries.at(i)!
				hit_item, t_near := ray_intersects_bounds3(ray, e.bounds)
				if hit_item {
					out[written] = BvhHit[T]{
						t_near: t_near
						bounds: e.bounds
						item:   e.item
					}
					orig_indices.set(written, e.orig_idx)!
					written++
				}
			}
		} else {
			if node.right >= 0 {
				stack.set(sp, node.right)!
				sp++
			}
			if node.left >= 0 {
				stack.set(sp, node.left)!
				sp++
			}
		}
	}
	sort_bvh_hits[T](mut out, mut orig_indices, written)!
	return written
}

// query_bounds_into writes all items overlapping query into out[0..n], failing atomically if out is too small.
pub fn (b &Bvh[T]) query_bounds_into(query Bounds3, mut out []BvhItem[T]) !int {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'bvh is uninitialized')
	}
	validate_bounds3(query)!
	if b.item_len == 0 {
		return 0
	}
	stack_cap := if b.node_len < 128 { 128 } else { b.node_len }
	mut stack := alloc_buffer[int](stack_cap)!
	defer {
		stack.destroy()
	}

	mut sp := 0
	stack.set(sp, 0)!
	sp++
	mut count := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := b.nodes.at(node_idx)!
		if !node.bounds.intersects(query) {
			continue
		}
		if node.count > 0 {
			for i in node.start .. node.start + node.count {
				e := b.entries.at(i)!
				if e.bounds.intersects(query) {
					count++
				}
			}
		} else {
			if node.right >= 0 {
				stack.set(sp, node.right)!
				sp++
			}
			if node.left >= 0 {
				stack.set(sp, node.left)!
				sp++
			}
		}
	}
	if out.len < count {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
	}
	if count == 0 {
		return 0
	}

	sp = 0
	stack.set(sp, 0)!
	sp++
	mut written := 0
	for sp > 0 {
		sp--
		node_idx := stack.at(sp)!
		node := b.nodes.at(node_idx)!
		if !node.bounds.intersects(query) {
			continue
		}
		if node.count > 0 {
			for i in node.start .. node.start + node.count {
				e := b.entries.at(i)!
				if e.bounds.intersects(query) {
					out[written] = BvhItem[T]{
						bounds: e.bounds
						item:   e.item
					}
					written++
				}
			}
		} else {
			if node.right >= 0 {
				stack.set(sp, node.right)!
				sp++
			}
			if node.left >= 0 {
				stack.set(sp, node.left)!
				sp++
			}
		}
	}
	return written
}

// root_bounds returns the conservative root AABB, or none if the BVH is empty or uninitialized.
pub fn (b &Bvh[T]) root_bounds() ?Bounds3 {
	if !b.initialized || b.node_len == 0 {
		return none
	}
	if root := b.nodes.at(0) {
		return root.bounds
	} else {
		errors.destroy_error(err)
		return none
	}
}

// len returns the number of indexed items.
pub fn (b &Bvh[T]) len() int {
	if !b.initialized {
		return 0
	}
	return b.item_len
}

// node_count returns the number of BVH nodes (0 when empty).
pub fn (b &Bvh[T]) node_count() int {
	if !b.initialized {
		return 0
	}
	return b.node_len
}

// destroy releases all owned memory; idempotent.
pub fn (mut b Bvh[T]) destroy() {
	if !b.initialized {
		return
	}
	if b.item_len > 0 {
		b.entries.destroy()
		b.nodes.destroy()
	}
	b.item_len = 0
	b.node_len = 0
	b.max_leaf_items = 0
	b.initialized = false
}
