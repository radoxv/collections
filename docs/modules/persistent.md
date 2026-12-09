# Module `collections.persistent` (Layer 3 — P2)

`import collections.persistent`

Immutable structurally shared snapshots with intrusive atomic reference
counting (`sync.stdatomic`) for leak-free teardown under `-gc none`:
`PersistentMap[K, V]` (32-way HAMT), `PersistentVector[T]` (32-way vector
trie), `PersistentSet[T]`, and freeze-once `TransientMap[K, V]` /
`TransientVector[T]` batch builders. Runtime dependencies: `collections.hash`,
`memory`, `base.errors`, `sync.stdatomic`.

## Error Codes (`20900..20999`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20901` | `.invalid_input` | Non-positive `max_entries` or nil `hash_fn`/`eq_fn` |
| `err_uninitialized` | `20902` | `.invalid_input` | Operation called on zero-value or destroyed snapshot/transient |
| `err_limit_exceeded` | `20903` | `.limit_exceeded` | Update would exceed explicit `max_entries` ceiling |
| `err_out_of_bounds` | `20904` | `.invalid_input` | Vector index outside `[0, len)` |
| `err_empty` | `20905` | `.not_found` | `PersistentVector.pop` called on empty vector |
| `err_frozen` | `20906` | `.conflict` | Mutation or second `freeze()` attempted on an already-frozen `Transient*` |

## Ownership & Structural Sharing Contract
- Every snapshot returned by `new_*`, `with`, `without`, `append`, `with_at`,
  `pop`, `clone_handle`, or `freeze` is an **independent owner** that must be
  released with `destroy()` under `-gc none`.
- Source handles must remain live throughout `clone_handle()`, reads, and
  functional updates (clone **before** cross-thread handoff). Concurrent
  `destroy()` on **distinct owned handles** in any order is safe (target: 0
  races under `make tsan` and 0 leaks under `make lsan`).
- HAMT consumes 64-bit hashes 5 bits per level (up to **13 levels** plus
  collision leaf). Prior snapshots are **strictly immutable**: no functional
  update ever mutates bytes observable by an earlier snapshot.
- `Transient*` handles are single-threaded and non-copyable by contract; in-place
  edit occurs only when BOTH `node.edit_id == t.edit_id` AND atomic
  `node.ref_count == 1` along the edited path.

## Public Types & API

### `PersistentMap[K, V]` & `TransientMap[K, V]`
32-way bitmap-compressed Hash Array Mapped Trie (HAMT) with collision leaf
handling and explicit `HashSeed` + `max_entries`.
- `pub struct PersistentMapConfig { pub: max_entries int; seed hash.HashSeed }` (`max_entries >= 1`)
- `pub fn new_map[K, V](cfg PersistentMapConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !PersistentMap[K, V]`
- `pub fn (m &PersistentMap[K, V]) with(key K, value V) !PersistentMap[K, V]` — returns new snapshot with `(key, value)`; `m` unchanged. Fails with `err_limit_exceeded` on new key at `max_entries`.
- `pub fn (m &PersistentMap[K, V]) without(key K) !PersistentMap[K, V]` — returns new snapshot without `key`; `m` unchanged.
- `pub fn (m &PersistentMap[K, V]) get(key K) ?V`, `contains(key K) bool`, `len() int`, `is_empty() bool`
- `pub fn (m &PersistentMap[K, V]) clone_handle() !PersistentMap[K, V]`
- `pub fn (m &PersistentMap[K, V]) as_transient() !TransientMap[K, V]` — starts a uniquely owned batch edit session without mutating `m`.
- `pub fn (mut m PersistentMap[K, V]) destroy()`
- `TransientMap[K, V]`:
  - `pub fn (mut t TransientMap[K, V]) set(key K, value V) !` — mutates unique nodes in place, path-copies shared nodes; fails with `err_frozen` after `freeze()`.
  - `pub fn (mut t TransientMap[K, V]) remove(key K) !bool`
  - `pub fn (t &TransientMap[K, V]) get(key K) ?V`, `len() int`, `is_frozen() bool`
  - `pub fn (mut t TransientMap[K, V]) freeze() !PersistentMap[K, V]` — transfers ownership into an immutable snapshot and permanently freezes `t` (no mutable alias survives).
  - `pub fn (mut t TransientMap[K, V]) destroy()` — idempotent cleanup (safe whether frozen or unfrozen).

### `PersistentVector[T]` & `TransientVector[T]`
32-way branching persistent vector trie with explicit `max_entries`.
- `pub struct PersistentVectorConfig { pub: max_entries int }` (`max_entries >= 1`)
- `pub fn new_vector[T](cfg PersistentVectorConfig) !PersistentVector[T]`
- `pub fn (v &PersistentVector[T]) append(value T) !PersistentVector[T]` — returns new snapshot with `value` appended; `v` unchanged.
- `pub fn (v &PersistentVector[T]) with_at(index int, value T) !PersistentVector[T]` — updates element at `0 <= index < len`, returning new snapshot; fails with `err_out_of_bounds` otherwise.
- `pub fn (v &PersistentVector[T]) pop() !PersistentVector[T]` — returns new snapshot without last element, or `err_empty`.
- `pub fn (v &PersistentVector[T]) at(index int) !T`, `len() int`, `is_empty() bool`
- `pub fn (v &PersistentVector[T]) clone_handle() !PersistentVector[T]`
- `pub fn (v &PersistentVector[T]) as_transient() !TransientVector[T]`
- `pub fn (mut v PersistentVector[T]) destroy()`
- `TransientVector[T]`:
  - `pub fn (mut t TransientVector[T]) append(value T) !`, `set_at(index int, value T) !`, `pop() !(T, bool)` (returns `(T{}, false)` when empty, `err_frozen` when frozen, `err_uninitialized` on zero value)
  - `pub fn (t &TransientVector[T]) at(index int) !T`, `len() int`, `is_frozen() bool`
  - `pub fn (mut t TransientVector[T]) freeze() !PersistentVector[T]` — freezes `t` permanently; post-freeze mutations or second `freeze()` fail with `err_frozen`.
  - `pub fn (mut t TransientVector[T]) destroy()`

### `PersistentSet[T]`
Immutable hash-trie set sharing the same HAMT foundation and ref-counting.
- `pub fn new_set[T](cfg PersistentMapConfig, hash_fn hash.HasherFn[T], eq_fn hash.EqFn[T]) !PersistentSet[T]`
- `pub fn (s &PersistentSet[T]) with(value T) !PersistentSet[T]`
- `pub fn (s &PersistentSet[T]) without(value T) !PersistentSet[T]`
- `pub fn (s &PersistentSet[T]) contains(value T) bool`, `len() int`, `is_empty() bool`
- `pub fn (s &PersistentSet[T]) clone_handle() !PersistentSet[T]`
- `pub fn (mut s PersistentSet[T]) destroy()`
