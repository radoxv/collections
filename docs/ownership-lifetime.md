# Ownership, Lifetime (`-gc none`), View Invalidation, and Error Atomicity

This document specifies the memory, ownership, view-lifetime, invalidation, concurrency, and error-atomicity contracts for `radoxv/collections` under both **V default GC** and **`-gc none`** (0 leaks and 0 ASan/UBSan findings verified locally on Linux x86-64 via `make lsan`, plus 0 data races via `make tsan`).

V does not provide static affine/move-only borrow checking or automatic RAII destructors. `radoxv/collections` therefore never claims compile-time borrow checking; instead, it enforces deterministic lifecycle through single-owner contracts, non-owning views/iterators without destructors, generation/store-ID checks (`Handle`, `SymbolId`), atomic reference counting for shared concurrent queues/caches and persistent trie nodes, idempotent `close()`/`destroy()`, static-literal `StructuredError` returns, and sanitizer-verified tests.

---

## 1. Dual-Mode Ownership Matrix (GC Default & `-gc none`)

| Category | Public types | Cleanup under `-gc none` | Copy rule |
|---|---|---|---|
| **Value (0 heap)** | `Handle`, `WrapPolicy`, `SymbolId`, `HashSeed`, `HashBuilder`, `Interval`, `LinePos`, `ByteRange`, `AdmissionMode`, `ExpiryMode`, `ExpirySpec`, `CacheStats`, `Point2`, `Bounds2`, `Bounds3`, `Ray3`, `Collation`, `IndexRange`, `RadixStep`, `ArtScanEntry[V]`, `DuplicatePolicy`, `RadixEntryU32`, `RadixEntryU64`, `EliasFanoMatch`, all `*Config` structs | None | Freely copyable |
| **Non-owning view / iterator (0 heap, borrowed)** | `memory.View[T]`, `SortedView[T]`, `DequeIter[T]`, `SlotMapIter[T]`, `RingIter[T]`, `BitSetIter`, `BitmapIter`, `RadixCursor[V]` | **Never free/destroy** (no `destroy()` method) | Read-only views/iterators/cursors may be copied while owner is alive and unmutated; invalidated on owner mutation/resize/clear/destroy (`RadixCursor[V]` enforces live version checking with `err_iterator_invalidated` across `insert`/`set`/`remove`/`clear` while the owning `RadixTree[V]` stays alive; any use after `RadixTree.destroy()`, including `is_valid()`, is undefined) |
| **Single-owner heap container / owning cursor** | `FixedVec[T]`, `SmallVec[T]`, `Deque[T]`, `FlatMap[K, V]`, `SlotMap[T]`, `SparseSet[T]`, `DenseStore[T]`, `Ring[T]`, `BitSet`, `Bitmap`, `RankIndex`, `SelectIndex`, `HashMap[K, V]`, `HashSet[T]`, `RobinHoodMap[K, V]`, `BTree[K, V]`, `BTreeRangeIter[K, V]`, `RadixTree[V]`, `Art[V]`, `IntervalTree[T]`, `Heap[T]`, `LruCache[K, V]`, `TinyLfuPolicy`, `Rope`, `TextIndex`, `Interner`, `GapBuffer`, `Bloom`, `CountMin`, `Hll`, `CuckooFilter`, `BinaryFuse8`, `BinaryFuse16`, `SpatialGrid[T]`, `QuadTree[T]`, `Bvh[T]`, `Eytzinger[T]`, `ImplicitBTree[T]`, `PrefixIndex`, `EliasFano` | Call `destroy()` once owned use ends (idempotent under `-gc none`; call `destroy()` on `BTreeRangeIter` even after exhaustion or `err_iterator_invalidated`) | **Single owner only:** do not destroy shallow copies; use explicit `clone` / `snapshot` / `copy_into` for independent copies |
| **Ref-counted shared-state handle** | `Queue[T]`, `SpscQueue[T]`, `MpscQueue[T]`, `Cache[K, V]`, `PersistentMap[K, V]`, `PersistentVector[T]`, `PersistentSet[T]`, `TransientMap[K, V]`, `TransientVector[T]` | Call `destroy()` on every owned handle (and `close()` on queues before teardown when producers finish); shared heap nodes/states free when atomic `ref_count == 0` | **Single owner per handle:** use `clone_handle()` before cross-thread handoff (source handle must remain live during `clone_handle()`); never copy `Transient*` structs or destroy shallow struct copies |

