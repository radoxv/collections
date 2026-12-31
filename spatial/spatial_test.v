module spatial

import base.errors
import math

fn test_morton2_and_morton3_vectors() ! {
	assert morton2(1, 0) == 1
	assert morton2(0, 1) == 2
	assert morton2(3, 5) == 39

	x2, y2 := unmorton2(39)
	assert x2 == 3 && y2 == 5

	max_code2 := morton2(morton2_max_coord, morton2_max_coord)
	assert max_code2 == max_u64
	mx2, my2 := unmorton2(max_code2)
	assert mx2 == morton2_max_coord && my2 == morton2_max_coord

	b32 := morton2_bounded(morton2_max_coord, morton2_max_coord, 32)!
	assert b32 == max_u64

	if _ := morton2_bounded(0, 0, 0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	if _ := morton2_bounded(0, 0, 33) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	if _ := morton2_bounded(4, 0, 2) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	assert morton3(1, 0, 0)! == 1
	assert morton3(0, 1, 0)! == 2
	assert morton3(0, 0, 1)! == 4
	assert morton3(3, 0, 1)! == 13
	assert morton3(1, 2, 1)! == 21

	max_code3 := morton3(morton3_max_coord, morton3_max_coord, morton3_max_coord)!
	mx3, my3, mz3 := unmorton3(max_code3)
	assert mx3 == morton3_max_coord && my3 == morton3_max_coord && mz3 == morton3_max_coord

	if _ := morton3(morton3_max_coord + 1, 0, 0) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}
}

fn test_descriptors_validation_and_intersects() ! {
	p := Point2{
		x: 1.5
		y: 2.5
	}
	assert p.x == 1.5 && p.y == 2.5

	// Zero-area point/edge bounds are valid items.
	pt_b := new_bounds2(2.0, 3.0, 2.0, 3.0)!
	edge_b := new_bounds2(2.0, 0.0, 2.0, 5.0)!
	assert pt_b.intersects(edge_b)

	// NaN / Inf / inverted Bounds2.
	if _ := new_bounds2(math.nan(), 0.0, 1.0, 1.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}
	if _ := new_bounds2(0.0, 0.0, math.inf(1), 1.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}
	if _ := new_bounds2(5.0, 0.0, 4.0, 1.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}

	// NaN / Inf / inverted Bounds3.
	b3 := new_bounds3(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)!
	b3_touch := new_bounds3(1.0, 1.0, 1.0, 2.0, 2.0, 2.0)!
	assert b3.intersects(b3_touch)

	if _ := new_bounds3(0.0, 0.0, 1.0, 1.0, 1.0, 0.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}

	// Ray3 validation.
	if _ := new_ray3(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 10.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}
	if _ := new_ray3(0.0, 0.0, 0.0, 1.0, 0.0, 0.0, -0.1, 10.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}
	if _ := new_ray3(0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 5.0, 2.0) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_coords
		errors.destroy_error(err)
	}
}

