# Module `collections.search` (Layer 2 — P2)

`import collections.search`

Static search structures over explicitly ordered sequences with portable local
V layouts (zero dependency on `kernels` or `cpu`): `SortedView[T]`,
`Eytzinger[T]`, block-layout `ImplicitBTree[T]`, collation-explicit
`PrefixIndex`, and compressed monotone `EliasFano`. Runtime dependencies:
`collections`, `collections.text`, `collections.bitset`, `memory`,
`base.errors`, `math.bits`.

## Error Codes (`21100..21199`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `21101` | `.invalid_input` | Nil comparator, invalid `block_len < 2`, `.unset` `Collation`, comparator mismatch, or aliased `dst` |
| `err_uninitialized` | `21102` | `.invalid_input` | Operation called on zero-value or destroyed index |
| `err_not_sorted` | `21103` | `.invalid_input` | Input slice violates non-decreasing order under declared comparator/collation |
| `err_out_of_bounds` | `21104` | `.invalid_input` | Index outside `[0, len)` |
| `err_invalid_utf8` | `21105` | `.invalid_input` | Invalid UTF-8 string passed to `PrefixIndex` constructor or `prefix` query |
| `err_overflow` | `21106` | `.invalid_input` | Index allocation size overflow |
| `err_buffer_too_small` | `21107` | `.invalid_input` | Destination slice `dst.len < n` in `SortedView.intersect_into` (atomic: `dst` unchanged) |

## Shared Types
- `pub struct IndexRange { pub: start int; end int }` — half-open `[start, end)` range (`len() int` returns `end - start`, `is_empty() bool`).
- `pub enum Collation { unset; byte_lex; ascii_ci }` — `.unset` fails closed; `.byte_lex` compares UTF-8 bytes lexicographically; `.ascii_ci` folds ASCII `A..Z` to `a..z` deterministically.

## Public Types & API

### `SortedView[T]`
Non-owning read-only view over a caller-owned slice `items []T` whose
non-decreasing order (`cmp(items[i], items[i+1]) <= 0`) is **verified at
construction**. Zero heap allocations (no `destroy()` method; valid while
`items` remains alive and unmutated). On a zero value `SortedView[T]{}`,
`lower_bound`/`upper_bound` return `0`, `find` returns `none`, `contains`
returns `false`, and `at` returns `err_uninitialized`.
- `pub fn new_sorted_view[T](items []T, cmp collections.CompareFn[T]) !SortedView[T]` — O(n) validation; rejects nil `cmp` (`err_invalid_config`) or unsorted input (`err_not_sorted`). Empty slice is valid.
- `pub fn (v SortedView[T]) lower_bound(key T) int` — O(log n); smallest `i in [0, len]` with `items[i] >= key`.
- `pub fn (v SortedView[T]) upper_bound(key T) int` — O(log n); smallest `i in [0, len]` with `items[i] > key`.
- `pub fn (v SortedView[T]) equal_range(key T) IndexRange` — `[lower_bound(key), upper_bound(key))`.
- `pub fn (v SortedView[T]) find(key T) ?int` — returns smallest index `i` where `cmp(items[i], key) == 0`, or `none`.
- `pub fn (v SortedView[T]) contains(key T) bool`
- `pub fn (v SortedView[T]) at(index int) !T`, `len() int`, `is_empty() bool`
- `pub fn (v SortedView[T]) intersect_into(other SortedView[T], mut dst []T) !int` — computes sorted multiset intersection into `dst[0..n]` with 0 heap allocations, adaptively switching between linear two-cursor merge and exponential+binary galloping when lengths are skewed (`>= 16x`). Rejects uninitialized views (`err_uninitialized`), differing comparators or aliased `dst` (`err_invalid_config`), and fails atomically with `err_buffer_too_small` leaving `dst` untouched if `dst.len < n`.

### `Eytzinger[T]`
Immutable breadth-first binary search tree layout (1-based array `tree[1..n]`)
storing parallel `orig_idx[1..n]` so every match maps back to its **exact
original sorted index** (returning the smallest matching original index on
duplicates, matching `SortedView.find` and `SortedView.lower_bound`). Validates
sortedness at construction. Single owner (`destroy()` idempotent).
- `pub fn new_eytzinger[T](items []T, cmp collections.CompareFn[T]) !Eytzinger[T]` — O(n) validation + O(n) in-order BFS build.
- `pub fn (e &Eytzinger[T]) lower_bound(key T) int` — O(log n); returns smallest original index `i in [0, len]` where `items[i] >= key` (or `len` if all elements `< key`).
- `pub fn (e &Eytzinger[T]) find(key T) ?int` — returns smallest original index `i` where `cmp(items[i], key) == 0`, or `none`.
- `pub fn (e &Eytzinger[T]) contains(key T) bool`
- `pub fn (e &Eytzinger[T]) at_original(orig_idx int) !T`, `len() int`, `is_empty() bool`
- `pub fn (mut e Eytzinger[T]) destroy()`

