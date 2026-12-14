# Module `collections.probability` (Layer 3 — P2)

`import collections.probability`

Seeded probabilistic data structures with explicit statistical parameters and
compatibility-checked merges: `Bloom`, `CountMin`, `Hll` (HyperLogLog),
`CuckooFilter`, and static `BinaryFuse8` / `BinaryFuse16` filters. Runtime
dependencies: `collections.bitset`, `collections.hash`, `memory`, `base.errors`,
`math`, `math.bits`.

## Error Codes (`20800..20899`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20801` | `.invalid_input` | Invalid bit/hash/width/depth counts, `precision` outside `[4, 16]`, non-power-of-two cuckoo buckets, invalid bucket size (`not in {2, 4}`) or fingerprint bits (`not in {8, 12, 16}`), `max_kicks <= 0`, `.unset` `DuplicatePolicy`, or `max_build_retries <= 0` |
| `err_uninitialized` | `20802` | `.invalid_input` | Operation called on zero-value or destroyed sketch/filter |
| `err_incompatible_params` | `20803` | `.invalid_input` | `merge` attempted between sketches with differing dimensions, precision, or `HashSeed` |
| `err_overflow` | `20804` | `.invalid_input` | Size or counter allocation overflow |
| `err_build_failed` | `20805` | `.limit_exceeded` | Static Binary Fuse peeling exhausted explicit `max_build_retries` |
| `err_duplicate_key` | `20806` | `.conflict` | Duplicate key detected during Binary Fuse build under `DuplicatePolicy.reject` |

## Public Types & API

### `Bloom`
Double-hashing Bloom filter (`h_i(x) = (h1 + i * h2) mod bit_count`, backed by
`bitset.BitSet` and keyed `hash.HashBuilder`). **Invariant:** 0 false negatives
for all added keys (no delete). Not thread-safe. Single owner (`destroy()`
idempotent).
- `pub struct BloomConfig { pub: bit_count int; hash_count int; seed hash.HashSeed }` (`bit_count >= 1`, `1 <= hash_count <= 32`)
- `pub fn new_bloom(cfg BloomConfig) !Bloom`
- `pub fn (mut b Bloom) add(key []u8) !` — O(`hash_count`); fails with `err_uninitialized` on zero value.
- `pub fn (b &Bloom) maybe_contains(key []u8) bool` — O(`hash_count`).
- `pub fn (mut b Bloom) merge(other &Bloom) !` — bitwise OR; requires exact same `bit_count`, `hash_count`, and `seed` (`err_incompatible_params` otherwise).
- `pub fn (b &Bloom) bit_count() int`, `hash_count() int`, `set_bits() int`, `fill_ratio() f64`
- `pub fn (mut b Bloom) clear()`, `pub fn (mut b Bloom) destroy()`

### `CountMin`
Count-Min frequency sketch with `depth` independent row hashes derived from
explicit `seed` and saturating `u64` counters (`depth * width`) plus saturating
`total_count` on both `add` and `merge`. **Invariant:**
`estimate(key) >= min(true_count(key), max_u64)`. Not thread-safe. Single owner
(`destroy()` idempotent).
- `pub struct CountMinConfig { pub: width int; depth int; seed hash.HashSeed }` (`width >= 1`, `1 <= depth <= 32`)
- `pub fn new_count_min(cfg CountMinConfig) !CountMin`
- `pub fn (mut cm CountMin) add(key []u8, count u64) !` — adds `count` with `u64` saturation on row counters and `total_count`; fails with `err_uninitialized` on zero value.
- `pub fn (cm &CountMin) estimate(key []u8) u64` — minimum counter across all `depth` rows.
- `pub fn (mut cm CountMin) merge(other &CountMin) !` — saturating element-wise sum and saturating `total_count`; requires exact same `width`, `depth`, `seed`.
- `pub fn (cm &CountMin) width() int`, `depth() int`, `total_count() u64`
- `pub fn (mut cm CountMin) clear()`, `pub fn (mut cm CountMin) destroy()`

