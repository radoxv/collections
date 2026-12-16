# Changelog

User-visible changes, newest release first.

## [Unreleased]

## 0.3.0

- `collections.cache`: add explicit opt-in `.s3fifo` policy to `AdmissionMode` and `Cache[K, V]` (`small_max_entries`, `small_max_weight`, `ghost_max_entries` in `CacheConfig`) implementing three-queue Small/Main/Ghost FIFO eviction with 2-bit saturating hit frequency counters, variable weights, monotonic TTL expiration, thread safety, and idempotent `destroy()`; add O(1) `expiry_count`/`min_expiry_ns` fast-path tracking across all `Cache` admission modes to avoid full-list TTL scans when no entries are due.
- `collections.tree`: add pure portable V Adaptive Radix Tree `Art[V]` (`ArtConfig`, `ArtScanEntry[V]`, `new_art`, `insert`, `set`, `get`, `contains`, `remove`, `longest_prefix`, `prefix_count`, `prefix_key_bytes`, `prefix_scan_into`, `node_count`, `byte_len`) with `Node4`/`Node16`/`Node48`/`Node256` adaptive nodes, pessimistic path compression, 8-byte inline key/prefix storage, hysteresis shrinking (`37`/`12`/`3`), binary `0x00`/empty key support, iterative removal/scan/teardown, and explicit `max_entries`/`max_nodes`/`max_key_bytes` limits.

## 0.2.0

- `collections.bitset` & `collections.search`: add adaptive exponential+binary galloping intersection to Roaring `Bitmap.intersection` (array-by-array and skewed container-key matching) and zero-allocation `SortedView[T].intersect_into` (`err_buffer_too_small = 21107`), plus `SelectIndex.total_zeros()` and `SelectIndex.select_zero(k)`.
- `collections.tree`: add monotonic mutation versioning (`ver &u64`, `version() u64`) to `RadixTree[V]` and zero-allocation compressed-edge `RadixCursor[V]` (`cursor()`, `RadixStep`, `step_byte`, `step_bytes`, `step_prefix`, `child_count`, `child_byte`, `child_cursor`, `prune_subtree`, `reset`, `err_out_of_bounds = 20511`) with fail-closed `err_iterator_invalidated`.
- `collections.probability`: add static deterministic 3-wise `BinaryFuse8` and `BinaryFuse16` filters (`BinaryFuseConfig`, explicit `DuplicatePolicy` `.reject`/`.deduplicate`, bounded `max_build_retries`, `err_build_failed = 20805`, `err_duplicate_key = 20806`) with guaranteed zero false negatives and idempotent `destroy()`.
- `collections.search`: add compressed monotone `u64` `EliasFano` index (`new_elias_fano`, `at`, `lower_bound`, `rank`, `next_geq`, `contains`, `byte_len`, `bits_per_element`) reusing `collections.bitset.SelectIndex` with exact handling of empty inputs, duplicates, all-zero lists, and inclusive `max_u64`.
- `collections`: add zero-allocation stable 8-bit LSD radix sort (`radix_sort_u32_into`, `radix_sort_u64_into`, `radix_sort_entries_u32_into`, `radix_sort_entries_u64_into`, `RadixEntryU32`, `RadixEntryU64`, `radix_sort_insertion_cutoff = 96`) with constant-digit skipping, exact odd/even ping-pong parity handling, atomic `err_buffer_too_small`, and aliasing rejection.
- CI & release: enable `attach_drift_evidence: true` in `.github/workflows/release.yml`, update CI `v_deps` to `radoxv/base@v0.2.4` and `radoxv/memory@v0.2.0`, adopt `vlint` v2 policy with updated rules in `vlint.toml`, and link `upstream-v.md` and Assertide in `AGENTS.md`.

## 0.1.1 — 2026-12-11

