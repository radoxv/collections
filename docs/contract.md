# Behaviour Contracts and DRIFT Assurance

DRIFT schema `0.3` is the sole authoritative source for approved behavioural
contracts (pinned CLI in `tools/drift/cli-version`, pinned source revision in `tools/drift/revision`).
`README.md` and `docs/modules/*.md` explain the API; they never override
approved contracts.

## Contract Plan (12 Modules / 140 Cases)

All 12 contracts (140 total cases) use the typed `collections-api@1` profile
(`.drift/profiles/collections-api@1.toml`), where:
- Every case has explicit `when.*` inputs and its exact step-by-step scenario
  documented in the registry below (DRIFT 0.3 canonical TOML forbids inline `#`
  comments: `DR-E004`);
- `then.ok`, `then.int_output`, `then.int_secondary`, `then.int_tertiary`,
  `then.bool_output`, `then.bool_secondary`, `then.text_output`, `then.items`
  record concrete expected observations;
- `then.error_code` records the stable local decimal error code as text (`""`
  on success) and `then.category` records the canonical `base.errors.Code` name
  — never fragile diagnostic prose.

| Contract file | Module | Code binding | Cases |
|---|---|---|---:|
| `.drift/contracts/collections-core.toml` | `collections` | `collections.v`, `collections_test.v`, `collections_laws_test.v` | 12 |
| `.drift/contracts/collections-slots.toml` | `collections.slots` | `slots/**` | 10 |
| `.drift/contracts/collections-queue.toml` | `collections.queue` | `queue/**` | 10 |
| `.drift/contracts/collections-bitset.toml` | `collections.bitset` | `bitset/**` | 10 |
| `.drift/contracts/collections-hash.toml` | `collections.hash` | `hash/**` | 10 |
| `.drift/contracts/collections-tree.toml` | `collections.tree` | `tree/**` | 17 |
| `.drift/contracts/collections-cache.toml` | `collections.cache` | `cache/**` | 14 |
| `.drift/contracts/collections-text.toml` | `collections.text` | `text/**` | 10 |
| `.drift/contracts/collections-probability.toml` | `collections.probability` | `probability/**` | 13 |
| `.drift/contracts/collections-persistent.toml` | `collections.persistent` | `persistent/**` | 10 |
| `.drift/contracts/collections-spatial.toml` | `collections.spatial` | `spatial/**` | 10 |
| `.drift/contracts/collections-search.toml` | `collections.search` | `search/**` | 14 |

## Case Scenario Registry (140 Cases)


### `collections-bitset`

- **`bitset-bounds-and-trailing-mask`:** BitSet(universe=10); set [0, 3, 9], set(10) fails 20303 atomically leaving count=3 and members [0, 3, 9].
- **`bitset-universe-mismatch-rejected`:** BitSet(16).intersection(BitSet(32)) fails closed with err_universe_mismatch (20304).
- **`bitset-zero-value-rejected`:** zero-value BitSet{}.set(0) fails closed with err_uninitialized (20302).
- **`bitset-set-algebra-exact-members`:** BitSet(universe=70); A={1, 5, 64, 69}, B={5, 64, 68}; intersection=[5, 64], |A|B|=5, |A\B|=2.
- **`bitmap-roaring-canonical-promotion-and-demotion`:** Bitmap(max_containers=16); insert 0..4096 (4097 elems -> promotes to bitmap container, canonical=true), remove 4096 (4096 elems -> demotes to array container, canonical=true).
- **`bitmap-max-containers-rejected`:** Bitmap(max_containers=1); add 1 (container 0 ok), add 70000 (container 1) fails err_limit_exceeded (20305) leaving cardinality=1.
- **`bitmap-set-operations-multi-container`:** Bitmap A={1, 70000, 140000}, B={70000, 140000, 210000}; intersection=[70000, 140000], |A|B|=4, |A\B|=1.
- **`rank-index-half-open-and-oob`:** RankIndex built from BitSet(16) with bits [1, 4, 15]; rank(15)=2, rank(16)=3, rank(17) fails 20303.
- **`select-index-kth-and-none`:** SelectIndex built from BitSet(130) with bits [2, 65, 129]; select(1)==65, select(3)==none (bool_output=false), all selected indices match [2, 65, 129].
- **`rank-select-survives-source-destroy`:** build RankIndex and SelectIndex from BitSet(128) with [0, 7, 63, 64, 127], DESTROY source BitSet, then verify rank(select(k))==k for all k=0..4 (owned independence).

### `collections-cache`

