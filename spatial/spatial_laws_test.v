module spatial

struct LawRng {
mut:
	state u64
}

fn (mut r LawRng) next_u64() u64 {
	mut x := r.state
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	r.state = x
	return x
}

fn (mut r LawRng) next_unit_f64() f64 {
	return f64(r.next_u64() & u64(0xFFFF_FFFF)) / f64(u64(0x1_0000_0000))
}

fn oracle_slab_axis(o f64, d f64, bmin f64, bmax f64, mut tmin &f64, mut tmax &f64) bool {
	if d == 0.0 {
		return o >= bmin && o <= bmax
	}
	inv := 1.0 / d
	mut t1 := (bmin - o) * inv
	mut t2 := (bmax - o) * inv
	if t1 > t2 {
		tmp := t1
		t1 = t2
		t2 = tmp
	}
	unsafe {
		if t1 > *tmin {
			*tmin = t1
		}
		if t2 < *tmax {
			*tmax = t2
		}
		return *tmin <= *tmax
	}
}

fn oracle_ray_slab(r Ray3, b Bounds3) (bool, f64) {
	mut tmin := r.t_min
	mut tmax := r.t_max
	if !oracle_slab_axis(r.ox, r.dx, b.min_x, b.max_x, mut &tmin, mut &tmax) {
		return false, 0.0
	}
	if !oracle_slab_axis(r.oy, r.dy, b.min_y, b.max_y, mut &tmin, mut &tmax) {
		return false, 0.0
	}
	if !oracle_slab_axis(r.oz, r.dz, b.min_z, b.max_z, mut &tmin, mut &tmax) {
		return false, 0.0
	}
	return true, tmin
}

fn test_law_morton_bijection() ! {
	mut rng := LawRng{
		state: 0x9E37_79B9_7F4A_7C15
	}
	for _ in 0 .. 1000 {
		x := u32(rng.next_u64() & u64(0xFFFF_FFFF))
		y := u32(rng.next_u64() & u64(0xFFFF_FFFF))
		c2 := morton2(x, y)
		rx2, ry2 := unmorton2(c2)
		assert rx2 == x && ry2 == y

		x3 := u32(rng.next_u64() & u64(morton3_max_coord))
		y3 := u32(rng.next_u64() & u64(morton3_max_coord))
		z3 := u32(rng.next_u64() & u64(morton3_max_coord))
		c3 := morton3(x3, y3, z3)!
		rx3, ry3, rz3 := unmorton3(c3)
		assert rx3 == x3 && ry3 == y3 && rz3 == z3
	}
}

fn test_law_spatial_grid_and_quad_tree_exact_parity() ! {
	mut rng := LawRng{
		state: 0xD1B5_4A32_D192_ED03
	}
	world := Bounds2{0.0, 0.0, 100.0, 100.0}
	item_count := 80
	mut grid := new_spatial_grid[int](SpatialGridConfig{
		world:     world
		cols:      8
		rows:      8
		max_items: item_count
	})!
	defer {
		grid.destroy()
	}
	mut qt := new_quad_tree[int](QuadTreeConfig{
		world:      world
		max_depth:  6
		bucket_cap: 3
		max_items:  item_count
	})!
	defer {
		qt.destroy()
	}

	mut model := []SpatialHit2[int]{cap: item_count}
	defer {
		unsafe { model.free() }
	}
	for i in 0 .. item_count {
		x0 := rng.next_unit_f64() * 95.0
		y0 := rng.next_unit_f64() * 95.0
		dx := if i % 10 == 0 { 0.0 } else { rng.next_unit_f64() * 20.0 }
		dy := if i % 10 == 0 { 0.0 } else { rng.next_unit_f64() * 20.0 }
		b := Bounds2{x0, y0, x0 + dx, y0 + dy}
		payload := i % 7
		grid.insert(b, payload)!
		qt.insert(b, payload)!
		model << SpatialHit2[int]{
			bounds: b
			item:   payload
		}
	}

	mut g_out := []SpatialHit2[int]{len: item_count}
	defer {
		unsafe { g_out.free() }
	}
	mut q_out := []SpatialHit2[int]{len: item_count}
	defer {
		unsafe { q_out.free() }
	}
	mut expected := []int{len: item_count}
	defer {
		unsafe { expected.free() }
	}

	for _ in 0 .. 120 {
		qx0 := rng.next_unit_f64() * 90.0
		qy0 := rng.next_unit_f64() * 90.0
		q := Bounds2{qx0, qy0, qx0 + rng.next_unit_f64() * 35.0, qy0 + rng.next_unit_f64() * 35.0}

		mut exp_count := 0
		for m in model {
			if m.bounds.intersects(q) {
				expected[exp_count] = m.item
				exp_count++
			}
		}

		gn := grid.query_into(q, mut g_out)!
		qn := qt.query_into(q, mut q_out)!
		assert gn == exp_count
		assert qn == exp_count

		mut g_sum := 0
		for k in 0 .. gn {
			assert g_out[k].bounds.intersects(q)
			g_sum += g_out[k].item
		}
		mut q_sum := 0
		for k in 0 .. qn {
			assert q_out[k].bounds.intersects(q)
			q_sum += q_out[k].item
		}
		mut e_sum := 0
		for k in 0 .. exp_count {
			e_sum += expected[k]
		}
		assert g_sum == e_sum
		assert q_sum == e_sum
	}
}

