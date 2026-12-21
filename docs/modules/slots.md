# Module `collections.slots` (Layer 2 — P0)

`import collections.slots`

Generational handles (`Handle`), ABA-protected slot maps (`SlotMap[T]`),
dense/sparse entity maps (`SparseSet[T]`), and generation-checked packed dense
stores (`DenseStore[T]`). Runtime dependencies: `memory`, `base.errors`,
`sync.stdatomic`.

## Element ownership

`SlotMap[T]`, `SparseSet[T]`, and `DenseStore[T]` own their backing storage
but do not take ownership of resources referenced by `T`. Removal,
overwrite, `clear()`, and `destroy()` do not run element destructors.
Under `-gc none`, store only plain values (POD) or non-owning views. The
caller is responsible for keeping borrowed backing alive for as long as
a stored or returned value can use it and for freeing that backing.

## Error Codes (`20100..20199`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20101` | `.invalid_input` | Invalid capacity, `max_generation == 0`, `.unset` `WrapPolicy`, or `capacity > universe` |
| `err_uninitialized` | `20102` | `.invalid_input` | Operation called on zero-value or destroyed store |
| `err_exhausted` | `20103` | `.limit_exceeded` | No available (non-occupied, non-retired) slots remain |
| `err_invalid_handle` | `20104` | `.invalid_input` | Zero-value `Handle{}` or out-of-range slot index |
| `err_store_mismatch` | `20105` | `.conflict` | `Handle` originated from a different store instance |
| `err_stale_handle` | `20106` | `.conflict` | `Handle` generation no longer matches live slot |
| `err_out_of_bounds` | `20107` | `.invalid_input` | `SparseSet` ID outside `[0, universe)` or dense index outside `[0, len)` |
| `err_duplicate_id` | `20108` | `.conflict` | `SparseSet.insert` called for an already-present ID |
| `err_not_found` | `20109` | `.not_found` | `SparseSet.remove` called for an absent ID |
| `err_overflow` | `20110` | `.invalid_input` | Allocation size overflow or capacity/universe exceeding `u32` indexable range (`2^32`) |

## Public Types & API

### `Handle` & `WrapPolicy`
- `pub enum WrapPolicy { unset; retire_slot; wrap_nonzero }` — zero value `.unset` fails closed.
- `pub struct Handle` (private fields `store_id u64`, `index u32`, `generation u32`):
  - `pub fn (h Handle) is_valid() bool` (`store_id != 0 && generation != 0`)
  - `pub fn (h Handle) index() u32`, `generation() u32`, `store_id() u64`
  - `pub fn (h Handle) equals(other Handle) bool`

