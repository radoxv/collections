# Module `collections.tree` (Layer 2 — P2)

`import collections.tree`

In-memory ordered trees and heaps: `BTree[K, V]`, path-compressed
`RadixTree[V]`, augmented `IntervalTree[T]`, and binary `Heap[T]`. On-disk
B+trees belong in downstream storage adapters. Runtime dependencies:
`collections`, `memory`, `base.errors`.

## Error Codes (`20500..20599`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20501` | `.invalid_input` | Invalid B-tree degree (`< 2`), non-positive limits, or nil comparator |
| `err_uninitialized` | `20502` | `.invalid_input` | Operation called on zero-value or destroyed tree/heap |
| `err_full` | `20503` | `.limit_exceeded` | Insertion exceeded explicit `max_entries` / `max_cap` / `max_key_bytes` |
| `err_duplicate_key` | `20504` | `.conflict` | `insert` attempted on an existing key |
| `err_not_found` | `20505` | `.not_found` | `IntervalTree.remove` on missing entry ID |
| `err_invalid_range` | `20506` | `.invalid_input` | `range` with `cmp(lo, hi) > 0`, or `Interval` with `start >= end` |
| `err_iterator_invalidated` | `20507` | `.conflict` | `BTreeRangeIter` advanced after tree mutation |
| `err_empty` | `20508` | `.not_found` | `Heap.replace_top` called on empty heap |
| `err_overflow` | `20509` | `.invalid_input` | Allocation or capacity overflow |
| `err_buffer_too_small` | `20510` | `.invalid_input` | Output slice `out.len < match_count` in `range_into` / `overlap_into` (atomic: `out` unchanged) |

## Public Types & API

