# Module `collections` (Root — Layer 0)

`import collections`

Core explicit-lifetime containers (`FixedVec[T]`, `SmallVec[T]`, `Deque[T]`,
`FlatMap[K, V]`) and shared total-order comparator utilities (`CompareFn[T]`).
External runtime dependencies: `memory`, `base.errors`, `base.resources`.

## Error Codes (`20000..20099`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20001` | `.invalid_input` | Non-positive capacity, `initial_cap > max_cap`, invalid `inline_cap`, or nil comparator |
| `err_uninitialized` | `20002` | `.invalid_input` | Operation called on zero-value or destroyed container |
| `err_full` | `20003` | `.limit_exceeded` | Container reached fixed `cap` or explicit `max_cap` ceiling |
| `err_out_of_bounds` | `20004` | `.invalid_input` | Index outside `[0, len)` |
| `err_duplicate_key` | `20005` | `.conflict` | `FlatMap.insert` attempted on an existing key |
| `err_not_found` | `20006` | `.not_found` | `FlatMap.replace` attempted on a missing key |
| `err_overflow` | `20007` | `.invalid_input` | Capacity or byte-footprint arithmetic overflow |
| `err_budget_exceeded` | `20008` | `.limit_exceeded` | Optional `resources.Budget` denied allocation |
| `err_buffer_too_small` | `20009` | `.invalid_input` | Destination slice `dst.len < len()` in `copy_into` (atomic: `dst` unchanged) |

## Public Types & API

### Shared Total-Order Comparators & Stable LSD Radix Sort
- `pub const version = '0.3.0'` (matches `v.mod`)
- `pub const small_vec_inline_cap = 8`
- `pub const radix_sort_insertion_cutoff = 96`
- `pub type CompareFn[T] = fn (T, T) int` — returns `< 0` if `a < b`, `0` if `a == b`, `> 0` if `a > b`. Must define a strict weak / total order.
- Built-in total comparators (0 allocations): `compare_int`, `compare_i64`, `compare_u64`, `compare_u32`, `compare_string`.
- `pub struct RadixEntryU32 { pub: key u32; index int }`, `pub struct RadixEntryU64 { pub: key u64; index int }`
- `pub fn radix_sort_u32_into(mut data []u32, mut scratch []u32) !` — O(n) stable 8-bit LSD radix sort (0 heap allocations); sorts `data` in place using caller-provided `scratch` (`scratch[0..data.len]` is unspecified after a successful call); switches to stable insertion sort for `n <= radix_sort_insertion_cutoff`; skips constant byte digits and copies `scratch` back into `data` whenever the executed pass count is odd. Fails atomically with `err_buffer_too_small` if `scratch.len < data.len`, or `err_invalid_config` if `data` and `scratch` overlap (leaving both `data` and `scratch` untouched).
- `pub fn radix_sort_u64_into(mut data []u64, mut scratch []u64) !` — same contract for `u64` (up to 8 passes).
- `pub fn radix_sort_entries_u32_into(mut data []RadixEntryU32, mut scratch []RadixEntryU32) !` — stable key+index sort preserving relative order of equal keys.
- `pub fn radix_sort_entries_u64_into(mut data []RadixEntryU64, mut scratch []RadixEntryU64) !` — stable key+index sort preserving relative order of equal keys.

### `FixedVec[T]`
Contiguous fixed-capacity vector backed by a single `memory.Buffer[T]`. **Zero
backing-store allocations on the hot success path after construction** (error
returns box a `StructuredError` via `base.errors.new_literal`; use `try_push`
for zero-allocation full detection). Not thread-safe. Single owner (`destroy()`
idempotent).
- `pub fn new_fixed_vec[T](capacity int) !FixedVec[T]`
- `pub fn new_fixed_vec_with_budget[T](capacity int, mut budget resources.Budget) !FixedVec[T]`
- `pub fn (mut v FixedVec[T]) push(value T) !` — O(1); fails with `err_full` at capacity (state unchanged).
- `pub fn (mut v FixedVec[T]) try_push(value T) !bool` — O(1); returns `false` when full (0 allocations), `err_uninitialized` on zero value.
- `pub fn (mut v FixedVec[T]) pop() ?T` — O(1); `none` when empty or uninitialized.
- `pub fn (v &FixedVec[T]) peek() ?T` — O(1); last element or `none`.
- `pub fn (v &FixedVec[T]) at(index int) !T` — O(1); fails with `err_out_of_bounds` / `err_uninitialized`.
- `pub fn (mut v FixedVec[T]) set(index int, value T) !` — O(1); replaces existing index `[0, len)`.
- `pub fn (mut v FixedVec[T]) swap_remove(index int) !T` — O(1); replaces `index` with last element and pops.
- `pub fn (v &FixedVec[T]) as_view() !memory.View[T]` — O(1); borrowed view over `[0, len)` valid until next mutation or `destroy()`.
- `pub fn (v &FixedVec[T]) len() int`, `cap() int`, `is_empty() bool`, `is_full() bool`, `is_initialized() bool`
- `pub fn (mut v FixedVec[T]) clear()`, `pub fn (mut v FixedVec[T]) destroy()`