- **`lru-recency-promotion-and-weight-eviction`:** LruCache(max_entries=3, max_weight=6); insert (1, w=2), (2, w=2), (3, w=2); get(1) promotes 1; insert (4, w=4) evicts LRU 2 and 3 leaving {1, 4} (len=2, weight=6, has(2)=false, has(1)=true).
- **`lru-peek-preserves-recency`:** LruCache(max_entries=2, max_weight=4); set(1, 10, w=2), set(2, 20, w=2); peek(1)->10 without promoting; set(3, 30, w=2) evicts 1 (has(1)=false, has(2)=true).
- **`lru-oversized-weight-rejected-atomically`:** LruCache(max_entries=4, max_weight=10) with (1, w=4); set(2, w=11) fails 20603 atomically leaving len=1, weight=4.
- **`tiny-lfu-frequency-admission-and-halving`:** TinyLfuPolicy(width=16, reset=20); record_access(hot) 5x, record_access(cold) 1x -> admit(hot, cold)==true (bool_output), admit(cold, hot)==false (bool_secondary).
- **`cache-tiny-lfu-rejects-cold-candidate`:** Cache(max_entries=1, max_weight=4, admission=.tiny_lfu); insert hot key (1), get(1) 5x to build frequency, then set cold key (2) -> rejected by TinyLFU (returns false -> bool_output=false, stats.rejected_by_policy=1, hot key 1 retained).
- **`cache-unset-admission-and-zero-value-rejected`:** CacheConfig with admission=.unset fails closed with err_invalid_config (20601); zero-value Cache.set fails 20602 (bool_output=true).
- **`cache-monotonic-ttl-lazy-and-sweep-expiry`:** Cache with manual clock at t=1000; set(1, ttl=500 -> expires at 1500); get at t=1499 hits (bool_output=true); advance clock to t=1500 -> get lazily expires (bool_secondary=false, expirations=1, len=0).
- **`cache-backwards-clock-expire-rejected`:** Cache observes t=2000 via get/set, then explicit expire(1999) fails 20605 atomically leaving entry intact (len=1).
- **`cache-unset-expiry-mode-rejected`:** Cache.set with zero-value ExpirySpec{} (.unset) fails closed with err_invalid_expiry (20604) leaving len=0.
- **`cache-stats-accounting-conservation`:** Cache(max_entries=2, max_weight=4, .always_admit); 3 inserts (1 eviction), 2 hits, 1 miss -> verify exact CacheStats conservation (hits=2, misses=1, evictions=1, current_entries=2).
- **`s3fifo-scan-resistance-and-ghost-promotion`:** Cache(max_entries=4, small_max_entries=1, ghost_max_entries=4, .s3fifo); hit key 1, flood 12 one-hit-wonder scan keys 100..111 -> key 1 survives in Main (`bool_output=true`); verify evicted key 108 is absent (`peek(108)==none`), re-insert 108 as a fresh insert (`inserts+1, updates unchanged`) promoting via Ghost into Main, flood 4 cold keys 200..203 -> non-ghost 200 evicted while 108 survives (`bool_secondary=true`), len=4 and stats conserved (`int_secondary=1`).
- **`s3fifo-invalid-config-rejected`:** CacheConfig with `admission=.s3fifo` and `small_max_entries=0` fails closed with `err_invalid_config` (20601); invalid `small_max_entries > max_entries`, `small_max_weight=0`, `small_max_weight > max_weight`, and `ghost_max_entries=0` all fail with 20601 (`bool_output=true`).
- **`s3fifo-weighted-eviction-and-ttl-expiry`:** Cache(max_entries=4, max_weight=10, small_max_entries=1, small_max_weight=4, .s3fifo); insert heavy key 1 (w=6 -> Main), key 2 (w=2), key 3 (w=2, TTL=500), then key 4 (w=4, TTL=500) -> triggers weighted eviction of Small victims 2 and 3 (`evictions=2`), advance monotonic clock to 1500 and sweep `expire(1500)` -> expires key 4 (`expirations=1`) leaving heavy key 1 (`weight=6`, `len=1`, stats conserved).
- **`s3fifo-peek-preserves-freq-and-stats-conservation`:** Cache(max_entries=3, max_weight=6, small_max_entries=1, .s3fifo); insert keys 1, 2, 3 (w=2); `peek(1)->10` leaves stats and `freq(1)=0` unchanged while `get(2)` bumps `freq(2)=1`; inserting 4 and 5 evicts peeked-only key 1 (`bool_output=false`) while promoting key 2 to Main (`bool_secondary=true`) with stats conserved (`int_secondary=1`).

### `collections-core`

