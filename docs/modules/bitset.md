# Module `collections.bitset` (Layer 1 — P2)

`import collections.bitset`

Fixed-universe dense bitsets (`BitSet`), Roaring-style sparse 32-bit bitmaps
(`Bitmap`), and owned prefix-popcount rank/select indexes (`RankIndex`,
`SelectIndex`). Portable 64-bit word operations (`math.bits`) with zero
ISA-specific flags. Runtime dependencies: `memory`, `base.errors`, `math.bits`.

## Error Codes (`20300..20399`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20301` | `.invalid_input` | Non-positive universe or `max_containers <= 0` |
| `err_uninitialized` | `20302` | `.invalid_input` | Operation called on zero-value or destroyed bitset/bitmap/index |
| `err_out_of_bounds` | `20303` | `.invalid_input` | Bit index outside `[0, universe)` or rank index outside `[0, universe]` |
| `err_universe_mismatch` | `20304` | `.invalid_input` | Binary set operation between `BitSet`s with different `universe` sizes |
| `err_limit_exceeded` | `20305` | `.limit_exceeded` | `Bitmap` exceeded `max_containers` ceiling |
| `err_overflow` | `20306` | `.invalid_input` | Word-count or byte-size overflow |

## Public Types & API

### `BitSet`
Fixed-universe dense bit array backed by `u64` words. Trailing unused bits in
the final word (`>= universe`) are strictly masked to `0` at all times. Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub fn new_bit_set(universe int) !BitSet` (`universe >= 1`)
- `pub fn (mut b BitSet) set(index int) !`, `clear_bit(index int) !`, `toggle(index int) !`
- `pub fn (b &BitSet) test(index int) !bool` — fails with `err_out_of_bounds` if `index < 0 || index >= universe`.
- `pub fn (b &BitSet) count() int` — exact popcount across all words.
- `pub fn (b &BitSet) universe() int` — fixed universe size in bits.
- `pub fn (b &BitSet) intersection(other &BitSet) !BitSet`
- `pub fn (b &BitSet) union_with(other &BitSet) !BitSet`
- `pub fn (b &BitSet) difference(other &BitSet) !BitSet`
- `pub fn (b &BitSet) symmetric_difference(other &BitSet) !BitSet`
- `pub fn (b &BitSet) intersection_into(other &BitSet, mut out BitSet) !` — 0 allocations; requires all three bitsets share exact `universe`.
- `pub fn (b &BitSet) equals(other &BitSet) bool`, `is_subset_of(other &BitSet) !bool`
- `pub fn (b &BitSet) iter() BitSetIter` — native `next() ?int` ascending set bit indices.
- `pub fn (mut b BitSet) clear()`, `pub fn (mut b BitSet) destroy()`

### `Bitmap` (Roaring-Style Compressed 32-Bit Bitmap)
Sparse set of `u32` integers partitioned by upper 16-bit key (`id >> 16`) into
sorted containers. **Canonical representation invariant:** each non-empty
container uses a sorted `u16` array container iff `cardinality <= 4096`, and a
1024-word (`8 KiB`) dense bitset container iff `cardinality > 4096`; empty
containers are removed immediately. Not thread-safe. Single owner (`destroy()`
idempotent).
- `pub const roaring_array_max_card = 4096`
- `pub struct BitmapConfig { pub: max_containers int }` (`1 <= max_containers <= 65536`)
- `pub fn new_bitmap(cfg BitmapConfig) !Bitmap`
- `pub fn (mut bm Bitmap) add(id u32) !bool` — returns `true` if newly inserted, `false` if already present; fails with `err_limit_exceeded` if adding a new container would exceed `max_containers`.
- `pub fn (mut bm Bitmap) remove(id u32) !bool` — returns `true` if removed, demotes bitmap container to array container at `<= 4096`, drops empty containers.
- `pub fn (bm &Bitmap) contains(id u32) bool` — O(log C + log k) or O(log C).
- `pub fn (bm &Bitmap) cardinality() u64`, `container_count() int`, `is_canonical() bool`
- `pub fn (bm &Bitmap) intersection(other &Bitmap) !Bitmap` — uses adaptive exponential+binary galloping when array container or container-key lengths are skewed (`>= 16x`), preserving canonical representation.
- `pub fn (bm &Bitmap) union_with(other &Bitmap) !Bitmap`
- `pub fn (bm &Bitmap) difference(other &Bitmap) !Bitmap`
- `pub fn (bm &Bitmap) equals(other &Bitmap) bool`
- `pub fn (bm &Bitmap) iter() BitmapIter` — native `next() ?u32` ascending elements.
- `pub fn (mut bm Bitmap) clear()`, `pub fn (mut bm Bitmap) destroy()`

### `RankIndex` & `SelectIndex`
Immutable owned indexes built from `&BitSet` (cloning words + prefix popcounts
so mutating or destroying the source `BitSet` cannot invalidate them). Single
owner (`destroy()` idempotent).
- `pub fn new_rank_index(bs &BitSet) !RankIndex`
- `pub fn (r &RankIndex) rank(i int) !int` — O(1); count of set bits strictly in `[0, i)` for `0 <= i <= universe`; fails with `err_out_of_bounds` otherwise.
- `pub fn (r &RankIndex) universe() int`, `total_ones() int`, `destroy()`
- `pub fn new_select_index(bs &BitSet) !SelectIndex`
- `pub fn (s &SelectIndex) select(k int) ?int` — O(log W); 0-based index of the `k`-th set bit, or `none` if `k < 0 || k >= total_ones`.
- `pub fn (s &SelectIndex) select_zero(k int) ?int` — O(log W); 0-based index of the `k`-th unset bit (0 extra memory), or `none` if `k < 0 || k >= total_zeros`.
- `pub fn (s &SelectIndex) universe() int`, `total_ones() int`, `total_zeros() int`, `destroy()`