### `SmallVec[T]`
Inline-first bounded vector storing up to `inline_cap` (`1 <= inline_cap <= 8`) elements directly in 8 explicit scalar fields (`e0..e7 T`, avoiding V 0.5.3 fixed-array `memdup` under `-gc none`) and spilling to a single heap `memory.Buffer[T]` up to explicit `max_cap`. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct SmallVecConfig { pub: inline_cap int; max_cap int }` (`1 <= inline_cap <= small_vec_inline_cap`, `inline_cap <= max_cap`)
- `pub fn new_small_vec[T](cfg SmallVecConfig) !SmallVec[T]`
- `pub fn (mut v SmallVec[T]) push(value T) !` — O(1) inline or amortized O(1) spilled; fails atomically with `err_full` at `max_cap`.
- `pub fn (mut v SmallVec[T]) pop() ?T`, `peek() ?T`
- `pub fn (v &SmallVec[T]) at(index int) !T`, `pub fn (mut v SmallVec[T]) set(index int, value T) !`
- `pub fn (v &SmallVec[T]) copy_into(mut dst []T) !int` — overwrites `dst[0..len]` without appending/reallocating; requires `dst.len >= len()` (fails atomically with `err_buffer_too_small` leaving `dst` untouched if too small; leaves `dst[len..dst.len]` untouched).
- `pub fn (v &SmallVec[T]) len() int`, `cap() int`, `inline_cap() int`, `max_cap() int`, `is_spilled() bool`, `is_empty() bool`
- `pub fn (mut v SmallVec[T]) clear()` — clears elements (`len() == 0`) while retaining spilled backing capacity (`is_spilled()` remains `true` if previously spilled).
- `pub fn (mut v SmallVec[T]) destroy()`

### `Deque[T]`
Double-ended circular buffer with explicit growth ceiling (`initial_cap <= max_cap`). Supports arbitrary non-power-of-two capacities. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct DequeConfig { pub: initial_cap int; max_cap int }` (`1 <= initial_cap <= max_cap`)
- `pub fn new_deque[T](cfg DequeConfig) !Deque[T]`
- `pub fn (mut d Deque[T]) push_front(value T) !`, `push_back(value T) !` — amortized O(1); grows up to `max_cap`, fails atomically with `err_full` beyond `max_cap`.
- `pub fn (mut d Deque[T]) pop_front() ?T`, `pop_back() ?T` — O(1).
- `pub fn (d &Deque[T]) peek_front() ?T`, `peek_back() ?T` — O(1).
- `pub fn (d &Deque[T]) at(index int) !T`, `pub fn (mut d Deque[T]) set(index int, value T) !` — logical index `0` is front.
- `pub fn (mut d Deque[T]) reserve(min_cap int) !` — grows backing buffer to `>= min_cap` (`<= max_cap`) without changing `len()`.
- `pub fn (d &Deque[T]) iter() DequeIter[T]` — native `next() ?T` front-to-back iterator (captures raw pointer/head/len/cap; invalidated on mutation/destroy).
- `pub fn (d &Deque[T]) len() int`, `cap() int`, `max_cap() int`, `is_empty() bool`
- `pub fn (mut d Deque[T]) clear()`, `pub fn (mut d Deque[T]) destroy()`

### `FlatMap[K, V]`
Sorted dense key-value map using parallel contiguous buffers and binary search (`CompareFn[K]`). Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct FlatMapConfig { pub: initial_cap int; max_cap int }` (`1 <= initial_cap <= max_cap`)
- `pub struct FlatMapEntry[K, V] { pub: key K; value V }`
- `pub fn new_flat_map[K, V](cfg FlatMapConfig, cmp CompareFn[K]) !FlatMap[K, V]`
- `pub fn (mut m FlatMap[K, V]) insert(key K, value V) !` — O(n) shift; rejects existing key with `err_duplicate_key` and capacity breach with `err_full`.
- `pub fn (mut m FlatMap[K, V]) set(key K, value V) !` — upserts key; O(log n) update or O(n) insert.
- `pub fn (mut m FlatMap[K, V]) replace(key K, value V) !V` — O(log n); replaces existing key returning prior value, or `err_not_found`.
- `pub fn (m &FlatMap[K, V]) get(key K) ?V`, `contains(key K) bool` — O(log n).
- `pub fn (mut m FlatMap[K, V]) remove(key K) ?V` — O(n); returns removed value or `none`.
- `pub fn (m &FlatMap[K, V]) entry_at(index int) !FlatMapEntry[K, V]` — O(1) ascending sorted order access.
- `pub fn (m &FlatMap[K, V]) len() int`, `cap() int`, `max_cap() int`, `is_empty() bool`
- `pub fn (mut m FlatMap[K, V]) clear()`, `pub fn (mut m FlatMap[K, V]) destroy()`
