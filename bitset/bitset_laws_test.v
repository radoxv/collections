module bitset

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

fn (mut r LawRng) next_int(bound int) int {
	return int(r.next_u64() % u64(bound))
}

fn assert_bs_test_eq(bs &BitSet, idx int, expected bool) ! {
	got := bs.test(idx)!
	assert got == expected
}

fn assert_bm_add_eq(mut bm Bitmap, id u32, expected bool) ! {
	got := bm.add(id)!
	assert got == expected
}

fn assert_bm_remove_eq(mut bm Bitmap, id u32, expected bool) ! {
	got := bm.remove(id)!
	assert got == expected
}

fn populate_random_bitset(mut bs BitSet, mut ref_bits []bool, mut rng LawRng) ! {
	u := bs.universe()
	for i in 0 .. u {
		if rng.next_int(3) == 0 {
			bs.set(i)!
			ref_bits[i] = true
		}
	}
}

fn verify_bitset_against_ref(bs &BitSet, ref_bits []bool) ! {
	mut expected_count := 0
	for i, bit in ref_bits {
		assert_bs_test_eq(bs, i, bit)!
		if bit {
			expected_count++
		}
	}
	assert bs.count() == expected_count
	rem := bs.universe() & 63
	if rem != 0 {
		last_word := unsafe { bs.words[bs.word_count - 1] }
		assert (last_word >> u64(rem)) == 0
	}
}

fn check_boolean_algebra_universe(u int, mut rng LawRng) ! {
	mut a := new_bit_set(u)!
	mut b := new_bit_set(u)!
	mut c := new_bit_set(u)!
	mut ref_a := []bool{len: u}
	mut ref_b := []bool{len: u}
	mut ref_c := []bool{len: u}
	defer {
		unsafe {
			ref_c.free()
			ref_b.free()
			ref_a.free()
		}
	}

	populate_random_bitset(mut a, mut ref_a, mut rng)!
	populate_random_bitset(mut b, mut ref_b, mut rng)!
	populate_random_bitset(mut c, mut ref_c, mut rng)!

	verify_bitset_against_ref(&a, ref_a)!
	verify_bitset_against_ref(&b, ref_b)!

	// Commutativity: A & B == B & A, A | B == B | A.
	mut ab_inter := a.intersection(&b)!
	mut ba_inter := b.intersection(&a)!
	assert ab_inter.equals(&ba_inter)

	mut ab_union := a.union_with(&b)!
	mut ba_union := b.union_with(&a)!
	assert ab_union.equals(&ba_union)

	// Associativity: (A & B) & C == A & (B & C).
	mut bc_inter := b.intersection(&c)!
	mut lhs_assoc := ab_inter.intersection(&c)!
	mut rhs_assoc := a.intersection(&bc_inter)!
	assert lhs_assoc.equals(&rhs_assoc)

	// Absorption: A | (A & B) == A, A & (A | B) == A.
	mut abs1 := a.union_with(&ab_inter)!
	assert abs1.equals(&a)
	mut abs2 := a.intersection(&ab_union)!
	assert abs2.equals(&a)

	// Difference identity: (A \ B) | (A & B) == A.
	mut diff_ab := a.difference(&b)!
	mut recon := diff_ab.union_with(&ab_inter)!
	assert recon.equals(&a)

	recon.destroy()
	diff_ab.destroy()
	abs2.destroy()
	abs1.destroy()
	rhs_assoc.destroy()
	lhs_assoc.destroy()
	bc_inter.destroy()
	ba_union.destroy()
	ab_union.destroy()
	ba_inter.destroy()
	ab_inter.destroy()
	c.destroy()
	b.destroy()
	a.destroy()
}

fn test_law_boolean_algebra_and_trailing_mask() ! {
	mut rng := LawRng{
		state: 0x9e3779b97f4a7c15
	}
	universes := [1, 7, 63, 64, 65, 130]!
	for u in universes {
		check_boolean_algebra_universe(u, mut rng)!
	}
}