---

## 2. Explicit Lifetime & Invalidation Rules

### A. Supported `T` / `K` / `V` Element Domain & Owned Strings
1. **Externally owned value domain (POD / immutable borrowed references):** Generic containers store `T`, `K`, and `V` verbatim without running element destructors on overwrite, eviction, `clear()`, `remove()`, or `destroy()`. If a caller stores heap-backed references (such as `string`) inside generic `T`/`K`/`V`, the caller must keep those external backing buffers immutable and alive through the **last borrowing entry, persistent snapshot, or returned value** — never relying on container teardown or cache eviction to free them.
2. **Owned UTF-8/byte text containers vs borrowed views:**
   - `RadixTree[V]`, `Art[V]`, `Rope`, `TextIndex`, `Interner`, `GapBuffer`, and `PrefixIndex` own their internal byte storage (callers may free constructor/insert `string` arguments immediately after the call returns).
   - `Rope.to_string()` and `GapBuffer.to_string()` return **caller-owned** `string` values (must be freed under `-gc none`).
   - `Interner.resolve(id)` and `PrefixIndex.at(index)` return **borrowed** `string` views (**never free**; valid until `Interner.destroy()` / `PrefixIndex.destroy()`). `Interner` pre-allocates its `max_bytes` backing arena upfront at construction so subsequent `intern()` calls never relocate or invalidate previously resolved strings.

### B. Borrowed Views & Iterator Invalidation
1. **Pointer-captured iterators (V 0.5.3 `-gc none` safety):** Zero-heap iterators capture only internal backing pointers/metadata (never `&Container`), preventing V 0.5.3 escape analysis from heap-promoting stack-allocated containers via `memdup`.
2. **Contractual invalidation:**
   - `FixedVec.as_view()`, `SparseSet.dense_values()`, `SparseSet.dense_ids()`, and `DenseStore.dense_view()` return `memory.View[T]` valid only until the next mutating call (`push`/`insert`/`replace`/`remove`/`swap_remove`/`clear`) or `destroy()`.
   - `SortedView[T]` borrows the caller-supplied `[]T` slice for its lifetime and verifies sortedness at construction; mutating or freeing the backing slice invalidates `SortedView[T]`.
   - `BTreeRangeIter[K, V]` is a **single-owner heap cursor** owning its internal traversal stack (`destroy()` mandatory under `-gc none`). The owning `BTree[K, V]` must outlive `BTreeRangeIter[K, V]` (calling `next()` after `BTree.destroy()` is undefined). Before dereferencing any cached node, `next()` compares the tree's live version counter against the snapshot version captured at creation and fails closed with `err_iterator_invalidated` (`20507`) if the tree was mutated.
   - `RankIndex` and `SelectIndex` own immutable copies of their word/prefix tables, so mutating or destroying the source `BitSet` cannot invalidate them.

### C. Generational Handles (`collections.slots`) & ABA Protection
1. Each `SlotMap[T]`, `DenseStore[T]`, and `text.Interner` acquires a process-unique non-zero `store_id` via a checked `sync.stdatomic` counter (failing closed before `u64` wraparound, never reusing freed heap addresses).
2. Zero-value `Handle{}` (`store_id == 0`, `generation == 0`) is always invalid (`is_valid() == false`).
3. **Explicit `WrapPolicy` & ABA boundary:**
   - `.retire_slot`: once a slot's generation reaches `max_generation`, removing that entry (or `clear()`) retires the slot permanently (`retired_count()` increments) so ABA reuse is mathematically impossible (`len() + free_count() + retired_count() == cap()`).
   - `.wrap_nonzero`: once a slot's generation reaches `max_generation`, removing that entry (or `clear()`) wraps generation back to `1` (never `0`). **Permanent stale rejection does not hold across a full wrap cycle under `.wrap_nonzero`:** after `max_generation` remove+insert cycles on a slot (or 1 cycle when `max_generation == 1`), the handle repeats by design. Callers select `.wrap_nonzero` explicitly when bounded slot reuse outweighs finite-period ABA immunity.
   - `.unset`: fails closed with `err_invalid_config`.