### `BTree[K, V]` & Owning `BTreeRangeIter[K, V]`
In-memory B-tree with explicit minimum degree `order >= 2` (node holds up to
`2*order - 1` keys), explicit `max_entries`, total `collections.CompareFn[K]`,
half-open `[lo, hi)` range queries, and monotonic mutation version checking for
iterators. Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct BTreeConfig { pub: order int; max_entries int }` (`order >= 2`, `max_entries >= 1`)
- `pub struct TreeEntry[K, V] { pub: key K; value V }`
- `pub fn new_btree[K, V](cfg BTreeConfig, cmp collections.CompareFn[K]) !BTree[K, V]`
- `pub fn (mut t BTree[K, V]) insert(key K, value V) !` — rejects duplicate (`err_duplicate_key`) or full (`err_full`).
- `pub fn (mut t BTree[K, V]) set(key K, value V) !` — upserts key.
- `pub fn (t &BTree[K, V]) get(key K) ?V`, `contains(key K) bool`
- `pub fn (mut t BTree[K, V]) remove(key K) ?V` — deletes key rebalancing/merging nodes cleanly.
- `pub fn (t &BTree[K, V]) range_into(lo K, hi K, mut out []TreeEntry[K, V]) !int` — overwrites `out[0..n]` with ascending entries satisfying `cmp(lo, k) <= 0 && cmp(k, hi) < 0` (never appends/reallocates; fails with `err_invalid_range` if `cmp(lo, hi) > 0`; preflight-counts before writing and fails atomically with `err_buffer_too_small` leaving `out` unchanged if `out.len < n`; leaves `out[n..out.len]` untouched).
- `pub fn (t &BTree[K, V]) range_iter(lo K, hi K) !BTreeRangeIter[K, V]` — **single-owner heap cursor** over half-open `[lo, hi)` (`destroy()` mandatory under `-gc none`, even after exhaustion or invalidation; owning `BTree` must outlive cursor). `next() !(TreeEntry[K, V], bool)` validates the tree's live version before dereferencing cached nodes and returns `err_iterator_invalidated` (`20507`) if mutated.
- `pub fn (t &BTree[K, V]) len() int`, `version() u64`, `is_empty() bool`
- `pub fn (mut t BTree[K, V]) clear()`, `pub fn (mut t BTree[K, V]) destroy()`

### `RadixTree[V]`
Path-compressed radix tree over owned byte/string keys with explicit
`max_entries` and `max_key_bytes`. Not thread-safe. Single owner (`destroy()`
idempotent).
- `pub struct RadixConfig { pub: max_entries int; max_key_bytes int }` (`max_entries >= 1`, `max_key_bytes >= 1`)
- `pub struct PrefixMatch[V] { pub: matched_len int; value V }`
- `pub fn new_radix_tree[V](cfg RadixConfig) !RadixTree[V]`
- `pub fn (mut r RadixTree[V]) insert(key string, value V) !` — rejects duplicate (`err_duplicate_key`), `key.len > max_key_bytes` (`err_full`), or `len >= max_entries` (`err_full`).
- `pub fn (mut r RadixTree[V]) set(key string, value V) !`
- `pub fn (r &RadixTree[V]) get(key string) ?V`, `contains(key string) bool`
- `pub fn (mut r RadixTree[V]) remove(key string) ?V` — collapses redundant single-child internal nodes.
- `pub fn (r &RadixTree[V]) longest_prefix(key string) ?PrefixMatch[V]` — returns longest stored prefix of `key` and its value, or `none`.
- `pub fn (r &RadixTree[V]) prefix_count(prefix string) int` — count of stored keys starting with `prefix`.
- `pub fn (r &RadixTree[V]) len() int`, `is_empty() bool`
- `pub fn (mut r RadixTree[V]) clear()`, `pub fn (mut r RadixTree[V]) destroy()`

### `IntervalTree[T]`
Augmented balanced search tree (AVL) over half-open integer intervals
`[start, end)` (`start < end`) maintaining subtree `max_end` across all
insertions, removals, and rotations. Allows duplicate/overlapping intervals
identified by unique monotonic `entry_id u64`. Not thread-safe. Single owner
(`destroy()` idempotent).
- `pub struct Interval { pub: start i64; end i64 }` (`start < end`)
- `pub struct IntervalEntry[T] { pub: id u64; interval Interval; value T }`
- `pub struct IntervalTreeConfig { pub: max_entries int }` (`max_entries >= 1`)
- `pub fn new_interval_tree[T](cfg IntervalTreeConfig) !IntervalTree[T]`
- `pub fn (mut t IntervalTree[T]) insert(iv Interval, value T) !u64` — rejects `iv.start >= iv.end` (`err_invalid_range`) or full (`err_full`).
- `pub fn (mut t IntervalTree[T]) remove(entry_id u64) !T` — removes entry and recomputes augmented `max_end`; fails with `err_not_found` if absent.
- `pub fn (t &IntervalTree[T]) overlap_count(query Interval) !int` — counts intervals satisfying `a.start < query.end && query.start < a.end`.
- `pub fn (t &IntervalTree[T]) overlap_into(query Interval, mut out []IntervalEntry[T]) !int` — overwrites `out[0..n]` with overlapping entries (never appends/reallocates; preflight-counts before writing and fails atomically with `err_buffer_too_small` leaving `out` intact if `out.len < n`; leaves `out[n..out.len]` untouched).
- `pub fn (t &IntervalTree[T]) len() int`, `is_empty() bool`
- `pub fn (mut t IntervalTree[T]) clear()`, `pub fn (mut t IntervalTree[T]) destroy()`

### `Heap[T]`
Binary heap parameterized by total `collections.CompareFn[T]` (`cmp(a, b) < 0`
gives higher priority to `a` — min-heap with standard ascending comparator,
max-heap with reversed comparator). Explicit `initial_cap <= max_cap`. Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub struct HeapConfig { pub: initial_cap int; max_cap int }` (`1 <= initial_cap <= max_cap`)
- `pub fn new_heap[T](cfg HeapConfig, cmp collections.CompareFn[T]) !Heap[T]`
- `pub fn (mut h Heap[T]) push(value T) !` — O(log n); fails atomically with `err_full` beyond `max_cap`.
- `pub fn (mut h Heap[T]) pop() ?T` — O(log n); extracts top element or `none`.
- `pub fn (h &Heap[T]) peek() ?T` — O(1).
- `pub fn (mut h Heap[T]) replace_top(value T) !T` — O(log n); atomically replaces top element and sifts down, failing with `err_empty` when empty.
- `pub fn (h &Heap[T]) len() int`, `cap() int`, `max_cap() int`, `is_empty() bool`
- `pub fn (mut h Heap[T]) clear()`, `pub fn (mut h Heap[T]) destroy()`
