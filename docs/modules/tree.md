# Module `collections.tree` (Layer 2 — P2)

`import collections.tree`

In-memory ordered trees and heaps: `BTree[K, V]`, path-compressed
`RadixTree[V]`, Adaptive Radix Tree `Art[V]`, augmented `IntervalTree[T]`, and binary `Heap[T]`. On-disk
B+trees belong in downstream storage adapters. Runtime dependencies:
`collections`, `memory`, `base.errors`.

## Error Codes (`20500..20599`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20501` | `.invalid_input` | Invalid B-tree degree (`< 2`), non-positive limits, or nil comparator |
| `err_uninitialized` | `20502` | `.invalid_input` | Operation called on zero-value or destroyed tree/heap |
| `err_full` | `20503` | `.limit_exceeded` | Insertion exceeded explicit `max_entries` / `max_nodes` / `max_cap` / `max_key_bytes` |
| `err_duplicate_key` | `20504` | `.conflict` | `insert` attempted on an existing key |
| `err_not_found` | `20505` | `.not_found` | `IntervalTree.remove` on missing entry ID |
| `err_invalid_range` | `20506` | `.invalid_input` | `range` with `cmp(lo, hi) > 0`, or `Interval` with `start >= end` |
| `err_iterator_invalidated` | `20507` | `.conflict` | `BTreeRangeIter` or `RadixCursor` used after owning tree mutation |
| `err_empty` | `20508` | `.not_found` | `Heap.replace_top` called on empty heap |
| `err_overflow` | `20509` | `.invalid_input` | Allocation or capacity overflow |
| `err_buffer_too_small` | `20510` | `.invalid_input` | Output slice `out.len < match_count` (or `key_buf.len < key_bytes`) in `range_into` / `overlap_into` / `prefix_scan_into` (atomic: buffers unchanged) |
| `err_out_of_bounds` | `20511` | `.invalid_input` | `RadixCursor` child index or edge offset outside valid bounds |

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

### `RadixTree[V]` & Zero-Allocation `RadixCursor[V]`
Path-compressed radix tree over owned byte/string keys with explicit
`max_entries`, `max_key_bytes`, and monotonic mutation version tracking
(`version() u64`). Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct RadixConfig { pub: max_entries int; max_key_bytes int }` (`max_entries >= 1`, `max_key_bytes >= 1`)
- `pub struct PrefixMatch[V] { pub: matched_len int; value V }`
- `pub struct RadixStep { pub: matched bool; advanced int }`
- `pub fn new_radix_tree[V](cfg RadixConfig) !RadixTree[V]`
- `pub fn (mut r RadixTree[V]) insert(key string, value V) !` — rejects duplicate (`err_duplicate_key`), `key.len > max_key_bytes` (`err_full`), or `len >= max_entries` (`err_full`).
- `pub fn (mut r RadixTree[V]) set(key string, value V) !`
- `pub fn (r &RadixTree[V]) get(key string) ?V`, `contains(key string) bool`
- `pub fn (mut r RadixTree[V]) remove(key string) ?V` — collapses redundant single-child internal nodes.
- `pub fn (r &RadixTree[V]) longest_prefix(key string) ?PrefixMatch[V]` — returns longest stored prefix of `key` and its value, or `none`.
- `pub fn (r &RadixTree[V]) prefix_count(prefix string) int` — count of stored keys starting with `prefix`.
- `pub fn (r &RadixTree[V]) cursor() !RadixCursor[V]` — opens a zero-allocation, non-owning byte-oriented cursor at the root (no `destroy()` method; owning `RadixTree[V]` must outlive cursor; any mutating `insert`/`set`/`remove`/`clear` invalidates live cursors with `err_iterator_invalidated`).
- `pub fn (r &RadixTree[V]) len() int`, `version() u64`, `is_empty() bool`
- `pub fn (mut r RadixTree[V]) clear()`, `pub fn (mut r RadixTree[V]) destroy()`
- `RadixCursor[V]` methods (0 heap allocations; copy cursor by value for O(1) DFS backtracking; byte-oriented, with Unicode segmentation handled at higher layers):
  - `is_valid() bool`, `is_pruned() bool`, `depth() int`
  - `at_node() !bool`, `has_value() !bool`, `value() !(V, bool)`, `prefix_count() !int`
  - `remaining_edge_len() !int`, `remaining_edge_byte(offset int) !u8`
  - `step_byte(b u8) !RadixStep`, `step_bytes(prefix []u8) !RadixStep`, `step_prefix(prefix string) !RadixStep` — atomic: partial mismatch leaves cursor unchanged (`RadixStep` avoids V 0.5.3 `vlang/v#33658` narrow-scalar `memdup` on `mut` receivers).
  - `child_count() !int`, `child_byte(index int) !u8`, `child_cursor(index int) !RadixCursor[V]`
  - `prune_subtree() !` — prunes descent on this cursor without affecting parent/sibling copies; `reset() !` returns to root and clears pruned state.
  - **V 0.5.3 `-gc none` note:** narrow-scalar Result methods (`at_node() !bool`, `has_value() !bool`, `child_byte() !u8`, `remaining_edge_byte() !u8`) should be isolated in small helper functions when called inside functions holding stack-owned deferred resources (`vlang/v#33658` / `vlint` `mem-narrow-result-leak`); prefer `value() !(V, bool)` when reading terminal values directly. Any cursor use after `RadixTree.destroy()` (including `is_valid()`) is undefined.