### `SlotMap[T]`
Fixed-capacity generational free-list store. Process-unique `store_id` via
`sync.stdatomic`. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct SlotMapConfig { pub: capacity int; max_generation u32; wrap_policy WrapPolicy; zero_on_remove bool }` (`capacity >= 1`, `max_generation >= 1`, `wrap_policy != .unset`)
- `pub struct SlotEntry[T] { pub: handle Handle; value T }`
- `pub fn new_slot_map[T](cfg SlotMapConfig) !SlotMap[T]`
- `pub fn (mut s SlotMap[T]) insert(value T) !Handle` — O(1); fails with `err_exhausted` if all slots occupied or retired.
- `pub fn (s &SlotMap[T]) get(h Handle) ?T` — O(1); returns `none` on invalid/stale/cross-store handle.
- `pub fn (s &SlotMap[T]) get_checked(h Handle) !T` — O(1); distinguishes `err_invalid_handle`, `err_store_mismatch`, `err_stale_handle`.
- `pub fn (s &SlotMap[T]) validate(h Handle) !` — O(1); checks handle validity without copying `T`.
- `pub fn (s &SlotMap[T]) contains(h Handle) bool` — O(1).
- `pub fn (mut s SlotMap[T]) replace(h Handle, value T) !` — O(1); replaces live entry or fails atomically with exact handle error (`err_invalid_handle`, `err_store_mismatch`, `err_stale_handle`).
- `pub fn (mut s SlotMap[T]) remove(h Handle) !T` — O(1); removes live entry, zeroes payload when `zero_on_remove == true`, advances generation (retiring slot at `max_generation` under `.retire_slot` — permanent ABA immunity — or wrapping to `1` under `.wrap_nonzero`, which repeats handle values after `max_generation` cycles by design).
- `pub fn (s &SlotMap[T]) iter() SlotMapIter[T]` — native `next() ?SlotEntry[T]` over live slots (invalidated on mutation/destroy).
- `pub fn (s &SlotMap[T]) len() int`, `cap() int`, `free_count() int`, `retired_count() int`, `store_id() u64`, `is_empty() bool` (`len() + free_count() + retired_count() == cap()`)
- `pub fn (mut s SlotMap[T]) clear()` — removes all live entries advancing each occupied slot's generation per `wrap_policy` (same ABA window applies under `.wrap_nonzero`; retires at `max_generation` under `.retire_slot`).
- `pub fn (mut s SlotMap[T]) destroy()`

### `SparseSet[T]`
O(1) lookup, O(1) swap-removal, and densely packed iteration keyed by bounded
`u32` IDs in `[0, universe)`. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct SparseSetConfig { pub: universe int; capacity int }` (`1 <= capacity <= universe`)
- `pub fn new_sparse_set[T](cfg SparseSetConfig) !SparseSet[T]`
- `pub fn (mut s SparseSet[T]) insert(id u32, value T) !` — O(1); rejects OOB (`err_out_of_bounds`), duplicate (`err_duplicate_id`), or full (`err_exhausted`).
- `pub fn (mut s SparseSet[T]) set(id u32, value T) !` — O(1); upserts `id` within `[0, universe)` and capacity.
- `pub fn (s &SparseSet[T]) get(id u32) ?T`, `contains(id u32) bool` — O(1).
- `pub fn (mut s SparseSet[T]) remove(id u32) !T` — O(1) swap-remove preserving `sparse[dense_ids[i]] == i`; fails with `err_out_of_bounds` or `err_not_found`.
- `pub fn (s &SparseSet[T]) dense_values() !memory.View[T]`, `dense_ids() !memory.View[u32]` — borrowed views valid until next mutation/destroy.
- `pub fn (s &SparseSet[T]) len() int`, `cap() int`, `universe() int`, `is_empty() bool`
- `pub fn (mut s SparseSet[T]) clear()`, `pub fn (mut s SparseSet[T]) destroy()`

### `DenseStore[T]`
Combines generational `Handle` indirection (with `WrapPolicy` & `store_id`)
with contiguous densely packed `T` storage and O(1) swap-removal. Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub fn new_dense_store[T](cfg SlotMapConfig) !DenseStore[T]`
- `pub fn (mut d DenseStore[T]) insert(value T) !Handle` — O(1).
- `pub fn (d &DenseStore[T]) get(h Handle) ?T`, `get_checked(h Handle) !T`, `contains(h Handle) bool` — O(1).
- `pub fn (mut d DenseStore[T]) replace(h Handle, value T) !` — O(1).
- `pub fn (mut d DenseStore[T]) remove(h Handle) !T` — O(1) swap-remove updating moved entry's slot->dense index.
- `pub fn (mut d DenseStore[T]) swap_remove_at(dense_idx int) !(Handle, T)` — O(1); removes entry at dense index `dense_idx`, updates moved handle mapping (no-op swap when removing last/only element so removed mapping is never reinstalled), invalidates removed handle per `wrap_policy`, and returns `(removed_handle, removed_value)`.
- `pub fn (d &DenseStore[T]) dense_view() !memory.View[T]` — contiguous view of all live values in `[0, len)`.
- `pub fn (d &DenseStore[T]) handle_at(dense_idx int) !Handle` — O(1).
- `pub fn (d &DenseStore[T]) len() int`, `cap() int`, `free_count() int`, `retired_count() int`, `store_id() u64` (`len() + free_count() + retired_count() == cap()`)
- `pub fn (mut d DenseStore[T]) clear()`, `pub fn (mut d DenseStore[T]) destroy()`
