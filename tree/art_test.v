module tree

import base.errors

fn make_key_2(a u8, b u8) string {
	mut buf := []u8{len: 2}
	buf[0] = a
	buf[1] = b
	s := buf.bytestr()
	unsafe { buf.free() }
	return s
}

fn make_repeated_key(byte_len int) string {
	mut buf := []u8{len: byte_len}
	for j in 0 .. byte_len {
		buf[j] = u8(`a` + (j % 4))
	}
	s := buf.bytestr()
	unsafe { buf.free() }
	return s
}

fn expect_new_art_err(cfg ArtConfig, want_code int) {
	mut got_err := false
	if mut a := new_art[int](cfg) {
		a.destroy()
	} else {
		assert errors.code_of(err) == want_code
		errors.destroy_error(err)
		got_err = true
	}
	assert got_err
}

fn test_art_invalid_config_and_zero_value() {
	expect_new_art_err(ArtConfig{
		max_entries:   0
		max_nodes:     4
		max_key_bytes: 16
	}, err_invalid_config)
	expect_new_art_err(ArtConfig{
		max_entries:   4
		max_nodes:     0
		max_key_bytes: 16
	}, err_invalid_config)
	expect_new_art_err(ArtConfig{
		max_entries:   4
		max_nodes:     4
		max_key_bytes: 0
	}, err_invalid_config)

	mut z := Art[int]{}
	assert z.is_empty()
	assert z.len() == 0
	assert z.node_count() == 0
	assert z.byte_len() == 0
	assert z.get('a') == none
	assert !z.contains('a')
	assert z.remove('a') == none
	assert z.longest_prefix('a') == none
	assert z.prefix_count('') == 0

	mut ins_err := false
	z.insert('a', 1) or {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
		ins_err = true
	}
	assert ins_err

	mut set_err := false
	z.set('a', 1) or {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
		set_err = true
	}
	assert set_err

	mut kb_err := false
	if _ := z.prefix_key_bytes('') {
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
		kb_err = true
	}
	assert kb_err

	mut out := []ArtScanEntry[int]{len: 2}
	mut kbuf := []u8{len: 8}
	defer {
		unsafe {
			out.free()
			kbuf.free()
		}
	}
	mut scan_err := false
	if _ := z.prefix_scan_into('', mut out, mut kbuf) {
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
		scan_err = true
	}
	assert scan_err
	z.clear()
	z.destroy()
	z.destroy()
}

fn test_art_empty_key_binary_nul_and_inline_ext_transitions() ! {
	mut a := new_art[int](ArtConfig{
		max_entries:   64
		max_nodes:     64
		max_key_bytes: 128
	})!
	defer {
		a.destroy()
	}

	// Empty key alone and alongside non-empty keys.
	a.insert('', 1)!
	assert a.len() == 1
	assert a.get('') or { -1 } == 1
	assert a.prefix_count('') == 1
	m0 := a.longest_prefix('anything') or {
		assert false
		PrefixMatch[int]{}
	}
	assert m0.matched_len == 0 && m0.value == 1

	// Binary keys containing 0x00 and 0xff bytes across 7/8/9/16-byte boundaries.
	k_nul1 := '\x00'
	k_nul2 := '\x00\x00'
	k_nul_mid := '\x00\x01\x00\xff'
	k_len8 := '12345678'
	k_len9 := '123456789'
	k_long1 := 'prefix_longer_than_8_bytes/alpha'
	k_long2 := 'prefix_longer_than_8_bytes/beta'
	k_long_pre := 'prefix_longer_than_8_bytes'
	k_long_short := 'prefix'

	a.insert(k_nul1, 10)!
	a.insert(k_nul2, 20)!
	a.insert(k_nul_mid, 30)!
	a.insert(k_len8, 80)!
	a.insert(k_len9, 90)!
	a.insert(k_long1, 100)!
	a.insert(k_long2, 200)!
	// Split a >8-byte compressed prefix at exact internal boundary and at short <=8 prefix.
	a.insert(k_long_pre, 150)!
	a.insert(k_long_short, 50)!

	assert a.len() == 10
	assert a.get('') or { -1 } == 1
	assert a.get(k_nul1) or { -1 } == 10
	assert a.get(k_nul2) or { -1 } == 20
	assert a.get(k_nul_mid) or { -1 } == 30
	assert a.get(k_len8) or { -1 } == 80
	assert a.get(k_len9) or { -1 } == 90
	assert a.get(k_long1) or { -1 } == 100
	assert a.get(k_long2) or { -1 } == 200
	assert a.get(k_long_pre) or { -1 } == 150
	assert a.get(k_long_short) or { -1 } == 50

	assert a.prefix_count('\x00') == 3
	assert a.prefix_count('prefix_longer') == 3
	assert a.prefix_count('prefix') == 4

	ml := a.longest_prefix('prefix_longer_than_8_bytes/gamma') or {
		assert false
		PrefixMatch[int]{}
	}
	assert ml.matched_len == k_long_pre.len && ml.value == 150

	// Remove term_leaf at split node and verify collapse merges >8-byte prefix cleanly.
	assert a.remove(k_long_pre) or { -1 } == 150
	assert a.remove(k_long2) or { -1 } == 200
	assert a.get(k_long1) or { -1 } == 100
	assert a.remove('') or { -1 } == 1
	assert a.get('') == none
	assert a.get(k_nul1) or { -1 } == 10

	// Remove all remaining keys and verify 0 bytes / 0 internal nodes remain.
	assert a.remove(k_nul1) or { -1 } == 10
	assert a.remove(k_nul2) or { -1 } == 20
	assert a.remove(k_nul_mid) or { -1 } == 30
	assert a.remove(k_len8) or { -1 } == 80
	assert a.remove(k_len9) or { -1 } == 90
	assert a.remove(k_long1) or { -1 } == 100
	assert a.remove(k_long_short) or { -1 } == 50
	assert a.len() == 0
	assert a.node_count() == 0
	assert a.byte_len() == 0
}