### `Art[V]` (Adaptive Radix Tree)
Pure portable V Adaptive Radix Tree (Leis et al., ICDE 2013 — zero SIMD headers)
over owned byte/string keys (including empty keys and arbitrary binary keys with
`0x00` bytes). Uses four concrete internal node classes (`Node4`, `Node16`,
`Node48`, `Node256`) with pessimistic path compression, 8-byte inline key and
prefix storage (avoiding separate key/edge heap allocations for short and 64-bit
keys), hysteresis shrinking (`Node256 -> Node48` at `<= 37`, `Node48 -> Node16`
at `<= 12`, `Node16 -> Node4` at `<= 3`) to avoid oscillating migrations under
heavy churn, and iterative removal, prefix scanning, and teardown. Bounded by
explicit `max_entries`, `max_nodes`, and `max_key_bytes`. Not thread-safe.
Single owner (`destroy()` idempotent).
- `pub struct ArtConfig { pub: max_entries int; max_nodes int; max_key_bytes int }` (all `>= 1`)
- `pub struct ArtScanEntry[V] { pub: key_offset int; key_len int; value V }`
- `pub fn new_art[V](cfg ArtConfig) !Art[V]`
- `pub fn (mut a Art[V]) insert(key string, value V) !` — rejects duplicate (`err_duplicate_key`), `key.len > max_key_bytes` (`err_full`), `len >= max_entries` (`err_full`), or internal node creation exceeding `max_nodes` (`err_full`), atomically leaving state unchanged.
- `pub fn (mut a Art[V]) set(key string, value V) !` — upserts key with the same atomic bounds enforcement.
- `pub fn (a &Art[V]) get(key string) ?V`, `contains(key string) bool`
- `pub fn (mut a Art[V]) remove(key string) ?V` — iteratively deletes key, collapses redundant single-child `Node4` paths, and shrinks internal nodes with hysteresis.
- `pub fn (a &Art[V]) longest_prefix(key string) ?PrefixMatch[V]`
- `pub fn (a &Art[V]) prefix_count(prefix string) int`
- `pub fn (a &Art[V]) prefix_key_bytes(prefix string) !int` — total raw key byte length of all stored keys starting with `prefix`.
- `pub fn (a &Art[V]) prefix_scan_into(prefix string, mut out []ArtScanEntry[V], mut key_buf []u8) !int` — overwrites `out[0..n]` in exact ascending lexicographical byte order and copies raw key bytes into `key_buf` (referenced via `key_offset`/`key_len`); preflight-validates both buffers and fails atomically with `err_buffer_too_small` leaving `out` and `key_buf` untouched if either is too small.
- `pub fn (a &Art[V]) len() int`, `node_count() int`, `byte_len() u64`, `is_empty() bool`
- `pub fn (mut a Art[V]) clear()`, `pub fn (mut a Art[V]) destroy()`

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
