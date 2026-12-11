# Changelog

User-visible changes, newest release first.

## [Unreleased]

- Enable `vlint` 0.3.2 rules (`ffi-win-proto-conflict`, `mem-vlib-log-leak`) in `vlint.toml` and link `upstream-v.md` and Assertide in `AGENTS.md`.
- Adopt the `vlint` v2 policy and inherit schema-aware linter selection from the shared CI workflow.
- Pin `radoxv/base` to `v0.2.2` in CI and enable all 66 `vlint` 0.3.1 rules.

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