### `ImplicitBTree[T]`
Immutable implicit B-tree block layout with explicit caller-supplied
`block_len int` (`block_len >= 2`, e.g. `4`, `8`, `16` keys per block —
mechanism separated from hardware policy without importing `cpu`; callers
should benchmark layout choices against `SortedView[T]` for their workload).
Validates sortedness at construction and preserves exact original-index mapping
(returning the smallest matching index on duplicates). Single owner (`destroy()`
idempotent).
- `pub fn new_implicit_btree[T](items []T, block_len int, cmp collections.CompareFn[T]) !ImplicitBTree[T]`
- `pub fn (t &ImplicitBTree[T]) lower_bound(key T) int` — O(log_B n); exact parity with `SortedView.lower_bound`.
- `pub fn (t &ImplicitBTree[T]) find(key T) ?int` — exact smallest original index parity with `SortedView.find`.
- `pub fn (t &ImplicitBTree[T]) contains(key T) bool`
- `pub fn (t &ImplicitBTree[T]) block_len() int`, `len() int`, `is_empty() bool`
- `pub fn (mut t ImplicitBTree[T]) destroy()`

### `PrefixIndex`
Immutable owned sorted UTF-8 string prefix index with explicit `Collation`
(`.byte_lex` or `.ascii_ci`; `.unset` fails closed). Clones input strings into
owned storage on construction using `collections.text.is_valid_utf8` (callers
may free constructor inputs immediately; rollback frees partial clones on error).
Single owner (`destroy()` idempotent).
- `pub fn new_prefix_index(items []string, collation Collation) !PrefixIndex` — validates `collation != .unset`, UTF-8 of every item, and non-decreasing order under `collation` (`err_not_sorted`).
- `pub fn (p &PrefixIndex) prefix(text string) !IndexRange` — O(log n * text.len); validates UTF-8 of `text` and returns exact half-open `[start, end)` range of entries having prefix `text` under `collation`. Empty `text` matches `[0, len)`.
- `pub fn (p &PrefixIndex) at(index int) !string` — returns **borrowed** `string` view (**never free**; valid until `destroy()`).
- `pub fn (p &PrefixIndex) len() int`, `collation() Collation`, `is_empty() bool`
- `pub fn (mut p PrefixIndex) destroy()`

### `EliasFano` (Compressed Monotone `u64` Index)
Immutable bit-packed Elias–Fano index over a validated non-decreasing `[]u64`
sequence, storing bit-packed lower bits (`l in [0, 63]` derived from inclusive
`u_max = items[n-1]` without `u_max + 1` overflow) and upper bits indexed via
`collections.bitset.SelectIndex` (`select` and `select_zero`). Handles empty
sequences, all-zero lists, duplicate runs (O(log bucket) binary search for large
buckets), sparse universes, and inclusive `max_u64`. Single owner (`destroy()`
idempotent).
- `pub struct EliasFanoMatch { pub: index int; value u64 }`
- `pub fn new_elias_fano(items []u64) !EliasFano` — validates non-decreasing order (`err_not_sorted`) and checked stream sizing (`err_overflow`); empty input is valid.
- `pub fn (ef &EliasFano) at(index int) !u64` — O(log W); exact parity with `SortedView[u64].at(index)`; fails with `err_uninitialized` or `err_out_of_bounds`.
- `pub fn (ef &EliasFano) lower_bound(x u64) int` — O(log W + log bucket); smallest index `i in [0, len]` with `items[i] >= x` (exact parity with `SortedView[u64].lower_bound(x)`).
- `pub fn (ef &EliasFano) rank(x u64) int` — count of indexed elements strictly `< x` (half-open `[0, x)` convention, equal to `lower_bound(x)`).
- `pub fn (ef &EliasFano) next_geq(x u64) ?EliasFanoMatch` — returns `{ index, value }` for the smallest `i` with `items[i] >= x`, or `none` if uninitialized/empty/`x > max`.
- `pub fn (ef &EliasFano) contains(x u64) bool`
- `pub fn (ef &EliasFano) len() int`, `is_empty() bool`, `low_bits() int`, `byte_len() int`, `bits_per_element() f64`
- `pub fn (mut ef EliasFano) destroy()`