- Harden all 16 raw `vcalloc` allocations in `collections.bitset` and `collections.tree` with checked `u64` byte-product overflow bounds and explicit `nil` checks (`VL061`).
- Harden native test and law suites against `-gc none` error-path rollback leaks (`VL051`), anonymous slice arguments (`VL050`), and V 0.5.3 combined-test blank-discard `or`-blocks (`VL060`).
- Add repeatable seeded differential benchmarks (`tools/bench/collections_bench.v`, `make bench`, and `docs/benchmarks.md`) covering `hash` vs native V `map`, `search` static layouts, and `queue` throughput with quality-equivalence assertions.
- Align `make vet` with CI per-file `v vet` coverage, ensure `make lint` prints diagnostics under `set -e`, and pin the reusable CI workflow in `.github/workflows/ci.yml` to commit SHA `da0708452a3cd369b9f6bbbd46c31ea8c061b220`.

## 0.1.0 — 2026-12-09

Initial open-source release under the MIT License.

- `collections`: explicit-lifetime `FixedVec[T]`, `SmallVec[T]` (8 inline slots + explicit `max_cap` spill), `Deque[T]`, sorted `FlatMap[K, V]`, and shared `CompareFn[T]` comparators.
- `collections.slots`: process-unique generational `Handle`, `SlotMap[T]` with explicit `WrapPolicy` (`.retire_slot` / `.wrap_nonzero`), `SparseSet[T]`, and `DenseStore[T]` with `swap_remove_at`.
- `collections.queue`: local bounded `Ring[T]` (FIFO, no overwrite), concurrent bounded `Queue[T]` with `base.context.Context` cancellation/deadline integration and close/drain semantics, acquire/release `SpscQueue[T]`, and 2-phase atomic-publication `MpscQueue[T]` with linearizable `close_frontier`.
- `collections.bitset`: fixed-universe `BitSet` with trailing-bit masking, Roaring-style canonical `Bitmap`, and owned `RankIndex` / `SelectIndex`.
- `collections.hash`: keyed SipHash-2-4 `HashBuilder` / `HashSeed`, Swiss-metadata `HashMap[K, V]`, `HashSet[T]`, and backward-shift `RobinHoodMap[K, V]`.
- `collections.tree`: in-memory `BTree[K, V]` with half-open `[lo, hi)` range queries and version-checked owning `BTreeRangeIter`, path-compressed `RadixTree[V]`, augmented `IntervalTree[T]`, and binary `Heap[T]`.
- `collections.cache`: weight-bounded `LruCache[K, V]`, `TinyLfuPolicy`, and thread-safe monotonic-clock TTL `Cache[K, V]` (`clone_handle()`, explicit `AdmissionMode`, `ExpiryMode`, and `CacheStats`).
- `collections.text`: UTF-8 validated `Rope` (chunk tree with snapshot), `TextIndex` (LF byte/rune line indexing), bounded `Interner` (`SymbolId` with stable pre-allocated NUL-terminated arena), and `GapBuffer`.
- `collections.probability`: seeded `Bloom`, `CountMin`, `Hll` (HyperLogLog), and explicit-failure `CuckooFilter` with full reverse-log rollback on relocation failure.
- `collections.persistent`: atomically ref-counted structurally shared `PersistentMap[K, V]` (HAMT), `PersistentVector[T]` (32-way trie), `PersistentSet[T]`, and freeze-once `TransientMap[K, V]` / `TransientVector[T]`.
- `collections.spatial`: bit-checked `morton2`/`morton3` (and inverses), `SpatialGrid[T]`, bounded `QuadTree[T]`, and conservative `Bvh[T]` over minimal self-contained coordinate descriptors (`Point2`, `Bounds2`, `Bounds3`, `Ray3`).
- `collections.search`: validated `SortedView[T]`, breadth-first `Eytzinger[T]`, block-layout `ImplicitBTree[T]`, and collation-explicit `PrefixIndex`.
- Uses `radoxv/base` (`v0.2.0`) and `radoxv/memory` (`v0.1.0`) as its only external runtime dependencies. Verified on V 0.5.3 (default GC and `-gc none`: 0 leaks under ASan/LSan/UBSan, 0 races under TSan, `vlint` 0.2.1 policy checks, and 12 owner-approved DRIFT behaviour contracts / 120 verified cases with mutants).
