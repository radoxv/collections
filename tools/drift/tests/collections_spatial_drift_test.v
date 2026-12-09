module main

import drift_v
import collections.spatial
import base.errors
import math
import x.json2

fn run_spatial_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut int_ter := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut items_out := []json2.Any{}

	match op {
		'morton_bit_order' {
			in_x := u32(ctx.when_int(case_id, 'int_input')!)
			in_y := u32(ctx.when_int(case_id, 'int_arg')!)
			bits := u8(ctx.when_int(case_id, 'int_extra')!)
			c2 := spatial.morton2(in_x, in_y)
			int_out = i64(c2)
			c3 := spatial.morton3(3, 0, 1)!
			int_sec = i64(c3)
			cmax := spatial.morton2_bounded(spatial.morton2_max_coord, spatial.morton2_max_coord,
				bits)!
			bool_out = cmax == max_u64
			rx2, ry2 := spatial.unmorton2(c2)
			rx3, ry3, rz3 := spatial.unmorton3(c3)
			bool_sec = rx2 == in_x && ry2 == in_y && rx3 == 3 && ry3 == 0 && rz3 == 1
		}
		'morton3_overflow' {
			v := u32(ctx.when_int(case_id, 'int_input')!)
			if _ := spatial.morton3(v, 0, 0) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'spatial_nan_bounds' {
			if _ := spatial.new_bounds2(math.nan(), 0.0, 1.0, 1.0) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut zg := spatial.SpatialGrid[int]{}
			if _ := zg.insert(spatial.Bounds2{0.0, 0.0, 1.0, 1.0}, 1) {
			} else {
				bool_out = errors.code_of(err) == spatial.err_uninitialized
				errors.destroy_error(err)
			}
			zg.destroy()
		}
		'spatial_inverted_bounds' {
			if _ := spatial.new_bounds2(5.0, 0.0, 4.0, 1.0) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'spatial_grid_dedup' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			mut g := spatial.new_spatial_grid[int](spatial.SpatialGridConfig{
				world:     spatial.Bounds2{0.0, 0.0, 10.0, 10.0}
				cols:      4
				rows:      4
				max_items: lim
			})!
			defer {
				g.destroy()
			}
			g.insert(spatial.Bounds2{1.0, 1.0, 6.0, 6.0}, 7)!
			g.insert(spatial.Bounds2{1.0, 1.0, 6.0, 6.0}, 7)!
			g.insert(spatial.Bounds2{8.0, 8.0, 9.0, 9.0}, 9)!
			mut out := []spatial.SpatialHit2[int]{len: 4}
			defer {
				unsafe { out.free() }
			}
			n := g.query_into(spatial.Bounds2{2.0, 2.0, 4.0, 4.0}, mut out)!
			int_out = i64(n)
			items_out = []json2.Any{cap: n}
			for i in 0 .. n {
				items_out << json2.Any(i64(out[i].item))
			}
		}
		'spatial_grid_oob' {
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			mut g := spatial.new_spatial_grid[int](spatial.SpatialGridConfig{
				world:     spatial.Bounds2{0.0, 0.0, 10.0, 10.0}
				cols:      4
				rows:      4
				max_items: lim
			})!
			defer {
				g.destroy()
			}
			if _ := g.insert(spatial.Bounds2{20.0, 20.0, 25.0, 25.0}, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(g.len())
		}
		'spatial_query_into_small' {
			out_len := int(ctx.when_int(case_id, 'int_input')!)
			sentinel := int(ctx.when_int(case_id, 'int_arg')!)
			mut g := spatial.new_spatial_grid[int](spatial.SpatialGridConfig{
				world:     spatial.Bounds2{0.0, 0.0, 10.0, 10.0}
				cols:      4
				rows:      4
				max_items: 8
			})!
			defer {
				g.destroy()
			}
			g.insert(spatial.Bounds2{1.0, 1.0, 3.0, 3.0}, 10)!
			g.insert(spatial.Bounds2{1.5, 1.5, 3.5, 3.5}, 20)!
			mut out := []spatial.SpatialHit2[int]{len: out_len, init: spatial.SpatialHit2[int]{
				item: sentinel
			}}
			defer {
				unsafe { out.free() }
			}
			if _ := g.query_into(spatial.Bounds2{0.0, 0.0, 5.0, 5.0}, mut out) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			items_out = []json2.Any{cap: out_len}
			for i in 0 .. out_len {
				items_out << json2.Any(i64(out[i].item))
			}
		}
		'quad_tree_bounded' {
			max_d := int(ctx.when_int(case_id, 'int_input')!)
			b_cap := int(ctx.when_int(case_id, 'int_arg')!)
			lim := int(ctx.when_int(case_id, 'int_limit')!)
			mut qt := spatial.new_quad_tree[int](spatial.QuadTreeConfig{
				world:      spatial.Bounds2{0.0, 0.0, 100.0, 100.0}
				max_depth:  max_d
				bucket_cap: b_cap
				max_items:  lim
			})!
			defer {
				qt.destroy()
			}
			for i in 0 .. 4 {
				qt.insert(spatial.Bounds2{10.0, 10.0, 20.0, 20.0}, i + 1)!
			}
			qt.insert(spatial.Bounds2{80.0, 80.0, 90.0, 90.0}, 5)!
			qt.insert(spatial.Bounds2{82.0, 82.0, 88.0, 88.0}, 6)!
			int_out = i64(qt.len())
			mut out := []spatial.SpatialHit2[int]{len: 8}
			defer {
				unsafe { out.free() }
			}
			n := qt.query_into(spatial.Bounds2{5.0, 5.0, 25.0, 25.0}, mut out)!
			int_sec = i64(n)
			bool_out = qt.max_depth() == max_d
		}
		'bvh_ray_hit' {
			mut items := []spatial.BvhItem[int]{cap: 2}
			items << spatial.BvhItem[int]{
				bounds: spatial.Bounds3{0.0, 0.0, 3.0, 1.0, 1.0, 4.0}
				item:   3
			}
			items << spatial.BvhItem[int]{
				bounds: spatial.Bounds3{0.0, 0.0, 0.0, 1.0, 1.0, 1.0}
				item:   1
			}
			defer {
				unsafe { items.free() }
			}
			mut bvh := spatial.new_bvh[int](items, 1)!
			defer {
				bvh.destroy()
			}
			r_hit := spatial.new_ray3(0.0, 0.5, -1.0, -0.0, 0.0, 1.0, 0.0, 10.0)!
			mut hits := []spatial.BvhHit[int]{len: 4}
			defer {
				unsafe { hits.free() }
			}
			n := bvh.intersect_into(r_hit, mut hits)!
			int_out = i64(hits[0].t_near)
			int_sec = i64(hits[1].t_near)
			r_miss := spatial.new_ray3(2.0, 0.5, -1.0, -0.0, 0.0, 1.0, 0.0, 10.0)!
			int_ter = i64(bvh.intersect_into(r_miss, mut hits)!)
			items_out = []json2.Any{cap: n}
			for i in 0 .. n {
				items_out << json2.Any(i64(hits[i].item))
			}
		}
		'bvh_zero_ray' {
			if _ := spatial.new_ray3(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 10.0) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['int_tertiary'] = json2.Any(int_ter)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['items'] = json2.Any(items_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			if items_out.cap > 0 {
				items_out.free()
			}
			obs.free()
			if err_code != '' {
				err_code.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, []string{})
	}
}

fn test_collections_spatial_contract() ! {
	cases := [
		'morton2-and-morton3-bit-order-and-32bit-max',
		'morton3-axis-bit-limit-rejected',
		'spatial-nan-bounds-and-zero-value-rejected',
		'spatial-inverted-bounds-rejected',
		'spatial-grid-multicell-dedup-by-insertion-id',
		'spatial-grid-outside-world-rejected',
		'spatial-query-into-buffer-too-small-atomic',
		'quad-tree-bounded-depth-and-exact-recall',
		'bvh-parallel-neg-zero-ray-hit-distance-and-miss',
		'bvh-zero-direction-ray-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'collections-spatial'
		test:     'tools.drift.tests.collections_spatial_drift_test#test_collections_spatial_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_spatial_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