- **`fixed-vec-push-full-error-atomic`:** create FixedVec(cap=int_limit), push samples[0..2] (succeed), push samples[3] (fails 20003); verify len and items unchanged.
- **`fixed-vec-try-push-and-swap-remove`:** push samples into FixedVec(cap=int_limit), try_push(int_extra) returns false (bool_output), swap_remove(int_arg) returns 5 and yields [25, 15].
- **`fixed-vec-zero-value-rejected`:** zero-value FixedVec[int]{}.push(1) fails closed with err_uninitialized (20002).
- **`small-vec-inline-to-spill-and-clear`:** SmallVec(inline_cap=4, max_cap=8); push first 4 (is_spilled=false -> bool_output), push 2 more (is_spilled=true -> bool_secondary), clear() retains spilled=true.
- **`small-vec-max-cap-rejected`:** SmallVec(inline_cap=2, max_cap=4) push 5 samples; 5th fails 20003 atomically leaving [1, 2, 3, 4].
- **`small-vec-copy-into-buffer-too-small-atomic`:** SmallVec with [1, 2, 3]; copy_into(dst of len=2 filled with [88, 99]) fails 20009 atomically leaving dst=[88, 99].
- **`deque-wrap-around-growth-and-order`:** Deque(initial_cap=3, max_cap=5); push_back samples[0..2]=[10,20,30], pop_front()->10 (int_output), push_back(samples[3]=40) (wrap), push_front(int_extra=5) (grows wrapped buffer); verify order [5,20,30,40].
- **`deque-invalid-config-rejected`:** DequeConfig{ initial_cap: 8, max_cap: 4 } fails closed with err_invalid_config (20001).
- **`flat-map-sorted-and-duplicate-rejected`:** FlatMap(cap=8); insert keys [30, 10, 20] (values = k*10), insert duplicate key 10 fails 20005 leaving sorted keys [10, 20, 30].
- **`flat-map-replace-and-remove`:** FlatMap seeded with keys samples=[10, 20, 30] (values=[100, 200, 300]); replace(key=20, new_val=250) returns old 200 (int_output), remove(20) returns 250 (int_secondary), remaining sorted keys=[10, 30].
- **`radix-sort-stability-odd-parity-and-constant-skip`:** radix_sort_entries_u32_into on small batch [30,10,20,10,30] preserves key order and ascending original indices (bool_output=true); radix_sort_entries_u64_into on n=128 (> cutoff) with 1 active byte pass (odd ping-pong parity) copies back into data stably (bool_secondary=true, int_output=128).
- **`radix-sort-buffer-too-small-atomic`:** radix_sort_u32_into on [30,10,20] with scratch len=2 ([88,99]) fails err_buffer_too_small (20009) leaving both data and scratch intact ([30,10,20,88,99]); aliased data/scratch fails err_invalid_config (20001, bool_output=true).

### `collections-hash`

- **`hash-builder-siphash24-reference-vector`:** SipHash-2-4 official reference vector (k0=0x0706050403020100, k1=0x0f0e0d0c0b0a0908, msg=0x00..0x0e 15 bytes) must equal 0xa129ca6149be45e5; distinct seed produces distinct digest.
- **`hash-map-insert-duplicate-rejected`:** HashMap(initial_cap=8, max_cap=16, load=3/4); insert(42, 100) ok, duplicate insert(42, 200) fails 20404 leaving val=100, len=1.
- **`hash-map-set-upsert-and-replace-missing`:** HashMap(cap=16); set(10, 100), set(10, 200) upserts to 200 (int_output), replace(99, 1) fails 20405 leaving len=1.
- **`hash-map-tombstone-reuse-and-max-cap`:** HashMap(initial_cap=4, max_cap=4, load=3/4 -> max 3 live entries); insert 1,2,3, remove 2, insert 4 (reuses tombstone), insert 5 fails 20403 leaving len=3.
- **`hash-map-non-power-of-two-and-bad-load-rejected`:** HashMapConfig with non-power-of-two cap=6 or load=4/4 fails closed with err_invalid_config (20401).
- **`hash-map-zero-value-rejected`:** zero-value HashMap[u64, int]{}.insert(1, 1) fails closed with err_uninitialized (20402).
- **`hash-set-insert-contains-remove`:** HashSet(cap=16, load=3/4); insert [5, 10, 15] (true), duplicate insert(10) returns false (bool_output), remove(10) returns true (bool_secondary), len=2.
- **`robin-hood-constant-hash-backward-shift-delete`:** RobinHoodMap(cap=16, load=3/4) with adversarial CONSTANT hash function; insert [1, 2, 3, 4, 5], remove 2 -> backward shift preserves lookups for [1, 3, 4, 5] and 2 absent.
- **`robin-hood-full-rejected-atomically`:** RobinHoodMap(initial_cap=4, max_cap=4, load=3/4 -> max 3 entries); 4th insert fails 20403 atomically leaving len=3.
- **`hash-map-rehash-preserves-all-entries`:** HashMap(initial_cap=4, max_cap=16, load=3/4); insert 10 keys forcing two rehashes; verify all 10 keys preserved and cap==16.