fn test_art_full_256_fanout_grow_and_hysteresis_shrink() ! {
	mut a := new_art[int](ArtConfig{
		max_entries:   512
		max_nodes:     256
		max_key_bytes: 32
	})!
	defer {
		a.destroy()
	}

	// Build 256 distinct 2-byte keys sharing prefix 0x5a: exercises Node4->16->48->256.
	leaf_b := u64(sizeof(ArtLeaf[int]))
	n4_b := u64(sizeof(ArtNode4))
	n16_b := u64(sizeof(ArtNode16))
	n48_b := u64(sizeof(ArtNode48))
	n256_b := u64(sizeof(ArtNode256))

	mut keys := []string{cap: 256}
	defer {
		for i in 0 .. keys.len {
			unsafe { keys[i].free() }
		}
		unsafe { (&array(&keys)).free() }
	}
	for b in 0 .. 256 {
		keys << make_key_2(u8(0x5a), u8(b))
	}
	for i, k in keys {
		a.insert(k, i + 1000)!
		cnt := i + 1
		if cnt == 1 {
			assert art_node_kind(a.root) == art_kind_leaf
			assert a.byte_len() == leaf_b
		} else if cnt == 4 {
			assert art_node_kind(a.root) == art_kind_node4
			assert a.byte_len() == u64(4) * leaf_b + n4_b
		} else if cnt == 5 {
			assert art_node_kind(a.root) == art_kind_node16
			assert a.byte_len() == u64(5) * leaf_b + n16_b
		} else if cnt == 16 {
			assert art_node_kind(a.root) == art_kind_node16
			assert a.byte_len() == u64(16) * leaf_b + n16_b
		} else if cnt == 17 {
			assert art_node_kind(a.root) == art_kind_node48
			assert a.byte_len() == u64(17) * leaf_b + n48_b
		} else if cnt == 48 {
			assert art_node_kind(a.root) == art_kind_node48
			assert a.byte_len() == u64(48) * leaf_b + n48_b
		} else if cnt == 49 {
			assert art_node_kind(a.root) == art_kind_node256
			assert a.byte_len() == u64(49) * leaf_b + n256_b
		}
	}
	assert a.len() == 256
	assert a.node_count() == 1
	assert a.byte_len() == u64(256) * leaf_b + n256_b
	assert a.prefix_count('\x5a') == 256
	for i, k in keys {
		assert a.get(k) or { -1 } == i + 1000
	}

	// Verify prefix_scan_into returns all 256 keys in exact ascending byte order 0x00..0xff!
	mut out := []ArtScanEntry[int]{len: 256}
	mut kbuf := []u8{len: 512}
	defer {
		unsafe {
			out.free()
			kbuf.free()
		}
	}
	got_n := a.prefix_scan_into('\x5a', mut out, mut kbuf)!
	assert got_n == 256
	for i in 0 .. 256 {
		assert out[i].key_len == 2
		assert out[i].value == i + 1000
		assert kbuf[out[i].key_offset] == u8(0x5a)
		assert kbuf[out[i].key_offset + 1] == u8(i)
	}

	// Delete down through every exact hysteresis boundary (38->37, 13->12, 4->3)
	// and prove re-inserting 1 key just below each boundary does NOT oscillate back up!
	for i in 0 .. 255 {
		assert a.remove(keys[i]) or { -1 } == i + 1000
		rem := 255 - i
		if rem == 38 {
			assert art_node_kind(a.root) == art_kind_node256
			assert a.byte_len() == u64(38) * leaf_b + n256_b
		} else if rem == 37 {
			assert art_node_kind(a.root) == art_kind_node48
			assert a.byte_len() == u64(37) * leaf_b + n48_b
			// Re-insert 1 key (37->38): must remain Node48 (no oscillation!).
			a.insert(keys[i], i + 1000)!
			assert art_node_kind(a.root) == art_kind_node48
			assert a.byte_len() == u64(38) * leaf_b + n48_b
			assert a.remove(keys[i]) or { -1 } == i + 1000
			assert art_node_kind(a.root) == art_kind_node48
		} else if rem == 13 {
			assert art_node_kind(a.root) == art_kind_node48
			assert a.byte_len() == u64(13) * leaf_b + n48_b
		} else if rem == 12 {
			assert art_node_kind(a.root) == art_kind_node16
			assert a.byte_len() == u64(12) * leaf_b + n16_b
			// Re-insert 1 key (12->13): must remain Node16 (no oscillation!).
			a.insert(keys[i], i + 1000)!
			assert art_node_kind(a.root) == art_kind_node16
			assert a.byte_len() == u64(13) * leaf_b + n16_b
			assert a.remove(keys[i]) or { -1 } == i + 1000
			assert art_node_kind(a.root) == art_kind_node16
		} else if rem == 4 {
			assert art_node_kind(a.root) == art_kind_node16
			assert a.byte_len() == u64(4) * leaf_b + n16_b
		} else if rem == 3 {
			assert art_node_kind(a.root) == art_kind_node4
			assert a.byte_len() == u64(3) * leaf_b + n4_b
			// Re-insert 1 key (3->4): must remain Node4 (no oscillation!).
			a.insert(keys[i], i + 1000)!
			assert art_node_kind(a.root) == art_kind_node4
			assert a.byte_len() == u64(4) * leaf_b + n4_b
			assert a.remove(keys[i]) or { -1 } == i + 1000
			assert art_node_kind(a.root) == art_kind_node4
		}
		if rem == 37 || rem == 12 || rem == 3 {
			for j in (i + 1) .. 256 {
				assert a.get(keys[j]) or { -1 } == j + 1000
			}
		}
	}
	// Down to 1 key: internal Node4 collapsed into single Leaf -> node_count == 0.
	assert a.len() == 1
	assert a.node_count() == 0
	assert art_node_kind(a.root) == art_kind_leaf
	assert a.byte_len() == leaf_b
	assert a.get(keys[255]) or { -1 } == 1255

	assert a.remove(keys[255]) or { -1 } == 1255
	assert a.len() == 0
	assert a.node_count() == 0
	assert a.byte_len() == 0
}