fn test_law_bitmap_refinement_and_canonical_transitions() ! {
	mut rng := LawRng{
		state: 0x517cc1b727220a95
	}
	mut bm := new_bitmap(BitmapConfig{ max_containers: 64 })!
	defer {
		bm.destroy()
	}
	stride := 5000
	mut oracle := []u8{len: 4 * stride}
	defer {
		unsafe { oracle.free() }
	}
	mut oracle_count := u64(0)

	// Drive container 0 across 4095 -> 4096 -> 4097 -> 4096.
	for i in 0 .. 4097 {
		id := u32(i)
		assert_bm_add_eq(mut bm, id, true)!
		oracle[i] = 1
		oracle_count++
		assert bm.is_canonical()
	}
	assert bm.cardinality() == 4097
	assert_bm_remove_eq(mut bm, 4096, true)!
	oracle[4096] = 0
	oracle_count--
	assert bm.cardinality() == 4096
	assert bm.is_canonical()

	// Randomized multi-container operations against exact reference array oracle.
	for _ in 0 .. 400 {
		container := rng.next_int(4)
		lo := rng.next_int(stride)
		id := (u32(container) << 16) | u32(lo)
		oidx := container * stride + lo
		if rng.next_int(3) != 0 {
			expected := oracle[oidx] == 0
			assert_bm_add_eq(mut bm, id, expected)!
			if expected {
				oracle[oidx] = 1
				oracle_count++
			}
		} else {
			expected := oracle[oidx] != 0
			assert_bm_remove_eq(mut bm, id, expected)!
			if expected {
				oracle[oidx] = 0
				oracle_count--
			}
		}
		assert bm.is_canonical()
		assert bm.cardinality() == oracle_count
		assert bm.contains(id) == (oracle[oidx] != 0)
	}

	// Verify iterator matches sorted oracle membership.
	mut it := bm.iter()
	mut prev := u32(0)
	mut first := true
	mut count := u64(0)
	for {
		val := it.next() or { break }
		c_idx := int(val >> 16)
		lo_idx := int(val & 0xffff)
		assert c_idx < 4 && lo_idx < stride
		assert oracle[c_idx * stride + lo_idx] != 0
		if !first {
			assert val > prev
		}
		prev = val
		first = false
		count++
	}
	assert count == oracle_count
}

fn test_law_rank_select_galois_inverse() ! {
	mut rng := LawRng{
		state: 0xd1b54a32d192ed03
	}
	universes := [1, 64, 65, 193]!
	for u in universes {
		mut bs := new_bit_set(u)!
		for i in 0 .. u {
			if rng.next_int(2) == 0 {
				bs.set(i)!
			}
		}
		mut rk := new_rank_index(&bs)!
		mut sel := new_select_index(&bs)!

		total := bs.count()
		assert rk.rank(0)! == 0
		assert rk.rank(u)! == total

		// Monotonic non-decreasing rank.
		mut prev_r := 0
		for i in 0 .. u + 1 {
			r := rk.rank(i)!
			assert r >= prev_r
			prev_r = r
		}

		// Galois inverse: rank(select(k)) == k and bs.test(select(k)) == true.
		for k in 0 .. total {
			idx := sel.select(k) or {
				assert false
				return
			}
			assert_bs_test_eq(&bs, idx, true)!
			assert rk.rank(idx)! == k
		}
		assert sel.select(total) == none

		// Galois inverse for zeros: (select_zero(k) - rank(select_zero(k))) == k and bit == false.
		total_z := sel.total_zeros()
		assert total_z == u - total
		for k in 0 .. total_z {
			idx := sel.select_zero(k) or {
				assert false
				return
			}
			assert_bs_test_eq(&bs, idx, false)!
			assert idx - rk.rank(idx)! == k
		}
		assert sel.select_zero(total_z) == none

		sel.destroy()
		rk.destroy()
		bs.destroy()
	}
}

fn linear_merge_oracle_u16(a []u16, b []u16, mut out []u16) int {
	mut ia := 0
	mut ib := 0
	mut n := 0
	for ia < a.len && ib < b.len {
		if a[ia] == b[ib] {
			out[n] = a[ia]
			n++
			ia++
			ib++
		} else if a[ia] < b[ib] {
			ia++
		} else {
			ib++
		}
	}
	return n
}