### `collections-persistent`

- **`persistent-map-with-preserves-prior-snapshot`:** PersistentMap v2 has [1, 2]; v3 = v2.with(3, 30); v2 stays len=2 without key 3 (bool_output=false), v3 has len=3 with key 3 (bool_secondary=true).
- **`persistent-map-without-preserves-prior-snapshot`:** PersistentMap v1 has [10, 20, 30]; v2 = v1.without(20); v1 keeps 20 (len=3, bool_output=true), v2 drops 20 (len=2, bool_secondary=false).
- **`persistent-map-reverse-order-destroy-safety`:** PersistentMap parent v1 -> child v2; destroy parent v1 FIRST, verify child v2 still reads all shared and new keys cleanly (bool_output=true, len=4), then destroy v2 (0 leaks).
- **`persistent-vector-append-with-at-pop-immutability`:** PersistentVector v1=[10, 20, 30]; v2=v1.with_at(1, 99); v3=v2.pop(); v1[1]==20 (int_output), v2[1]==99 (int_secondary), v3.len()==2 (int_tertiary), v2 items=[10, 99, 30].
- **`persistent-vector-oob-and-zero-value-rejected`:** PersistentVector of len=2; with_at(5, 1) fails 20904; zero-value PersistentVector.append fails 20902 (bool_output=true).
- **`persistent-vector-pop-empty-rejected`:** PersistentVector empty; pop() fails closed with err_empty (20905).
- **`persistent-set-with-and-without-immutability`:** PersistentSet v1={7, 8, 9}; v2=v1.without(8); v1 retains 8 (len=3, bool_output=true), v2 drops 8 (len=2, bool_secondary=false).
- **`transient-vector-freeze-and-post-freeze-rejected`:** TransientVector appends [1, 2, 3, 4], freeze() -> PersistentVector [1, 2, 3, 4]; subsequent transient append fails err_frozen (20906).
- **`transient-map-freeze-and-post-freeze-rejected`:** TransientMap sets [11, 22, 33], freeze() -> PersistentMap (len=3, all keys present); subsequent transient freeze() or set() fails err_frozen (20906).
- **`persistent-map-max-entries-rejected`:** PersistentMap(max_entries=2); 3rd distinct key fails err_limit_exceeded (20903) leaving prior snapshot len=2.

### `collections-probability`

- **`bloom-no-false-negatives-and-compatible-merge`:** two Bloom(bits=256, hashes=4, same seed); A adds [1,2,3], B adds [4,5,6]; A.merge(B); all 6 keys report maybe_contains==true (0 false negatives).
- **`bloom-incompatible-seed-and-zero-value-rejected`:** Bloom.merge with differing HashSeed fails 20803; zero-value Bloom.add fails 20802 (bool_output=true).
- **`count-min-never-underestimates-and-merges`:** CountMin(width=64, depth=4); add counts [5, 12, 3] across two sketches and merge; estimate >= true_count for all keys (bool_output=true) and total_count==20.
- **`count-min-u64-saturation-no-wrap`:** CountMin saturating add(max_u64 - 1) then add(2) saturates both row counter and total_count cleanly to max_u64 without wraparound (bool_output=true, bool_secondary=true).
- **`count-min-incompatible-width-merge-rejected`:** CountMin.merge with width=32 vs width=64 fails closed with err_incompatible_params (20803).
- **`hll-invalid-precision-rejected`:** HllConfig{ precision: 3 } fails closed with err_invalid_config (20801).
- **`hll-empty-zero-disjoint-merge-and-envelope`:** Hll(precision=10); empty estimate()==0.0 (bool_output=true); add 250 keys to A and 250 disjoint keys to B; A.merge(B) matches direct union Hll(500 keys) register-for-register and stays within theoretical envelope (bool_secondary=true).
- **`hll-incompatible-precision-merge-rejected`:** Hll.merge with precision=8 vs precision=10 fails closed with err_incompatible_params (20803).
- **`cuckoo-insert-contains-and-remove`:** CuckooFilter(buckets=16, size=4, fp=16, kicks=32); insert [10, 20, 30], remove 20 (returns true -> bool_secondary), maybe_contains(20)==false (bool_output), len==2.
- **`cuckoo-saturation-reverse-log-rollback`:** CuckooFilter(buckets=2, size=2, fp=8, kicks=8 -> cap=4); fill all 4 slots, snapshot raw bucket fingerprints, call try_insert on saturated filter -> returns false (bool_output=false) with bit-for-bit identical pre/post bucket image (bool_secondary=true) and len==4.
- **`binary-fuse-zero-fn-and-deduplicate`:** BinaryFuse8 and BinaryFuse16 built over [50, 10, 50, 20, 10, 30] with DuplicatePolicy.deduplicate; both encode 4 unique keys (int_output=4) with 0 false negatives across every input key (bool_output=true, bool_secondary=true).
- **`binary-fuse-duplicate-rejected`:** BinaryFuse8 built over [50, 10, 50, 20] with DuplicatePolicy.reject fails closed with err_duplicate_key (20806, conflict).
- **`binary-fuse-retry-exhaustion-and-recovery`:** deterministic peeling-cycle seed (n=12, k0=5) with max_build_retries=1 fails closed with err_build_failed (20805, limit_exceeded); same keys and seed with max_build_retries=16 succeed with 0 false negatives (bool_output=true, int_output=12).