fn test_art_failed_shrink_normalization_no_stranded_nodes() ! {
	// Fault-injection test: grow a Node4 -> Node16 (5 children), then remove all 5
	// children with allow_shrink = false (simulating shrink OOM on every delete).
	// Universal normalization must collapse the Node16 cleanly with 0 stranded nodes
	// and allow fresh insertion under tight max_nodes = 1!
	mut a := new_art[int](ArtConfig{
		max_entries:   16
		max_nodes:     1
		max_key_bytes: 16
	})!
	defer {
		a.destroy()
	}
	mut keys := []string{cap: 5}
	defer {
		for i in 0 .. keys.len {
			unsafe { keys[i].free() }
		}
		unsafe { (&array(&keys)).free() }
	}
	for b in 0 .. 5 {
		keys << make_key_2(u8(`Z`), u8(b))
	}
	for i, k in keys {
		a.insert(k, i + 1)!
	}
	assert art_node_kind(a.root) == art_kind_node16
	assert a.node_count() == 1

	// Remove 4 of 5 keys with shrinking disabled: at 2 children it stays Node16,
	// at 1 child universal normalization MUST collapse Node16 directly to the sole Leaf!
	for i in 0 .. 4 {
		assert a.remove_impl(keys[i], false) or { -1 } == i + 1
	}
	assert a.len() == 1
	assert a.node_count() == 0
	assert art_node_kind(a.root) == art_kind_leaf
	assert a.get(keys[4]) or { -1 } == 5

	assert a.remove_impl(keys[4], false) or { -1 } == 5
	assert a.len() == 0
	assert a.node_count() == 0
	assert a.byte_len() == 0

	// Re-inserting under max_nodes = 1 must succeed (no leaked/stranded node quota!).
	a.insert(keys[0], 10)!
	a.insert(keys[1], 20)!
	assert a.len() == 2 && a.node_count() == 1
}