### D. Concurrent Queues (`collections.queue`), Cache Synchronization, and Context Cancellation
1. `Queue[T]`, `SpscQueue[T]`, `MpscQueue[T]`, and `Cache[K, V]` allocate a ref-counted heap state (`ref_count >= 1`). Call `clone_handle()` (while the source handle remains live) before cross-thread handoff; each thread calls `destroy()` on its own handle in any order. For `Cache[K, V]`, the borrowed `base.context.MonotonicClockRef` backing must outlive all live `Cache` handles.
2. `close()` on concurrent queues is monotonic and idempotent:
   - `Queue[T]` guards state under `&sync.Mutex` and wakes all blocked push/pop waiters immediately.
   - `SpscQueue[T]` and `MpscQueue[T]` encode `closed_bit = u64(1) << 63` atomically in `enqueue_pos` (`tail`), establishing a linearizable `close_frontier = prev & ~closed_bit`. No `try_push` started after `close()` returns can succeed (`err_closed`); every push admitted before `close()` (`ticket < close_frontier`) remains drainable; non-waiting `try_pop()` returns `(T{}, false)` on an in-flight publication hole (`dequeue_pos < close_frontier`) and returns `err_closed` strictly when `closed_bit` is set AND `dequeue_pos == close_frontier`.
   - `MpscQueue[T]` uses 2-phase slot sequences (`2*pos` free, `2*pos + 1` published, release to `2*(pos + cap)`) so all capacities `>= 1` (including `capacity == 1`) are collision-free.
3. `Queue[T].push(mut ctx bctx.Context, value T)` and `pop(mut ctx bctx.Context)` take `mut ctx` as required by `base.context.Context.on_cancel`:
   - Reject uninitialized `ctx` (`err_invalid_context = 20209`) and exhausted callback tables (`err_context_callbacks_full = 20210`).
   - Register and unregister `ctx.on_cancel` **outside** the queue mutex; keep per-waiter semaphore state alive until `reg.close()` completes; re-check queue readiness under mutex before sleeping.
   - Use bounded `timed_wait` derived from `ctx.remaining()` with zero hidden background threads.

### E. Structural Sharing & Transients (`collections.persistent`)
1. Every HAMT (up to 13 levels for 64-bit hashes consumed 5 bits per level, plus collision leaf) and 32-way vector-trie node holds an intrusive atomic `ref_count u64` managed via `sync.stdatomic` with acquire-release final teardown.
2. Functional updates (`with`, `without`, `append`, `with_at`, `pop`) copy only the modified root-to-leaf path, retain shared sibling subtrees by incrementing `ref_count`, and leave the prior version bit-for-bit untouched.
3. `clone_handle()`, reads, and functional updates require the source handle to remain live for the duration of the call; concurrent `destroy()` is safe on distinct owned handles in any order.
4. `TransientMap[K, V]` and `TransientVector[T]` are single-threaded and non-copyable by contract. Each acquires a checked non-reusing atomic `edit_id u64` and mutates a node in place **only** when BOTH `node.edit_id == t.edit_id` AND atomic `node.ref_count == 1` along the edited path. Calling `freeze()!` transfers root ownership into a new persistent snapshot, clears `t`'s ownership token, and permanently transitions `t` to frozen so any subsequent mutation or second `freeze()` fails closed with `err_frozen` (`20906`).

---

## 3. Error Atomicity Matrix