### `collections-queue`

- **`ring-non-power-of-two-fifo-and-wrap`:** Ring(cap=3); push 1,2,3, pop()->1, pop()->2, push 4,5 (wrap); verify remaining FIFO items [3, 4, 5].
- **`ring-push-full-error-atomic`:** Ring(cap=3); push 10,20,30 then push 40 fails 20203 atomically leaving len=3 and items [10,20,30].
- **`ring-zero-capacity-and-zero-value-rejected`:** new_ring(capacity=0) fails closed with err_invalid_config (20201); zero-value Ring.push fails 20202 (bool_output=true).
- **`queue-try-push-full-and-try-pop-empty-non-error`:** Queue(cap=2); try_push 11,22 (true), try_push 33 returns false (bool_output); drain 11,22; try_pop on open empty returns false (bool_secondary).
- **`queue-close-rejects-push-and-drains-fifo`:** Queue(cap=4); push [7, 8, 9], close(), try_push(99) fails 20204, then drain all 3 items [7, 8, 9] in FIFO order, then next try_pop fails 20204 (bool_output=true).
- **`queue-blocking-push-and-pop-succeed`:** Queue(cap=2); blocking push(mut ctx, 42) and pop(mut ctx) with live background context succeed returning 42.
- **`queue-pop-canceled-context-rejected`:** Queue(cap=2) empty; pop(mut ctx) on canceled context fails with err_canceled (20205).
- **`queue-push-deadline-exceeded-rejected`:** Queue(cap=1) full with 55; push(mut ctx, 66) with expired monotonic deadline fails with err_deadline_exceeded (20206) leaving len=1.
- **`queue-uninitialized-context-rejected`:** Queue(cap=2); push with zero-value Context{} fails closed with err_invalid_context (20209).
- **`spsc-and-mpsc-cap1-wrap-close-drain`:** SpscQueue(cap=3) and MpscQueue(cap=1); verify wrap, multi-cycle cap-1 2-phase sequence safety, close() rejects push, FIFO drain yields samples, post-drain try_pop fails 20204.

### `collections-search`

- **`sorted-view-unsorted-input-rejected`:** new_sorted_view([10, 30, 20, 40]) fails closed with err_not_sorted (21103).
- **`sorted-view-bounds-and-equal-range`:** SortedView([10, 20, 20, 20, 30, 50]); key=20 -> lower_bound=1, upper_bound=4, find=1.
- **`sorted-view-zero-value-rejected`:** zero-value SortedView[int]{}.at(0) fails closed with err_uninitialized (21102) and lower_bound returns 0 safely (bool_output=true).
- **`eytzinger-duplicate-first-index-parity`:** Eytzinger([1, 2, 2, 2, 2, 3]); duplicate key=2 must return SMALLEST original index find=1 and lower_bound=1; missing key=4 -> find=none (bool_output=false), lower_bound=6.
- **`implicit-btree-invalid-block-len-rejected`:** new_implicit_btree with block_len=1 fails closed with err_invalid_config (21101).
- **`implicit-btree-duplicate-first-index-parity`:** ImplicitBTree([1, 2, 2, 2, 2, 3], block_len=2); duplicate key=2 must return SMALLEST original index find=1 and lower_bound=1; missing key=0 -> find=none (bool_output=false), lower_bound=0.
- **`prefix-index-unset-collation-rejected`:** new_prefix_index with Collation.unset fails closed with err_invalid_config (21101).
- **`prefix-index-byte-lex-range`:** PrefixIndex(["APP", "app", "apple", "boat"]) under .byte_lex; prefix("app") returns exact range [1, 3) (int_output=1, int_secondary=3).
- **`prefix-index-ascii-ci-range`:** PrefixIndex(["APP", "app", "apple", "boat"]) under .ascii_ci; prefix("app") returns exact range [0, 3) (int_output=0, int_secondary=3).
- **`prefix-index-invalid-utf8-rejected`:** new_prefix_index containing invalid UTF-8 bytes [0xFF, 0x80] fails closed with err_invalid_utf8 (21105).
- **`sorted-view-galloping-intersect-parity`:** SortedView([1, 10, 10, 500]) intersected into pre-sized dst against 512-element skewed view (ratio 128) via adaptive galloping returns 3 matching elements [10, 10, 500] (int_output=3, int_secondary=10, int_tertiary=500).
- **`sorted-view-intersect-buffer-too-small-atomic`:** skewed SortedView.intersect_into with dst len=2 (sentinel 91) fails err_buffer_too_small (21107) leaving all dst elements untouched (bool_output=true).
- **`elias-fano-monotone-duplicates-and-max-u64`:** EliasFano over [0, 0, 10, 20, 20, 20, 500] and [0, max_u64] matches exact at(i) (bool_output=true), next_geq(20) returns smallest index 3 and value 20 (int_output=3, int_secondary=20, int_tertiary=7).
- **`elias-fano-unsorted-and-zero-value-rejected`:** new_elias_fano([10, 5, 20]) fails err_not_sorted (21103); zero-value EliasFano{}.at(0) fails err_uninitialized (21102, bool_output=true).

