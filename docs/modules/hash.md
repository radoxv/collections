# Module `collections.hash` (Layer 2 — P2)

`import collections.hash`

Adversarial-input-resistant keyed hashing (`HashSeed`, `HashBuilder` via
SipHash-2-4), Swiss-metadata open-addressing `HashMap[K, V]` and `HashSet[T]`,
and backward-shift `RobinHoodMap[K, V]`. Runtime dependencies: `memory`,
`base.errors`.

## Error Codes (`20400..20499`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20401` | `.invalid_input` | Invalid `initial_cap`/`max_cap`, invalid load factor (`<= 0` or `>= 1`), or nil `hash_fn`/`eq_fn` |
| `err_uninitialized` | `20402` | `.invalid_input` | Operation called on zero-value or destroyed table |
| `err_full` | `20403` | `.limit_exceeded` | Insertion would exceed explicit `max_cap` / max load factor ceiling |
| `err_duplicate_key` | `20404` | `.conflict` | `insert` called on an existing key |
| `err_not_found` | `20405` | `.not_found` | `replace` called on a missing key |
| `err_overflow` | `20406` | `.invalid_input` | Table sizing or footprint overflow |

## Public Types & API

### `HashSeed`, `HashBuilder`, and Key Callbacks
- `pub struct HashSeed { pub: k0 u64; k1 u64 }` — explicit 128-bit SipHash-2-4 key (any `(k0, k1)` is accepted; all-zero is a deterministic test key, never implicit cryptographic entropy — callers exposed to untrusted input must supply an unpredictable 128-bit key).
- `pub struct HashBuilder { seed HashSeed }`
  - `pub fn new_hash_builder(seed HashSeed) HashBuilder`
  - `pub fn (b HashBuilder) hash_bytes(data []u8) u64` — standard Aumasson-Bernstein SipHash-2-4 over raw bytes (0 allocations; verified against reference test vector `k0=0x0706050403020100, k1=0x0f0e0d0c0b0a0908, msg=0x00..0x0e -> 0xa129ca6149be45e5`).
  - `pub fn (b HashBuilder) hash_u64(v u64) u64` — SipHash-2-4 over little-endian 8-byte representation.
  - `pub fn (b HashBuilder) hash_i64(v i64) u64`, `hash_int(v int) u64`, `hash_u32(v u32) u64`
  - `pub fn (b HashBuilder) hash_string(s string) u64`
- `pub type HasherFn[K] = fn (HashBuilder, K) u64`
- `pub type EqFn[K] = fn (K, K) bool`
- Coherence contract: `eq_fn(a, b) == true` **must** imply `hash_fn(hb, a) == hash_fn(hb, b)`.
- Built-in helpers: `hash_u64_key`, `eq_u64`, `hash_i64_key`, `eq_i64`, `hash_int_key`, `eq_int`, `hash_string_key`, `eq_string`.

### `HashMap[K, V]` (Swiss-Metadata Open Addressing)
Compact 1-byte control metadata (`0x80` empty, `0xFE` deleted tombstone,
`0x00..0x7F` 7-bit `h2` fingerprint) with full-cycle triangular probing
(`(h + k*(k+1)/2) & (cap - 1)`), automatic tombstone recycling, and bounded
rehash up to `max_cap`. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct HashMapConfig { pub: initial_cap int; max_cap int; max_load_num int; max_load_den int; seed HashSeed }`
  - **`initial_cap` and `max_cap` count table slots and MUST be powers of two `>= 4` with `initial_cap <= max_cap`** (guaranteeing full-cycle triangular probing across every slot).
  - `1 <= max_load_num < max_load_den`; maximum live entries at capacity `c` is `max(1, (c * max_load_num) / max_load_den)` (with `max_entries < c` so at least one empty slot always exists).
- `pub fn new_hash_map[K, V](cfg HashMapConfig, hash_fn HasherFn[K], eq_fn EqFn[K]) !HashMap[K, V]`
- `pub fn (mut m HashMap[K, V]) insert(key K, value V) !` — inserts unique key; rejects duplicate with `err_duplicate_key` and ceiling breach with `err_full` (state unchanged).
- `pub fn (mut m HashMap[K, V]) set(key K, value V) !` — upserts key; grows/rehashes cleanly when needed up to `max_cap`.
- `pub fn (mut m HashMap[K, V]) replace(key K, value V) !V` — replaces existing key returning previous value, or `err_not_found`.
- `pub fn (m &HashMap[K, V]) get(key K) ?V`, `contains(key K) bool`
- `pub fn (mut m HashMap[K, V]) remove(key K) ?V` — marks tombstone if slot probes continue, or empty when safe; returns removed value or `none`.
- `pub fn (m &HashMap[K, V]) len() int`, `cap() int`, `max_cap() int`, `tombstone_count() int`, `is_empty() bool`
- `pub fn (mut m HashMap[K, V]) clear()`, `pub fn (mut m HashMap[K, V]) destroy()`

### `HashSet[T]`
Open-addressing set with Swiss-style metadata and explicit bounds/seed. Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub fn new_hash_set[T](cfg HashMapConfig, hash_fn HasherFn[T], eq_fn EqFn[T]) !HashSet[T]`
- `pub fn (mut s HashSet[T]) insert(value T) !bool` — returns `true` if newly added, `false` if already present, `err_full` on ceiling breach.
- `pub fn (s &HashSet[T]) contains(value T) bool`
- `pub fn (mut s HashSet[T]) remove(value T) bool`
- `pub fn (s &HashSet[T]) len() int`, `cap() int`, `tombstone_count() int`, `is_empty() bool`
- `pub fn (mut s HashSet[T]) clear()`, `pub fn (mut s HashSet[T]) destroy()`

### `RobinHoodMap[K, V]`
Linear-probing Robin Hood hash map equalizing probe sequence lengths (`psl`)
with **backward-shift deletion** (strictly **0 tombstones** at all times). Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub fn new_robin_hood_map[K, V](cfg HashMapConfig, hash_fn HasherFn[K], eq_fn EqFn[K]) !RobinHoodMap[K, V]`
- `pub fn (mut m RobinHoodMap[K, V]) insert(key K, value V) !`, `set(key K, value V) !`, `replace(key K, value V) !V`
- `pub fn (m &RobinHoodMap[K, V]) get(key K) ?V`, `contains(key K) bool`
- `pub fn (mut m RobinHoodMap[K, V]) remove(key K) ?V` — backward-shifts displaced entries so probe invariants hold with zero tombstones.
- `pub fn (m &RobinHoodMap[K, V]) max_probe_distance() int` — maximum live PSL across occupied slots.
- `pub fn (m &RobinHoodMap[K, V]) len() int`, `cap() int`, `max_cap() int`, `is_empty() bool`
- `pub fn (mut m RobinHoodMap[K, V]) clear()`, `pub fn (mut m RobinHoodMap[K, V]) destroy()`
