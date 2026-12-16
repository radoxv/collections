# Architecture — `radoxv/collections`

`radoxv/collections` is a Level-3 V data-structures library depending
**exclusively** on `radoxv/base` (`base.errors`, `base.context`, `base.resources`)
and `radoxv/memory` (`memory`) plus pinned V 0.5.3 `vlib`, with a strictly
acyclic import DAG.

## 1. Repository Layout

Root-level V module layout (`v.mod` with `name: 'collections'` at repo root
alongside `collections.v` and 11 submodule directories) guarantees identical
import paths (`import collections`, `import collections.slots`, …,
`import collections.search`) both inside the repository and from external
`VMODULES` consumers (verified by `make ext-probe`).

```text
collections.v                     # Layer 0: root module `collections` (FixedVec, SmallVec, Deque, FlatMap, CompareFn, radix_sort_*_into)
slots/                            # Layer 2: `collections.slots` (Handle, WrapPolicy, SlotMap, SparseSet, DenseStore)
queue/                            # Layer 1: `collections.queue` (Ring, Queue, SpscQueue, MpscQueue)
bitset/                           # Layer 1: `collections.bitset` (BitSet, Bitmap, RankIndex, SelectIndex)
hash/                             # Layer 2: `collections.hash` (HashSeed, HashBuilder, HashMap, HashSet, RobinHoodMap)
tree/                             # Layer 2: `collections.tree` (BTree, RadixTree, RadixCursor, Art, IntervalTree, Heap)
cache/                            # Layer 3: `collections.cache` (LruCache, TinyLfuPolicy, Cache LRU/TinyLFU/S3-FIFO, ExpiryMode, CacheStats)
text/                             # Layer 2: `collections.text` (Rope, TextIndex, Interner, GapBuffer)
probability/                      # Layer 3: `collections.probability` (Bloom, CountMin, Hll, CuckooFilter, BinaryFuse8, BinaryFuse16)
persistent/                       # Layer 3: `collections.persistent` (PersistentMap, PersistentVector, PersistentSet, Transient*)
spatial/                          # Layer 2: `collections.spatial` (morton2/3, SpatialGrid, QuadTree, Bvh)
search/                           # Layer 3: `collections.search` (SortedView, Eytzinger, ImplicitBTree, PrefixIndex, EliasFano)
docs/
  api-design.md                   # API design conventions and checklist
  architecture.md                 # This document
  ownership-lifetime.md           # GC default & -gc none ownership, iterators, ABA, threads, ref-counting, vlint rules
  laws.md                         # Mathematical laws and compliance suites per module
  contract.md                     # DRIFT 0.3 assurance boundary
  evidence.md                     # Evidence capture and reproducibility
  governance.md                   # Owner-controlled DRIFT governance activation
  release.md                      # Release and packaging checklist
  testing.md                      # Verification strategy
  modules/                        # Per-module public API & invariant specifications (12 files)
.drift/
  config.toml                     # Area configuration (owner approval required)
  profiles/collections-api@1.toml # Typed domain profile
  contracts/collections-*.toml    # 12 behavioural contracts
vlint.toml                        # Fail-closed vlint v2 policy (gc_none = true, v_version = "0.5.3")
examples/                         # Minimal compilable usage examples
tools/                            # Dev-only scripts, pinned tools/v-commit, and tools/drift/ (bridge, tests, runners)
```

## 2. Strictly Acyclic DAG (External & Internal)

Production runtime imports flow strictly downward and are enforced by an
explicit per-module allow-list and forbidden-prefix list (`kernels`, `cpu`,
`data`, `flow`, `storage`, `ai`, `check`, `geometry`, `drift_v`) in
`python3 tools/check_imports.py`:

```text
radoxv/collections (Level 3):
  Layer 3:  collections.cache       ──► collections.hash, memory, base.errors, base.context, (vlib: sync, sync.stdatomic)
            collections.probability ──► collections.bitset, collections.hash, memory, base.errors, (vlib: math, math.bits)
            collections.persistent  ──► collections.hash, memory, base.errors, (vlib: sync.stdatomic)
            collections.search      ──► collections, collections.text, collections.bitset, memory, base.errors, (vlib: math.bits)
  Layer 2:  collections.slots       ──► memory, base.errors, (vlib: sync.stdatomic)
            collections.hash        ──► memory, base.errors
            collections.tree        ──► collections, memory, base.errors
            collections.text        ──► collections.hash, memory, base.errors, (vlib: sync.stdatomic)
            collections.spatial     ──► memory, base.errors, (vlib: math)
  Layer 1:  collections.queue       ──► memory, base.errors, base.context, base.resources, (vlib: sync, sync.stdatomic, time)
            collections.bitset      ──► memory, base.errors, (vlib: math.bits)
  Layer 0:  collections             ──► memory, base.errors, base.resources

Sole external runtime dependencies:
  radoxv/memory (v0.2.0, Level 2)   ──► radoxv/base
  radoxv/base   (v0.2.4, Level 1)   ──► (vlib only)
```

### Runtime vs Dev Import Separation

| Relation kind | Modules / artifacts | Enters runtime DAG? |
|---|---|---|
| `runtime_import` | Edges shown above (`collections.*`, `memory`, `base.*`, `sync`, `sync.stdatomic`, `time`, `math`) | Yes |
| `test_import` | `*_test.v` files across repo root and 11 submodules | No (test build only) |
| `tool` | `tools/*.py`, `vlint`, `drift` | No |
| `concept` | Design-level relations (`collections.search -> cpu`, `collections.spatial -> geometry`) | No |