### `collections-slots`

- **`slot-map-insert-remove-stale-rejected`:** SlotMap(cap=4, max_gen=8, .retire_slot); insert 42 -> h1, remove(h1)->42, insert 99 -> h2 (reuses slot, gen++), get(h1)==none (bool_output=false), replace(h1, 7) fails 20106.
- **`slot-map-cross-store-handle-rejected`:** two SlotMaps A and B; insert 77 into A -> hA; B.contains(hA)==false, B.replace(hA, 1) fails 20105.
- **`slot-map-retire-slot-at-max-gen-1`:** SlotMap(cap=1, max_gen=1, .retire_slot); insert -> remove retires slot immediately (retired=1, free=0); next insert fails 20103.
- **`slot-map-wrap-nonzero-policy-reuses`:** SlotMap(cap=1, max_gen=2, .wrap_nonzero); 2 insert/remove cycles wrap gen back to 1 (non-zero, int_output=1, retired=0, is_valid=true).
- **`slot-map-unset-policy-rejected`:** SlotMapConfig with wrap_policy=.unset fails closed with err_invalid_config (20101).
- **`slot-map-zero-value-rejected`:** zero-value SlotMap[int]{}.insert(1) fails closed with err_uninitialized (20102).
- **`sparse-set-swap-remove-preserves-bijection`:** SparseSet(universe=16, cap=16); insert IDs [3, 11, 7], remove ID 3 -> swap-removes yielding dense_ids [7, 11] with intact inverse bijection (bool_output=true).
- **`sparse-set-out-of-universe-rejected`:** SparseSet(universe=8, cap=8); insert ID 8 fails 20107 leaving len=0.
- **`dense-store-swap-remove-first-remaps`:** DenseStore(cap=4); insert [100, 200, 300] -> h0, h1, h2; swap_remove_at(0) returns (h0, 100); h0 stale (bool_output=false), h2 still resolves to 300 (int_secondary) and h1 to 200 (bool_secondary=true).
- **`dense-store-swap-remove-only-element`:** DenseStore(cap=2); insert single item [55] -> h0; swap_remove_at(0) returns (h0, 55), len=0, h0 not reinstalled (bool_output=false), free+retired+len==cap (bool_secondary=true).

### `collections-spatial`