| Module | Operations | State on Error |
|---|---|---|
| `collections` | `FixedVec.push`/`set`/`swap_remove`, `SmallVec.push`/`set`, `Deque.push_front`/`push_back`/`set`/`reserve`, `FlatMap.insert`/`set`/`replace` | Length, capacity, and all existing elements remain unchanged |
| `collections.slots` | `SlotMap.insert`/`set`/`remove`, `SparseSet.insert`/`set`/`remove`, `DenseStore.insert`/`set`/`remove`/`swap_remove_at` | Occupancy, free list, dense/sparse mappings, and generations remain unchanged |
| `collections.queue` | `Ring.push`, `Queue.try_push`/`push`/`try_pop`/`pop`, `SpscQueue.*`, `MpscQueue.*` | Head/tail cursors, closed flag, and queued items remain unchanged |
| `collections.bitset` | `BitSet.set`/`clear_bit`/`toggle`/`intersection*`/`union*`/`difference*`, `Bitmap.add`/`remove`, `RankIndex.rank` | Bit words, container counts, and canonical representation remain unchanged |
| `collections.hash` | `HashMap.insert`/`set`/`replace`, `HashSet.insert`, `RobinHoodMap.insert`/`set`/`replace` | Entries, tombstones, probe lengths, and capacity remain unchanged |
| `collections.tree` | `BTree.insert`/`set`, `RadixTree.insert`/`set`, `Art.insert`/`set`/`prefix_scan_into`, `IntervalTree.insert`/`remove`/`overlap*`, `Heap.push`/`replace_top` | Tree structure, augmented `max_end`, version counter, node count, caller scan buffers, and entries remain unchanged |
| `collections.cache` | `LruCache.set`, `Cache.set`/`expire` | Entries, recency list, weight total, clock high-water mark, and stats remain unchanged |
| `collections.text` | `Rope.insert`/`delete_range`, `Interner.intern`, `GapBuffer.move_cursor`/`insert`/`delete_*` | UTF-8 content, cursor, symbol table, and byte/rune counts remain unchanged |
| `collections.probability` | `Bloom.merge`, `CountMin.add`/`merge`, `Hll.merge`, `CuckooFilter.try_insert` | Bitset/counters/registers/buckets remain unchanged (note: `CuckooFilter.try_insert` rolls back any partial relocation path on failure!) |
| `collections.persistent` | `PersistentMap.with`/`without`, `PersistentVector.append`/`with_at`/`pop`, `Transient*.freeze` | Prior persistent versions are always immutable; failed transient operations leave transient state unchanged |
| `collections.spatial` | `morton2`/`morton3`, `SpatialGrid.insert`, `QuadTree.insert`, `Bvh.build`/`intersect_into` | Grid cells, quadtree splits, and BVH nodes remain unchanged on NaN/Inf/OOB/capacity error |
| `collections.search` | `new_sorted_view`, `new_eytzinger`, `new_implicit_btree`, `new_prefix_index`, `PrefixIndex.prefix` | No partial allocations leaked; unsorted/invalid UTF-8/unset collation rejected before returning |

---

## 4. V 0.5.3 `-gc none` & `vlint` v2 Engineering Invariants

1. **No fixed-size array fields in generic structs with `mut` methods:** Empirically verified on V 0.5.3 (`c53fad0`): a struct field `buf [N]T` inside a generic container triggers `memdup` heap promotion on stack locals under `-gc none`. `SmallVec[T]` uses 8 explicit inline scalar slots (`e0..e7 T`) for zero-heap inline storage, and `spatial.Ray3` uses scalar `ox, oy, oz, dx, dy, dz f64` fields — verified 0 leaks under LSan.
2. **No `&Container` captured inside returned iterators:** Iterators capture internal raw pointers/metadata rather than `&Container`, preventing `memdup` promotion of stack-allocated containers.
3. **Isolated narrow-scalar Result unwraps (`call_provenance_borrow`):** In V 0.5.3, unwrapping narrow-scalar Results (`!u8`, `!u16`, `!i32`, `!bool`) in the same function body that owns stack-allocated resource structs can trigger `memdup` promotion; isolate narrow-scalar checks into `mut &T` / `&T` helpers where needed.
4. **Static-literal errors only:** Every error returned by `radoxv/collections` uses `base.errors.new_literal(err_code, category, 'static literal')` and callers under `-gc none` release caught errors with `errors.destroy_error(err)` (`mem-or-err-leak`).
5. **`vlint` policy:** `vlint.toml` configures all 96 rules from the v2 `gc-none-v053` template in `vlint` 0.5.4, with `gc_none = true` and `v_version = "0.5.3"`. `make lint` requires zero errors and zero warnings.