fn test_art_limits_duplicates_and_prefix_scan_atomicity() ! {
	mut a := new_art[int](ArtConfig{
		max_entries:   4
		max_nodes:     1
		max_key_bytes: 16
	})!
	defer {
		a.destroy()
	}

	a.insert('/a', 10)!
	a.insert('/a1', 20)!
	assert a.len() == 2 && a.node_count() == 1

	// Duplicate rejected atomically.
	mut dup_err := false
	a.insert('/a', 99) or {
		assert errors.code_of(err) == err_duplicate_key
		errors.destroy_error(err)
		dup_err = true
	}
	assert dup_err
	assert a.get('/a') or { -1 } == 10

	// Key exceeding max_key_bytes rejected atomically.
	mut len_err := false
	a.set('01234567890123456', 1) or {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
		len_err = true
	}
	assert len_err

	// Adding '/b' requires splitting the compressed prefix '/a' (new internal Node4 -> node_count 2 > max_nodes 1).
	bytes_before_fail := a.byte_len()
	pref_before_fail := a.prefix_count('/a')
	mut node_err := false
	a.insert('/b', 30) or {
		assert errors.code_of(err) == err_full
		errors.destroy_error(err)
		node_err = true
	}
	assert node_err
	assert a.len() == 2 && a.node_count() == 1
	assert a.byte_len() == bytes_before_fail
	assert a.prefix_count('/a') == pref_before_fail
	assert a.get('/a') or { -1 } == 10
	assert a.get('/a1') or { -1 } == 20

	// Adding '/a2' attaches directly to existing Node4 (0 new internal nodes!) -> succeeds.
	a.insert('/a2', 30)!
	assert a.len() == 3 && a.node_count() == 1

	// prefix_scan_into atomic error when out slice is too small.
	mut small_out := []ArtScanEntry[int]{len: 2, init: ArtScanEntry[int]{
		key_offset: 77
		key_len:    77
		value:      77
	}}
	mut big_kbuf := []u8{len: 32, init: u8(0xee)}
	defer {
		unsafe {
			small_out.free()
			big_kbuf.free()
		}
	}
	mut out_err := false
	if _ := a.prefix_scan_into('/a', mut small_out, mut big_kbuf) {
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
		out_err = true
	}
	assert out_err
	assert small_out[0].value == 77 && small_out[1].value == 77
	assert big_kbuf[0] == u8(0xee)

	// prefix_scan_into atomic error when key_buf is too small.
	mut big_out := []ArtScanEntry[int]{len: 4, init: ArtScanEntry[int]{
		key_offset: 88
		key_len:    88
		value:      88
	}}
	mut small_kbuf := []u8{len: 5, init: u8(0xdd)}
	defer {
		unsafe {
			big_out.free()
			small_kbuf.free()
		}
	}
	assert a.prefix_key_bytes('/a')! == 8
	mut kbuf_err := false
	if _ := a.prefix_scan_into('/a', mut big_out, mut small_kbuf) {
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
		kbuf_err = true
	}
	assert kbuf_err
	assert big_out[0].value == 88
	assert small_kbuf[0] == u8(0xdd)

	// Valid full scan: ascending order '/a' (10), '/a1' (20), '/a2' (30); trailing slot untouched.
	cnt := a.prefix_scan_into('/a', mut big_out, mut big_kbuf)!
	assert cnt == 3
	assert big_out[0].value == 10 && big_out[0].key_len == 2
	assert big_out[1].value == 20 && big_out[1].key_len == 3
	assert big_out[2].value == 30 && big_out[2].key_len == 3
	assert big_out[3].value == 88
	assert big_kbuf[8] == u8(0xee)
}

fn test_art_deep_chain_iterative_remove_scan_destroy() ! {
	mut a := new_art[int](ArtConfig{
		max_entries:   300
		max_nodes:     300
		max_key_bytes: 512
	})!
	defer {
		a.destroy()
	}
	mut keys := []string{cap: 200}
	defer {
		for i in 0 .. keys.len {
			unsafe { keys[i].free() }
		}
		unsafe { (&array(&keys)).free() }
	}
	for i in 1 .. 201 {
		keys << make_repeated_key(i * 2)
	}
	for i, k in keys {
		a.insert(k, i + 1)!
	}
	assert a.len() == 200
	kb := a.prefix_key_bytes('ab')!
	mut out := []ArtScanEntry[int]{len: 200}
	mut kbuf := []u8{len: kb}
	defer {
		unsafe {
			out.free()
			kbuf.free()
		}
	}
	assert a.prefix_scan_into('ab', mut out, mut kbuf)! == 200
	for i in 0 .. 200 {
		assert out[i].value == i + 1
	}
	// Remove half from deepest upward; remaining cleaned by iterative destroy().
	for i := 199; i >= 100; i-- {
		assert a.remove(keys[i]) or { -1 } == i + 1
	}
	assert a.len() == 100
	a.clear()
	assert a.len() == 0 && a.node_count() == 0 && a.byte_len() == 0
}