- **`morton2-and-morton3-bit-order-and-32bit-max`:** verify normative bit-order morton2(3, 5)==39 (int_output), morton3(3, 0, 1)==13 (int_secondary), morton2_bounded(max_u32, max_u32, 32)==max_u64 (bool_output=true), and exact unmorton2/3 round-trip (bool_secondary=true).
- **`morton3-axis-bit-limit-rejected`:** morton3(2097152, 0, 0) exceeds 21-bit axis limit -> fails err_out_of_bounds (21004).
- **`spatial-nan-bounds-and-zero-value-rejected`:** new_bounds2 with NaN fails err_invalid_coords (21003); zero-value SpatialGrid.insert fails 21002 (bool_output=true).
- **`spatial-inverted-bounds-rejected`:** new_bounds2 with inverted min_x > max_x fails err_invalid_coords (21003).
- **`spatial-grid-multicell-dedup-by-insertion-id`:** SpatialGrid(world=[0,10]x[0,10], 4x4); insert two distinct multi-cell items with IDENTICAL payload 7 spanning [1,6]x[1,6] plus disjoint item 9 at [8,9]x[8,9]; query [2,4]x[2,4] returns both items [7, 7] (deduped by insertion ID, count=2).
- **`spatial-grid-outside-world-rejected`:** SpatialGrid(world=[0,10]x[0,10]); insert item completely outside at [20,25]x[20,25] fails 21004 leaving len=0.
- **`spatial-query-into-buffer-too-small-atomic`:** SpatialGrid with 2 hits; query_into(out of len=1 with sentinel 99) fails 21007 atomically leaving out=[99].
- **`quad-tree-bounded-depth-and-exact-recall`:** QuadTree(world=[0,100]x[0,100], max_depth=4, bucket_cap=2); insert 6 items (4 coincident in [10,20]x[10,20], 2 in [80,90]x[80,90]); query [5,25]x[5,25] returns all 4 (bounded depth, no infinite split).
- **`bvh-parallel-neg-zero-ray-hit-distance-and-miss`:** Bvh with unit box #1 at [0,1]^3 and box #3 at [0,1]x[0,1]x[3,4]; ray origin (0, 0.5, -1) dir (-0.0, 0, 1) t=[0, 10] hits [1, 3] in deterministic ascending t_near (1.0, 4.0 -> int_output=1, int_secondary=4); shifted ray at x=2 misses (int_tertiary=0).
- **`bvh-zero-direction-ray-rejected`:** new_ray3 with zero direction (0, 0, 0) fails closed with err_invalid_coords (21003).

### `collections-text`

- **`rope-insert-and-snapshot-isolation`:** Rope("hello world"), take snapshot (byte_len=11), insert("V ") at byte 6 -> original="hello V world" (byte_len=13) while snapshot stays "hello world" (byte_len=11).
- **`rope-mid-codepoint-offset-rejected`:** Rope("a€b") (5 bytes; '€' occupies bytes [1..4)); insert("x") at byte 2 fails 20704 atomically leaving byte_len=5.
- **`rope-invalid-utf8-and-zero-value-rejected`:** new_rope with invalid UTF-8 bytes [0xFF, 0xFE, 'A'] fails 20703; zero-value Rope.insert fails 20702 (bool_output=true).
- **`rope-max-bytes-rejected-atomically`:** Rope(max_bytes=10, "hello"); insert("123456") exceeds ceiling -> fails 20706 atomically leaving byte_len=5.
- **`rope-slice-into-buffer-too-small-atomic`:** Rope("hello"); slice_into(0, 5, out of len=3 filled with [7,7,7]) fails 20709 atomically leaving out=[7,7,7].
- **`text-index-multibyte-line-at-and-line-bounds`:** TextIndex("hi\na€b\nend"); line_at(7) -> line=1, col_bytes=4, col_runes=2; line_bounds(1) -> [3, 8) (bool_output=true), EOF line_at(12) valid (bool_secondary=true).
- **`interner-dedup-and-cross-store-rejected`:** two Interners A and B; intern("alpha") twice in A yields identical SymbolId (bool_output=true, len=1); resolving A's SymbolId in B fails 20708.
- **`interner-byte-ceiling-rejected-atomically`:** Interner(max_symbols=8, max_bytes=8); intern("alpha") (5 bytes ok), intern("beta") (5+4=9 > 8) fails 20706 atomically leaving len=1, used_bytes=5.
- **`gap-buffer-cursor-utf8-roundtrip`:** GapBuffer; insert("a€c"), move_cursor(1), insert("b") -> "ab€c" (byte_len=6, cursor=2).
- **`gap-buffer-delete-mid-codepoint-rejected`:** GapBuffer("a€c") with cursor at 4 (right after '€'); delete_before(1) lands inside '€' -> fails 20704 atomically leaving byte_len=5 and cursor=4.

### `collections-tree`