fn bm_law_add(mut bm Bitmap, id u32) ! {
	_ = bm.add(id)!
}

fn check_galloping_ratio_case(small_card int, large_card int, overlap_mode int, seed u64) ! {
	mut rng := LawRng{
		state: seed
	}
	mut a_bm := new_bitmap(BitmapConfig{ max_containers: 4 })!
	defer {
		a_bm.destroy()
	}
	mut b_bm := new_bitmap(BitmapConfig{ max_containers: 4 })!
	defer {
		b_bm.destroy()
	}
	mut a_arr := []u16{cap: small_card}
	mut b_arr := []u16{cap: large_card}
	defer {
		unsafe {
			a_arr.free()
			b_arr.free()
		}
	}

	// Build strictly increasing large array in [0, 65535].
	stride_b := if large_card > 1 { 65535 / (large_card - 1) } else { 1 }
	for i in 0 .. large_card {
		mut v := u16(i * stride_b)
		if i == large_card - 1 && large_card > 1 && rng.next_int(2) == 0 {
			v = u16(65535)
		}
		if b_arr.len == 0 || v > b_arr[b_arr.len - 1] {
			b_arr << v
			bm_law_add(mut b_bm, u32(v))!
		}
	}
	if overlap_mode == 0 {
		// 0% overlap: pick values strictly between elements of b_arr.
		for i := 0; i + 1 < b_arr.len && a_arr.len < small_card; i++ {
			if b_arr[i + 1] > b_arr[i] + 1 {
				v := u16(b_arr[i] + 1)
				a_arr << v
				bm_law_add(mut a_bm, u32(v))!
			}
		}
	} else if overlap_mode == 1 {
		// ~10% overlap + misses
		step := if b_arr.len >= small_card && small_card > 0 { b_arr.len / small_card } else { 1 }
		for i := 0; i < small_card && i * step < b_arr.len; i++ {
			base_v := b_arr[i * step]
			v := if i % 10 == 0 || base_v == 65535 { base_v } else { u16(base_v + 1) }
			if a_arr.len == 0 || v > a_arr[a_arr.len - 1] {
				a_arr << v
				bm_law_add(mut a_bm, u32(v))!
			}
		}
	} else {
		// 100% overlap: exact subset of b_arr
		step := if b_arr.len >= small_card && small_card > 0 { b_arr.len / small_card } else { 1 }
		for i := 0; i < small_card && i * step < b_arr.len; i++ {
			v := b_arr[i * step]
			if a_arr.len == 0 || v > a_arr[a_arr.len - 1] {
				a_arr << v
				bm_law_add(mut a_bm, u32(v))!
			}
		}
	}

	mut exp := []u16{len: a_arr.len + 1}
	defer {
		unsafe { exp.free() }
	}
	exp_len := linear_merge_oracle_u16(a_arr, b_arr, mut exp)

	mut inter_ab := a_bm.intersection(&b_bm)!
	defer {
		inter_ab.destroy()
	}
	mut inter_ba := b_bm.intersection(&a_bm)!
	defer {
		inter_ba.destroy()
	}
	assert inter_ab.is_canonical()
	assert inter_ba.is_canonical()
	assert inter_ab.equals(&inter_ba)
	assert int(inter_ab.cardinality()) == exp_len

	mut it := inter_ab.iter()
	for i in 0 .. exp_len {
		got := it.next() or {
			assert false
			return
		}
		assert got == u32(exp[i])
	}
	assert it.next() == none
}

fn test_law_galloping_intersection_linear_oracle() ! {
	// Ratios 1, 8, 64, 512 and edge cardinalities 1..4096 across 0%, 10%, 100% overlap.
	small_cards := [1, 4, 8, 64, 512, 4096]
	large_cards := [1, 512, 4096, 4096, 4096, 4096]
	defer {
		unsafe {
			small_cards.free()
			large_cards.free()
		}
	}
	for idx in 0 .. small_cards.len {
		for mode in 0 .. 3 {
			check_galloping_ratio_case(small_cards[idx], large_cards[idx], mode, u64(0x77001 +
				idx * 31 + mode * 7))!
		}
	}
}