## 3. Key Architectural Decisions

### A. Zero Coupling to `kernels` and `cpu` (Parallel Level-3 Build)
`collections` develops in parallel with `radoxv/kernels` and must never depend
on `kernels` or `cpu`:
- `collections.search` (`Eytzinger`, `ImplicitBTree`) takes explicit `block_len`
  and portable V binary/layout operations instead of runtime CPU topology probes.
- `collections.bitset` and `collections.hash` use portable 64-bit word popcount
  and 1-byte Swiss-table control scanning without ISA-specific headers or flags
  (`vlint` `ffi-isa-header-hazard`).

### B. Self-Contained Spatial Indexing Descriptors (Zero `geometry` Dependency)
Unlike `memory.compact` (which was excluded from `radoxv/memory` to prevent a
true cycle back to downstream `collections.slots`), `collections.spatial` has
no cyclic dependency: `geometry` is deferred and not yet part of the build DAG.
Following Design Standard 0.2 Section 08, `collections.spatial` defines minimal,
checked indexing descriptors (`Point2`, `Bounds2`, `Bounds3`, `Ray3`) together
with only the AABB-overlap and ray-box slab predicates required by spatial
indexing. General geometric algebra (matrices, affine transforms, polygons,
CSG, and exact geometric predicates) stays out of scope for future `geometry`;
downstream adapters can convert `geometry` types into `spatial.Bounds*` /
`spatial.Ray3` with zero cost.

### C. Explicit Separation of Local Ring vs Concurrent Queues
Per Design Standard 0.2 Section 05:
- `collections.queue.Ring[T]` is a local, single-owner bounded FIFO buffer
  (`push(v) !` fails with `err_full`, `pop() ?T` returns `none` when empty,
  zero locks, zero `close()`, zero `context`). `new_ring[T](capacity)` is the
  explicit convenience constructor with `zero_on_clear: false`; callers wanting
  explicit scrubbing use `new_ring_with_config`.
- `collections.queue.Queue[T]` is a concurrent bounded FIFO queue (`try_push(v) !bool`,
  `try_pop() !(T, bool)`, blocking `push(mut ctx, v) !` / `pop(mut ctx) !T`,
  monotonic `close()` with FIFO drain, and distinct `err_closed` vs temporary
  empty vs `err_canceled` / `err_deadline_exceeded`).
- `SpscQueue[T]` and `MpscQueue[T]` provide lock-free acquire/release and
  2-phase atomic-publication bounded queues with linearizable `close_frontier`
  under the exact same `try_push` / `try_pop` / `close` semantics (safe for all
  capacities `>= 1`, including `capacity == 1`).

### D. Strict Separation of Mechanism from Policy
No module embeds hidden defaults:
- Every bounded container requires explicit positive capacity / `max_cap` /
  `max_entries` / `max_weight` / `max_bytes`.
- Every hash-based surface (`HashMap`, `HashSet`, `RobinHoodMap`, `LruCache`,
  `Cache`, `TinyLfuPolicy`, `Interner`, `Bloom`, `CountMin`, `Hll`,
  `CuckooFilter`, `PersistentMap`, `PersistentSet`) requires an explicit
  caller-supplied `hash.HashSeed` (any 128-bit `(k0, k1)` is valid; all-zero is
  a deterministic test key, never implicit cryptographic entropy — callers
  exposed to untrusted inputs must supply an unpredictable seed).
- Policy enums (`WrapPolicy`, `AdmissionMode`, `ExpiryMode`, `Collation`) define
  `.unset` as their zero value and fail closed when left unset. Boolean
  scrubbing toggles (`zero_on_remove`, `zero_on_clear`, `zero_on_pop`) default
  to `false` per V struct semantics and are documented explicitly as opt-in
  best-effort scrubbing.
- Total ordering (`CompareFn[T]`) and monotonic clocks (`base.context.MonotonicClockRef`)
  are explicitly injected rather than hidden behind globals or wall clocks.

### E. Stable Disjoint Error Code Ranges + `base.errors.Code` Categories
Every error across all 12 modules is created with
`base.errors.new_literal(local_code, category, 'static literal')` — guaranteeing
stable local codes, canonical `errors.category_of(err)` classification, and
0 heap string leaks under `-gc none`:

| Module | Local code range |
|---|---|
| `collections` | `20000..20099` |
| `collections.slots` | `20100..20199` |
| `collections.queue` | `20200..20299` |
| `collections.bitset` | `20300..20399` |
| `collections.hash` | `20400..20499` |
| `collections.tree` | `20500..20599` |
| `collections.cache` | `20600..20699` |
| `collections.text` | `20700..20799` |
| `collections.probability` | `20800..20899` |
| `collections.persistent` | `20900..20999` |
| `collections.spatial` | `21000..21099` |
| `collections.search` | `21100..21199` |

## 4. Module Specifications

- [collections](modules/collections.md) · [slots](modules/slots.md) · [queue](modules/queue.md) · [bitset](modules/bitset.md) · [hash](modules/hash.md) · [tree](modules/tree.md)
- [cache](modules/cache.md) · [text](modules/text.md) · [probability](modules/probability.md) · [persistent](modules/persistent.md) · [spatial](modules/spatial.md) · [search](modules/search.md)
- [Ownership & Lifetime](ownership-lifetime.md) · [Mathematical Laws](laws.md) · [API Design Guidelines](api-design.md)