- **`btree-split-merge-and-half-open-range`:** BTree(order=2, max_entries=32); insert samples=[50,10,40,20,30,60,70,80], remove 70 (len=7); range_into(20, 60) yields [20, 30, 40, 50].
- **`btree-range-into-buffer-too-small-atomic`:** BTree(order=2) with [10,20,30]; range_into(10, 40, out of len=2) fails 20510 atomically leaving out sentinels intact.
- **`btree-iterator-invalidated-after-mutation`:** BTree(order=2) with [10,20,30]; open range_iter(0, 100), read first entry 10 (int_output), insert(25) mutating tree, next() fails 20507; iter.destroy() safe.
- **`btree-invalid-range-and-zero-value-rejected`:** BTree.range_into(lo=50, hi=20) fails err_invalid_range (20506); zero-value BTree.insert fails 20502 (bool_output=true).
- **`radix-tree-path-split-and-longest-prefix`:** RadixTree seeded with ("/", 10), ("/api/v1", 100), ("/api/v1/users", 200); longest_prefix("/api/v1/users/42") returns matched_len=13, val=200, len=3.
- **`radix-tree-remove-updates-longest-prefix`:** RadixTree seeded with ("/", 10), ("/api/v1", 100), ("/api/v1/users", 200); remove("/api/v1/users"); longest_prefix("/api/v1/users/42") falls back to matched_len=7, val=100, len=2.
- **`interval-tree-invalid-interval-rejected`:** IntervalTree.insert([10, 10)) fails err_invalid_range (20506).
- **`interval-tree-duplicate-endpoints-and-double-remove`:** IntervalTree inserts duplicate endpoints [10, 20)->1, [10, 20)->2, touching [20, 30)->3; query [12, 18) matches 2; remove id1 -> query matches [2]; second remove(id1) fails 20505.
- **`heap-priority-order-replace-and-cap`:** Min-Heap(initial_cap=2, max_cap=4); push [30, 10, 40, 20], 5th push(50) fails 20503; replace_top(int_extra=15) returns old top 10; pop all yields [15, 20, 30, 40].
- **`heap-replace-top-empty-rejected`:** Heap.replace_top(5) on empty heap fails closed with err_empty (20508).
- **`radix-cursor-compressed-edge-and-prune`:** RadixTree with ("/api/v1", 100), ("/api/v1/users", 200), ("/api/v2/items", 300); stepping 1 byte into compressed edge "/api/v" reports mid-edge no-value (bool_output=false) and prefix_count=3 (int_output); pruning child 0 yields child_count=0 (int_tertiary) while sibling child 1 steps "/items" to 300 (int_secondary).
- **`radix-cursor-invalidated-after-mutation`:** RadixCursor stepped to "/api/v1" reads value 100 (int_output); after rt.set("/api/v1", 999), subsequent step_byte fails closed with err_iterator_invalidated (20507, conflict).
- **`art-adaptive-node-growth-and-hysteresis-shrink`:** Art with 60 keys sharing prefix 'K' exercises `Node4->16->48->256` growth jumps at 5/17/49 (`int_output=60`) and deletes 57 keys verifying exact `byte_len()` hysteresis shrink at 37/12/3 (no shrink at 38/13/4 and no growth oscillation on +1 re-insert, `int_secondary=3`), then deletes remaining 3 keys reaching `byte_len()==0` (`int_tertiary=0`, `node_count()==0`, `bool_output=true`).
- **`art-path-compression-empty-binary-and-longest-prefix`:** Art with empty key `""`, binary `"\x00\x01\x00"`, `"/"`, `"/api/v1"`, `"/api/v1/users"`; `longest_prefix("/api/v1/users/42")` returns `(13, 200)`, removing `"/api/v1/users"` falls back to `(7, 100)`, and empty/NUL-bearing keys round-trip intact (`bool_output=true`).
- **`art-prefix-scan-into-lex-order-and-buffer-atomic`:** Art with `"/a/2"->30`, `"/a"->10`, `"/a/1"->20`, `"/b"->99`; `prefix_scan_into("/a")` emits 3 entries in exact byte-lex order `[10, 20, 30]`, while undersized `out` (len 2) and undersized `key_buf` (len 5) both fail atomically with `err_buffer_too_small` (20510) leaving every sentinel entry and byte untouched (`bool_output=true`).
- **`art-duplicate-and-max-nodes-limit-atomic`:** Art(`max_nodes=1`) with `"/a"` and `"/a/1"` rejects duplicate `insert("/a")` with `err_duplicate_key` (20504) and rejects `insert("/b")` requiring a second internal node with `err_full` (20503, `limit_exceeded`), leaving `len=2`, `node_count=1`, and stored values untouched (`bool_output=true`).
- **`art-invalid-config-and-zero-value-rejected`:** `new_art` with `max_nodes=0` fails closed with `err_invalid_config` (20501); zero-value `Art[int]{}.insert` fails closed with `err_uninitialized` (20502, `bool_output=true`).


## Governance Rules

- All 12 contracts in `.drift/contracts/collections-*.toml` and `.drift/config.toml`
  are owner-governed; every changed contract must receive explicit owner
  `drift approve` before release qualification (`make drift-check`,
  `make drift-gate`, and `bash tools/drift/run-drift.sh release` per
  `docs/governance.md`).
- **Owner-only approval:** agents never execute `drift approve` on behalf of
  the owner, never fabricate `tools/drift/cli.sha256`, and never emit fake
  event shards or receipts.
- **No production dependency on DRIFT:** `tools/check_imports.py` fails if any
  production source imports `drift_v`.
- `verified` covers only declared predicates under the pinned bridge protocol;
  `killed` measures contract-mutant sensitivity, not implementation mutation
  score. See `docs/governance.md` and `docs/evidence.md`.
