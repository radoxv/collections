module bitset

import base.errors

fn assert_bs_test(bs &BitSet, idx int, expected bool) ! {
	got := bs.test(idx)!
	assert got == expected
}

fn assert_bs_subset(a &BitSet, b &BitSet, expected bool) ! {
	got := a.is_subset_of(b)!
	assert got == expected
}

fn assert_bm_add(mut bm Bitmap, id u32, expected bool) ! {
	got := bm.add(id)!
	assert got == expected
}

fn assert_bm_remove(mut bm Bitmap, id u32, expected bool) ! {
	got := bm.remove(id)!
	assert got == expected
}

fn test_bit_set_invalid_config_and_zero_value() {
	if mut b := new_bit_set(0) {
		b.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	if mut b := new_bit_set(-5) {
		b.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut z := BitSet{}
	assert !z.is_valid()
	assert z.universe() == 0
	assert z.count() == 0
	if _ := z.set(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z.test(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	z.clear()
	z.destroy()
	z.destroy()
}

fn test_bit_set_universes_and_trailing_masking() ! {
	universes := [1, 7, 63, 64, 65, 130]!
	for u in universes {
		mut bs := new_bit_set(u)!
		assert bs.is_valid()
		assert bs.universe() == u
		assert bs.count() == 0

		for i in 0 .. u {
			bs.set(i)!
		}
		assert bs.count() == u

		// Verify trailing unused bits in the final word are strictly 0.
		rem := u & 63
		if rem != 0 {
			last_word := unsafe { bs.words[bs.word_count - 1] }
			assert (last_word >> u64(rem)) == 0
		}

		// Verify OOB rejected atomically.
		if _ := bs.set(-1) {
			assert false
		} else {
			assert errors.code_of(err) == err_out_of_bounds
			errors.destroy_error(err)
		}
		if _ := bs.set(u) {
			assert false
		} else {
			assert errors.code_of(err) == err_out_of_bounds
			errors.destroy_error(err)
		}
		if _ := bs.test(u) {
			assert false
		} else {
			assert errors.code_of(err) == err_out_of_bounds
			errors.destroy_error(err)
		}
		assert bs.count() == u

		// Toggle and clear_bit.
		bs.toggle(0)!
		assert_bs_test(&bs, 0, false)!
		assert bs.count() == u - 1
		bs.toggle(0)!
		assert_bs_test(&bs, 0, true)!
		bs.clear_bit(u - 1)!
		assert_bs_test(&bs, u - 1, false)!
		assert bs.count() == u - 1

		// Iterator yields ascending indices < u.
		mut it := bs.iter()
		mut seen := 0
		for {
			idx := it.next() or { break }
			assert idx >= 0 && idx < u - 1
			assert idx == seen
			seen++
		}
		assert seen == u - 1

		bs.clear()
		assert bs.count() == 0
		bs.destroy()
		bs.destroy()
	}
}

fn test_bit_set_algebra_and_intersection_into() ! {
	mut a := new_bit_set(70)!
	defer {
		a.destroy()
	}
	mut b := new_bit_set(70)!
	defer {
		b.destroy()
	}
	mut out := new_bit_set(70)!
	defer {
		out.destroy()
	}

	a.set(1)!
	a.set(5)!
	a.set(64)!
	a.set(69)!

	b.set(5)!
	b.set(64)!
	b.set(68)!

	mut inter := a.intersection(&b)!
	defer {
		inter.destroy()
	}
	assert inter.count() == 2
	assert_bs_test(&inter, 5, true)!
	assert_bs_test(&inter, 64, true)!

	a.intersection_into(&b, mut out)!
	assert out.equals(&inter)

	mut uni := a.union_with(&b)!
	defer {
		uni.destroy()
	}
	assert uni.count() == 5

	mut diff := a.difference(&b)!
	defer {
		diff.destroy()
	}
	assert diff.count() == 2
	assert_bs_test(&diff, 1, true)!
	assert_bs_test(&diff, 69, true)!

	mut sym := a.symmetric_difference(&b)!
	defer {
		sym.destroy()
	}
	assert sym.count() == 3
	assert_bs_test(&sym, 1, true)!
	assert_bs_test(&sym, 68, true)!
	assert_bs_test(&sym, 69, true)!

	assert_bs_subset(&inter, &a, true)!
	assert_bs_subset(&inter, &b, true)!
	assert_bs_subset(&a, &b, false)!

	// Universe mismatch rejected.
	mut c := new_bit_set(32)!
	defer {
		c.destroy()
	}
	if mut bad := a.intersection(&c) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_universe_mismatch
		errors.destroy_error(err)
	}
	if _ := a.intersection_into(&c, mut out) {
		assert false
	} else {
		assert errors.code_of(err) == err_universe_mismatch
		errors.destroy_error(err)
	}
	if _ := a.is_subset_of(&c) {
		assert false
	} else {
		assert errors.code_of(err) == err_universe_mismatch
		errors.destroy_error(err)
	}
}

fn test_bitmap_canonical_promotion_demotion_and_eviction() ! {
	mut bm := new_bitmap(BitmapConfig{ max_containers: 16 })!
	defer {
		bm.destroy()
	}
	assert bm.is_canonical()
	assert bm.container_count() == 0

	// Insert 4096 elements -> stays array container.
	for i in 0 .. roaring_array_max_card {
		assert_bm_add(mut bm, u32(i), true)!
	}
	assert bm.cardinality() == u64(roaring_array_max_card)
	assert bm.container_count() == 1
	assert bm.is_canonical()
	assert unsafe { bm.containers[0].kind == .array_kind }

	// Duplicate add returns false.
	assert_bm_add(mut bm, 42, false)!

	// 4097th element -> promotes to dense bitmap container.
	assert_bm_add(mut bm, u32(roaring_array_max_card), true)!
	assert bm.cardinality() == u64(roaring_array_max_card + 1)
	assert bm.is_canonical()
	assert unsafe { bm.containers[0].kind == .bitmap_kind }

	// Removing 4097th element -> demotes back to array container.
	assert_bm_remove(mut bm, u32(roaring_array_max_card), true)!
	assert bm.cardinality() == u64(roaring_array_max_card)
	assert bm.is_canonical()
	assert unsafe { bm.containers[0].kind == .array_kind }

	// Remove remaining elements -> empty container evicted immediately.
	for i in 0 .. roaring_array_max_card {
		assert_bm_remove(mut bm, u32(i), true)!
	}
	assert bm.cardinality() == 0
	assert bm.container_count() == 0
	assert bm.is_canonical()
	assert_bm_remove(mut bm, 0, false)!
}

fn test_bitmap_max_containers_and_set_ops() ! {
	if mut bad := new_bitmap(BitmapConfig{ max_containers: 0 }) {
		bad.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	mut limited := new_bitmap(BitmapConfig{ max_containers: 1 })!
	defer {
		limited.destroy()
	}
	assert_bm_add(mut limited, 1, true)!
	if _ := limited.add(70000) {
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}
	assert limited.cardinality() == 1
	assert limited.container_count() == 1

	mut a := new_bitmap(BitmapConfig{ max_containers: 16 })!
	defer {
		a.destroy()
	}
	mut b := new_bitmap(BitmapConfig{ max_containers: 16 })!
	defer {
		b.destroy()
	}
	a_ids := [u32(1), 70000, 140000]!
	for id in a_ids {
		assert_bm_add(mut a, id, true)!
	}
	b_ids := [u32(70000), 140000, 210000]!
	for id in b_ids {
		assert_bm_add(mut b, id, true)!
	}

	mut inter := a.intersection(&b)!
	defer {
		inter.destroy()
	}
	assert inter.cardinality() == 2
	assert inter.contains(70000)
	assert inter.contains(140000)
	assert inter.is_canonical()

	mut uni := a.union_with(&b)!
	defer {
		uni.destroy()
	}
	assert uni.cardinality() == 4
	assert uni.is_canonical()

	mut diff := a.difference(&b)!
	defer {
		diff.destroy()
	}
	assert diff.cardinality() == 1
	assert diff.contains(1)
	assert diff.is_canonical()

	// union_with exceeding max_containers fails atomically.
	if mut over := limited.union_with(&b) {
		over.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}

	// Iterator ascending across multiple containers.
	mut it := uni.iter()
	expected := [u32(1), 70000, 140000, 210000]!
	mut idx := 0
	for {
		val := it.next() or { break }
		assert val == expected[idx]
		idx++
	}
	assert idx == expected.len

	uni.clear()
	assert uni.cardinality() == 0
	assert uni.container_count() == 0
	assert uni.is_canonical()
}

fn test_rank_and_select_index_independence() ! {
	mut bs := new_bit_set(130)!
	bs.set(2)!
	bs.set(65)!
	bs.set(129)!

	mut rk := new_rank_index(&bs)!
	defer {
		rk.destroy()
	}
	mut sel := new_select_index(&bs)!
	defer {
		sel.destroy()
	}

	// Mutate and destroy source BitSet; indexes must remain valid and unaffected.
	bs.set(0)!
	bs.clear_bit(65)!
	bs.destroy()

	assert rk.universe() == 130
	assert rk.total_ones() == 3
	assert rk.rank(0)! == 0
	assert rk.rank(2)! == 0
	assert rk.rank(3)! == 1
	assert rk.rank(65)! == 1
	assert rk.rank(66)! == 2
	assert rk.rank(130)! == 3
	if _ := rk.rank(131) {
		assert false
	} else {
		assert errors.code_of(err) == err_out_of_bounds
		errors.destroy_error(err)
	}

	assert sel.universe() == 130
	assert sel.total_ones() == 3
	assert sel.select(0)? == 2
	assert sel.select(1)? == 65
	assert sel.select(2)? == 129
	assert sel.select(3) == none
	assert sel.select(-1) == none
	assert sel.total_zeros() == 127
	assert sel.select_zero(0)? == 0
	assert sel.select_zero(1)? == 1
	assert sel.select_zero(2)? == 3
	assert sel.select_zero(126)? == 128
	assert sel.select_zero(127) == none
	assert sel.select_zero(-1) == none
}

fn bm_add_ignore(mut bm Bitmap, id u32) ! {
	_ = bm.add(id)!
}

fn test_bitmap_galloping_intersection_boundaries() ! {
	mut small := new_bitmap(BitmapConfig{ max_containers: 64 })!
	defer {
		small.destroy()
	}
	mut large := new_bitmap(BitmapConfig{ max_containers: 512 })!
	defer {
		large.destroy()
	}
	// Populate large array container (card = 4096) including extremes 0 and 65535.
	for i in 0 .. 4095 {
		bm_add_ignore(mut large, u32(i * 16))!
	}
	bm_add_ignore(mut large, u32(65535))!
	// Also populate 128 extra high containers to exercise container-key galloping.
	for c in 1 .. 129 {
		bm_add_ignore(mut large, (u32(c) << 16) | u32(7))!
	}
	assert large.is_canonical()

	// Small has 4 elements in container 0 (ratio = 1024 >> gallop_ratio_threshold)
	// plus 1 element in container 128.
	bm_add_ignore(mut small, u32(0))!
	bm_add_ignore(mut small, u32(16 * 100))!
	bm_add_ignore(mut small, u32(16 * 100 + 1))! // absent in large
	bm_add_ignore(mut small, u32(65535))!
	bm_add_ignore(mut small, (u32(128) << 16) | u32(7))!
	assert small.is_canonical()

	mut ab := small.intersection(&large)!
	defer {
		ab.destroy()
	}
	mut ba := large.intersection(&small)!
	defer {
		ba.destroy()
	}
	assert ab.is_canonical()
	assert ba.is_canonical()
	assert ab.equals(&ba)
	assert ab.cardinality() == 4
	assert ab.contains(0)
	assert ab.contains(1600)
	assert !ab.contains(1601)
	assert ab.contains(65535)
	assert ab.contains((u32(128) << 16) | u32(7))

	// Disjoint skewed intersection yields canonical empty bitmap (0 residual containers).
	mut disj := new_bitmap(BitmapConfig{ max_containers: 8 })!
	defer {
		disj.destroy()
	}
	bm_add_ignore(mut disj, u32(1))!
	bm_add_ignore(mut disj, u32(3))!
	mut empty_inter := disj.intersection(&large)!
	defer {
		empty_inter.destroy()
	}
	assert empty_inter.is_canonical()
	assert empty_inter.cardinality() == 0
	assert empty_inter.container_count() == 0
}

fn test_select_index_select_zero_extremes() ! {
	// All ones -> 0 zeros
	mut all1 := new_bit_set(64)!
	defer {
		all1.destroy()
	}
	for i in 0 .. 64 {
		all1.set(i)!
	}
	mut s1 := new_select_index(&all1)!
	defer {
		s1.destroy()
	}
	assert s1.total_zeros() == 0
	assert s1.select_zero(0) == none

	// All zeros non-word-aligned -> exact 0..18
	mut all0 := new_bit_set(19)!
	defer {
		all0.destroy()
	}
	mut s0 := new_select_index(&all0)!
	defer {
		s0.destroy()
	}
	assert s0.total_zeros() == 19
	for k in 0 .. 19 {
		assert s0.select_zero(k)? == k
	}
	assert s0.select_zero(19) == none
}