fn test_spatial_grid_dedup_oob_and_atomic_buffer() ! {
	// Zero-width world rejected.
	if mut g_bad := new_spatial_grid[int](SpatialGridConfig{
		world:     Bounds2{0.0, 0.0, 0.0, 10.0}
		cols:      4
		rows:      4
		max_items: 8
	}) {
		g_bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Infinite extent world rejected.
	if mut g_inf := new_spatial_grid[int](SpatialGridConfig{
		world:     Bounds2{-1e308, 0.0, 1e308, 10.0}
		cols:      4
		rows:      4
		max_items: 8
	}) {
		g_inf.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut g := new_spatial_grid[int](SpatialGridConfig{
		world:     Bounds2{0.0, 0.0, 10.0, 10.0}
		cols:      4
		rows:      4
		max_items: 4
	})!
	defer {
		g.destroy()
		g.destroy()
	}

	assert g.cols() == 4 && g.rows() == 4 && g.len() == 0

	// Two distinct inserts with identical payload 7 spanning multiple cells.
	g.insert(Bounds2{1.0, 1.0, 6.0, 6.0}, 7)!
	g.insert(Bounds2{1.0, 1.0, 6.0, 6.0}, 7)!
	// Partially overlapping world item is admitted.
	g.insert(Bounds2{8.0, 8.0, 15.0, 15.0}, 9)!

	// Completely outside world is rejected.
	if _ := g.insert(Bounds2{20.0, 20.0, 25.0, 25.0}, 11) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}
	assert g.len() == 3

	mut out := []SpatialHit2[int]{len: 4, init: SpatialHit2[int]{
		item: 99
	}}
	defer {
		unsafe { out.free() }
	}
	n := g.query_into(Bounds2{2.0, 2.0, 4.0, 4.0}, mut out)!
	assert n == 2
	assert out[0].item == 7 && out[1].item == 7
	// Sentinel tail untouched.
	assert out[2].item == 99 && out[3].item == 99

	// Buffer too small leaves out untouched.
	mut small := []SpatialHit2[int]{len: 1, init: SpatialHit2[int]{
		item: 99
	}}
	defer {
		unsafe { small.free() }
	}
	if _ := g.query_into(Bounds2{2.0, 2.0, 4.0, 4.0}, mut small) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert small[0].item == 99

	// Zero-value SpatialGrid fails closed.
	mut zg := SpatialGrid[int]{}
	if _ := zg.insert(Bounds2{0.0, 0.0, 1.0, 1.0}, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zg.clear()
	zg.destroy()

	g.clear()
	assert g.len() == 0
}

fn test_quad_tree_bounded_depth_and_coincident_boxes() ! {
	mut qt := new_quad_tree[int](QuadTreeConfig{
		world:      Bounds2{0.0, 0.0, 100.0, 100.0}
		max_depth:  4
		bucket_cap: 2
		max_items:  16
	})!
	defer {
		qt.destroy()
		qt.destroy()
	}

	// 4 identical coincident items + 2 elsewhere.
	for i in 0 .. 4 {
		qt.insert(Bounds2{10.0, 10.0, 20.0, 20.0}, i + 1)!
	}
	qt.insert(Bounds2{80.0, 80.0, 90.0, 90.0}, 5)!
	qt.insert(Bounds2{82.0, 82.0, 88.0, 88.0}, 6)!
	assert qt.len() == 6 && qt.max_depth() == 4

	mut out := []SpatialHit2[int]{len: 6, init: SpatialHit2[int]{
		item: -1
	}}
	defer {
		unsafe { out.free() }
	}
	n := qt.query_into(Bounds2{5.0, 5.0, 25.0, 25.0}, mut out)!
	assert n == 4
	assert out[4].item == -1

	// Zero-value QuadTree fails closed.
	mut zq := QuadTree[int]{}
	if _ := zq.query_into(Bounds2{0.0, 0.0, 1.0, 1.0}, mut out) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zq.clear()
	zq.destroy()
}

fn test_bvh_empty_parallel_neg_zero_and_ordering() ! {
	mut empty_items := []BvhItem[int]{}
	defer {
		unsafe { empty_items.free() }
	}
	mut empty_bvh := new_bvh[int](empty_items, 2)!
	defer {
		empty_bvh.destroy()
		empty_bvh.destroy()
	}
	assert empty_bvh.len() == 0
	assert empty_bvh.node_count() == 0
	assert empty_bvh.root_bounds() == none

	mut hits := []BvhHit[int]{len: 4}
	defer {
		unsafe { hits.free() }
	}
	r_ok := new_ray3(0.0, 0.5, -1.0, -0.0, 0.0, 1.0, 0.0, 10.0)!
	assert empty_bvh.intersect_into(r_ok, mut hits)! == 0

	mut items := []BvhItem[int]{cap: 2}
	items << BvhItem[int]{
		bounds: Bounds3{0.0, 0.0, 3.0, 1.0, 1.0, 4.0}
		item:   3
	}
	items << BvhItem[int]{
		bounds: Bounds3{0.0, 0.0, 0.0, 1.0, 1.0, 1.0}
		item:   1
	}
	defer {
		unsafe { items.free() }
	}
	mut bvh := new_bvh[int](items, 1)!
	defer {
		bvh.destroy()
	}
	assert bvh.len() == 2
	assert bvh.node_count() == 3
	assert bvh.root_bounds() != none

	n := bvh.intersect_into(r_ok, mut hits)!
	assert n == 2
	assert hits[0].item == 1 && hits[0].t_near == 1.0
	assert hits[1].item == 3 && hits[1].t_near == 4.0

	r_miss := new_ray3(2.0, 0.5, -1.0, -0.0, 0.0, 1.0, 0.0, 10.0)!
	assert bvh.intersect_into(r_miss, mut hits)! == 0

	// Buffer too small atomic.
	mut small_hits := []BvhHit[int]{len: 1, init: BvhHit[int]{
		item: 99
	}}
	defer {
		unsafe { small_hits.free() }
	}
	if _ := bvh.intersect_into(r_ok, mut small_hits) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert small_hits[0].item == 99

	// Zero-value Bvh fails closed.
	mut zb := Bvh[int]{}
	if _ := zb.intersect_into(r_ok, mut hits) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	zb.destroy()
}

// The view borrows the test's fixed array; slicing it directly would heap-copy it.
@[unsafe]
fn bvh_test_view[T](data &T, len int) []T {
	return unsafe {
		array{
			data:         data
			len:          len
			cap:          len
			element_size: sizeof(T)
			flags:        .nogrow | .nofree
		}
	}
}

fn test_bvh_subnormal_ray_slab_and_query_bounds_into() ! {
	d := math.ldexp(1.0, -1040)
	assert d > 0.0

	sub_storage := [BvhItem[int]{
		bounds: Bounds3{d, 0.0, 0.0, 2.0 * d, 1.0, 1.0}
		item:   7
	}]!
	sub_items := unsafe { bvh_test_view[BvhItem[int]](&sub_storage[0], sub_storage.len) }
	mut sub_bvh := new_bvh[int](sub_items, 1)!
	defer {
		sub_bvh.destroy()
	}

	mut hit_storage := [2]BvhHit[int]{}
	mut sub_hits := unsafe { bvh_test_view[BvhHit[int]](&hit_storage[0], hit_storage.len) }
	r_sub := new_ray3(0.0, 0.5, 0.5, d, 0.0, 0.0, 0.0, 10.0)!
	assert sub_bvh.intersect_into(r_sub, mut sub_hits)! == 1
	assert sub_hits[0].item == 7
	assert math.abs(sub_hits[0].t_near - 1.0) < 1e-9

	// Countergreen: query_bounds_into populates matching prefix and leaves sentinel tail untouched.
	q_storage := [
		BvhItem[int]{
			bounds: Bounds3{0.0, 0.0, 0.0, 1.0, 1.0, 1.0}
			item:   10
		},
		BvhItem[int]{
			bounds: Bounds3{10.0, 10.0, 10.0, 11.0, 11.0, 11.0}
			item:   20
		},
	]!
	q_items := unsafe { bvh_test_view[BvhItem[int]](&q_storage[0], q_storage.len) }
	mut q_bvh := new_bvh[int](q_items, 1)!
	defer {
		q_bvh.destroy()
	}

	mut out_storage := [2]BvhItem[int]{init: BvhItem[int]{
		item: -999
	}}
	mut out := unsafe { bvh_test_view[BvhItem[int]](&out_storage[0], out_storage.len) }
	cnt := q_bvh.query_bounds_into(Bounds3{0.2, 0.2, 0.2, 0.8, 0.8, 0.8}, mut out)!
	assert cnt == 1
	assert out[0].item == 10
	assert out[0].bounds == Bounds3{0.0, 0.0, 0.0, 1.0, 1.0, 1.0}
	assert out[1].item == -999
}

fn test_quadtree_and_bvh_large_finite_coords_midpoint_no_inf() ! {
	// Positive extreme coordinates where (min + max) overflows f64 to +Inf while (max - min) is finite.
	w_pos := new_bounds2(1e308, 1e308, 1.5e308, 1.5e308)!
	mut qt_pos := new_quad_tree[int](QuadTreeConfig{
		world:      w_pos
		max_depth:  4
		bucket_cap: 1
		max_items:  8
	})!
	defer {
		qt_pos.destroy()
	}
	b1 := new_bounds2(1.05e308, 1.05e308, 1.1e308, 1.1e308)!
	b2 := new_bounds2(1.3e308, 1.3e308, 1.4e308, 1.4e308)!
	qt_pos.insert(b1, 1)!
	qt_pos.insert(b2, 2)!
	// Disjoint items in bottom-left vs top-right must split cleanly in 1 level (5 nodes),
	// and every node bound must remain strictly finite and non-inverted.
	assert qt_pos.node_len == 5
	for i in 0 .. qt_pos.node_len {
		n := qt_pos.nodes.at(i)!
		validate_bounds2(n.bounds)!
	}
	mut out := []SpatialHit2[int]{len: 4}
	defer {
		unsafe { out.free() }
	}
	assert qt_pos.query_into(b1, mut out)! == 1 && out[0].item == 1
	assert qt_pos.query_into(b2, mut out)! == 1 && out[0].item == 2

	// Negative extreme coordinates where (min + max) overflows f64 to -Inf.
	w_neg := new_bounds2(-1.5e308, -1.5e308, -1e308, -1e308)!
	mut qt_neg := new_quad_tree[int](QuadTreeConfig{
		world:      w_neg
		max_depth:  4
		bucket_cap: 1
		max_items:  8
	})!
	defer {
		qt_neg.destroy()
	}
	bn1 := new_bounds2(-1.4e308, -1.4e308, -1.3e308, -1.3e308)!
	bn2 := new_bounds2(-1.1e308, -1.1e308, -1.05e308, -1.05e308)!
	qt_neg.insert(bn1, 11)!
	qt_neg.insert(bn2, 22)!
	assert qt_neg.node_len == 5
	for i in 0 .. qt_neg.node_len {
		n := qt_neg.nodes.at(i)!
		validate_bounds2(n.bounds)!
	}
	assert qt_neg.query_into(bn1, mut out)! == 1 && out[0].item == 11
	assert qt_neg.query_into(bn2, mut out)! == 1 && out[0].item == 22

	// BVH centroid must stay finite for extreme same-sign and opposite-sign coordinates.
	box_pos := new_bounds3(1e308, 1e308, 1e308, 1.5e308, 1.5e308, 1.5e308)!
	box_neg := new_bounds3(-1.5e308, -1.5e308, -1.5e308, -1e308, -1e308, -1e308)!
	box_span := new_bounds3(-1e308, -1e308, -1e308, 1e308, 1e308, 1e308)!
	for axis in 0 .. 3 {
		cp := centroid_axis(box_pos, axis)
		cn := centroid_axis(box_neg, axis)
		cs := centroid_axis(box_span, axis)
		assert is_finite_f64(cp) && cp >= 1e308 && cp <= 1.5e308
		assert is_finite_f64(cn) && cn >= -1.5e308 && cn <= -1e308
		assert is_finite_f64(cs) && cs == 0.0
	}

	// Ordinary finite pairs must stay bit-identical to (a + b) * 0.5 (zero 1-ULP drift).
	assert finite_midpoint(0.1, 0.7) == (0.1 + 0.7) * 0.5
	assert finite_midpoint(23.2, 59.5) == (23.2 + 59.5) * 0.5
	assert finite_midpoint(36.7, 46.0) == (36.7 + 46.0) * 0.5
	assert finite_midpoint(23.2, 59.5) == finite_midpoint(36.7, 46.0)

	// Degenerate, signed-zero, subnormal, and max_f64 endpoints stay finite and contained.
	assert finite_midpoint(-0.0, 0.0) == 0.0
	assert finite_midpoint(42.5, 42.5) == 42.5
	sub := math.ldexp(1.0, -1070)
	sub_mid := finite_midpoint(sub, 3.0 * sub)
	assert is_finite_f64(sub_mid) && sub_mid >= sub && sub_mid <= 3.0 * sub
	max_mid := finite_midpoint(math.max_f64, math.max_f64)
	assert is_finite_f64(max_mid) && max_mid == math.max_f64
	neg_max_mid := finite_midpoint(-math.max_f64, -math.max_f64)
	assert is_finite_f64(neg_max_mid) && neg_max_mid == -math.max_f64
}