fn test_law_bvh_ray_and_bounds_exact_parity() ! {
	mut rng := LawRng{
		state: 0xA5A5_5A5A_1234_5678
	}
	item_count := 64
	mut items := []BvhItem[int]{cap: item_count}
	defer {
		unsafe { items.free() }
	}
	for i in 0 .. item_count {
		x0 := rng.next_unit_f64() * 20.0 - 10.0
		y0 := rng.next_unit_f64() * 20.0 - 10.0
		z0 := rng.next_unit_f64() * 20.0 - 10.0
		b := Bounds3{x0, y0, z0, x0 + rng.next_unit_f64() * 4.0, y0 + rng.next_unit_f64() * 4.0, z0 + rng.next_unit_f64() * 4.0}
		items << BvhItem[int]{
			bounds: b
			item:   i
		}
	}

	mut bvh := new_bvh[int](items, 2)!
	defer {
		bvh.destroy()
	}

	mut hits := []BvhHit[int]{len: item_count}
	defer {
		unsafe { hits.free() }
	}
	mut b_hits := []BvhItem[int]{len: item_count}
	defer {
		unsafe { b_hits.free() }
	}
	mut exp_ids := []int{len: item_count}
	defer {
		unsafe { exp_ids.free() }
	}
	mut exp_ts := []f64{len: item_count}
	defer {
		unsafe { exp_ts.free() }
	}

	for r_idx in 0 .. 80 {
		ox := rng.next_unit_f64() * 24.0 - 12.0
		oy := rng.next_unit_f64() * 24.0 - 12.0
		oz := -15.0
		dx := if r_idx % 4 == 0 { -0.0 } else { rng.next_unit_f64() * 2.0 - 1.0 }
		dy := if r_idx % 4 == 0 { 0.0 } else { rng.next_unit_f64() * 2.0 - 1.0 }
		dz := 1.0
		ray := new_ray3(ox, oy, oz, dx, dy, dz, 0.0, 50.0)!

		mut exp_count := 0
		for it in items {
			ok, t := oracle_ray_slab(ray, it.bounds)
			if ok {
				exp_ids[exp_count] = it.item
				exp_ts[exp_count] = t
				exp_count++
			}
		}
		for i in 0 .. exp_count {
			for j := i + 1; j < exp_count; j++ {
				if exp_ts[j] < exp_ts[i] || (exp_ts[j] == exp_ts[i] && exp_ids[j] < exp_ids[i]) {
					tt := exp_ts[i]
					exp_ts[i] = exp_ts[j]
					exp_ts[j] = tt
					ii := exp_ids[i]
					exp_ids[i] = exp_ids[j]
					exp_ids[j] = ii
				}
			}
		}

		bn := bvh.intersect_into(ray, mut hits)!
		assert bn == exp_count
		for k in 0 .. bn {
			assert hits[k].item == exp_ids[k]
			assert hits[k].t_near == exp_ts[k]
		}

		qb := Bounds3{ox - 3.0, oy - 3.0, -5.0, ox + 3.0, oy + 3.0, 5.0}
		mut qb_exp := 0
		for it in items {
			if it.bounds.intersects(qb) {
				qb_exp++
			}
		}
		qbn := bvh.query_bounds_into(qb, mut b_hits)!
		assert qbn == qb_exp
	}
}