### `Hll` (HyperLogLog)
Cardinality estimator with `m = 1 << precision` byte registers (`4 <= precision <= 16`),
standard `alpha_m` bias factor, and small-range LinearCounting correction.
Standard theoretical relative error `~ 1.04 / sqrt(m)`. Not thread-safe. Single
owner (`destroy()` idempotent).
- `pub struct HllConfig { pub: precision u8; seed hash.HashSeed }` (`4 <= precision <= 16`)
- `pub fn new_hll(cfg HllConfig) !Hll`
- `pub fn (mut h Hll) add(key []u8) !` — hashes `key` via seeded SipHash-2-4 and updates register `max`; fails with `err_uninitialized` on zero value.
- `pub fn (h &Hll) estimate() f64` — returns estimated distinct cardinality (exact `0.0` when empty).
- `pub fn (mut h Hll) merge(other &Hll) !` — register-wise `max`; requires exact same `precision` and `seed`.
- `pub fn (h &Hll) precision() u8`, `register_count() int`
- `pub fn (mut h Hll) clear()`, `pub fn (mut h Hll) destroy()`

### `CuckooFilter`
Fingerprint relocation filter with explicit saturation failure and controlled
deletion. Non-zero fingerprints (`1 .. (1 << fingerprint_bits) - 1`).
**Error atomicity invariant:** `try_insert` records each relocation step in a
bounded `max_kicks` undo log and replays all writes **strictly in reverse** on
relocation exhaustion (even when the same bucket/slot is revisited multiple
times), leaving every bucket bit-for-bit identical to pre-call state and
returning `false`. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct CuckooConfig { pub: bucket_count int; bucket_size int; fingerprint_bits int; max_kicks int; seed hash.HashSeed }`
  (`bucket_count >= 2` power of two, `bucket_size in {2, 4}`, `fingerprint_bits in {8, 12, 16}`, `max_kicks >= 1`)
- `pub fn new_cuckoo_filter(cfg CuckooConfig) !CuckooFilter`
- `pub fn (mut cf CuckooFilter) try_insert(key []u8) !bool` — returns `true` on placement, `false` on relocation exhaustion (with exact reverse-log rollback), `err_uninitialized` on zero value.
- `pub fn (cf &CuckooFilter) maybe_contains(key []u8) bool`
- `pub fn (mut cf CuckooFilter) remove(key []u8) bool` — removes one matching fingerprint from either candidate bucket and decrements `len()`. **Precondition:** only remove a key with an **outstanding** prior successful `try_insert` (not merely inserted and already removed) to avoid false-negative deletion of colliding fingerprints.
- `pub fn (cf &CuckooFilter) len() int`, `cap() int`, `bucket_count() int`, `slot_fingerprint(bucket int, slot int) !u16` (read-only slot diagnostic for rollback inspection)
- `pub fn (mut cf CuckooFilter) clear()`, `pub fn (mut cf CuckooFilter) destroy()`

### `BinaryFuse8` & `BinaryFuse16` (Static 3-Wise Binary Fuse Filters)
Immutable static membership filters storing 8-bit (`~9–10 bits/key` at scale,
`~2^-8` FP rate) or 16-bit (`~18–19 bits/key` at scale, `~2^-16` FP rate)
fingerprints with **0 false negatives guaranteed** for every encoded key. Built
deterministically from an explicit `hash.HashSeed` and bounded
`max_build_retries`; callers handle `err_build_failed` explicitly (e.g., falling
back to `Bloom`). Temporary peeling workspace is preallocated and released via
`defer` on every exit path (0 leaks under `-gc none`). Does not mutate input
`keys`. Single owner (`destroy()` idempotent).
- `pub enum DuplicatePolicy { unset; reject; deduplicate }` — `.unset` fails closed (`err_invalid_config`); `.reject` fails closed on duplicate input keys (`err_duplicate_key`); `.deduplicate` deduplicates a temporary copy before peeling.
- `pub struct BinaryFuseConfig { pub: seed hash.HashSeed; max_build_retries int; duplicate_policy DuplicatePolicy }` (`max_build_retries >= 1`, `duplicate_policy != .unset`)
- `pub fn new_binary_fuse8(keys []u64, cfg BinaryFuseConfig) !BinaryFuse8`
- `pub fn new_binary_fuse16(keys []u64, cfg BinaryFuseConfig) !BinaryFuse16`
- `pub fn (bf &BinaryFuse8) maybe_contains(key u64) bool` — O(1) (3 array reads, 2 XORs, 0 allocations).
- `pub fn (bf &BinaryFuse8) is_valid() bool`, `len() int`, `capacity() int`, `byte_len() int`, `bits_per_key() f64`
- `pub fn (mut bf BinaryFuse8) destroy()` — idempotent.
- Identical method set on `BinaryFuse16`. Empty `keys` produces a valid filter (`len() == 0`, `maybe_contains(_) == false`).
