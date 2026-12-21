# Module `collections.cache` (Layer 3 — P2)

`import collections.cache`

Weight-bounded LRU cache (`LruCache[K, V]`), TinyLFU admission estimator
(`TinyLfuPolicy`), and thread-safe monotonic-clock TTL/eviction cache
(`Cache[K, V]`) with explicit metrics (`CacheStats`). **No unbounded cache.**
Runtime dependencies: `collections.hash`, `memory`, `base.errors`,
`base.context`, `sync`, `sync.stdatomic`.

## Element ownership

`LruCache[K, V]` and `Cache[K, V]` own their backing storage but do not take
ownership of keys or values. Eviction, expiration, overwrite, removal,
`clear()`, and `destroy()` do not run element destructors. Under `-gc none`,
store only plain values (POD) or non-owning views. The caller keeps any
borrowed backing alive and immutable for as long as a live entry or a
caller-held copy can use it, and is responsible for freeing it.

## Error Codes (`20600..20699`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20601` | `.invalid_input` | Non-positive `max_entries`/`max_weight`, `.unset` `AdmissionMode`, invalid `.tiny_lfu` or `.s3fifo` bounds, invalid clock, or nil hash/eq fn |
| `err_uninitialized` | `20602` | `.invalid_input` | Operation called on zero-value or destroyed cache/policy |
| `err_invalid_weight` | `20603` | `.invalid_input` | Entry `weight == 0` or `weight > max_weight` |
| `err_invalid_expiry` | `20604` | `.invalid_input` | `.unset` `ExpiryMode`, `.ttl` with `ttl_ns == 0`, or deadline `u64` overflow |
| `err_clock_regression` | `20605` | `.invalid_input` | `expire(now_ns)` called with `now_ns` earlier than prior observed monotonic timestamp |
| `err_overflow` | `20606` | `.invalid_input` | Internal table sizing overflow (including `ghost_max_entries > max_i32`) |

## Public Types & API

### Policies & Metrics
- `pub enum AdmissionMode { unset; always_admit; tiny_lfu; s3fifo }` — `.unset` fails closed.
- `pub enum ExpiryMode { unset; none_expiry; ttl }` — `.unset` fails closed.
- `pub struct ExpirySpec { pub: mode ExpiryMode; ttl_ns u64 }`
  - Helper constructors: `no_expiry() ExpirySpec`, `ttl_expiry(ttl_ns u64) !ExpirySpec`.
- `pub struct CacheStats { pub: hits u64; misses u64; inserts u64; updates u64; evictions u64; expirations u64; admitted u64; rejected_by_policy u64; current_entries int; current_weight u64 }`

### `LruCache[K, V]`
Single-owner (non-thread-safe), O(1) index-linked LRU cache bounded by both
`max_entries` and `max_weight` (intrusive array nodes — 0 per-entry heap
fragmentation under `-gc none`). Single owner (`destroy()` idempotent).
- `pub struct LruConfig { pub: max_entries int; max_weight u64; seed hash.HashSeed }` (`max_entries >= 1`, `max_weight >= 1`)
- `pub fn new_lru_cache[K, V](cfg LruConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !LruCache[K, V]`
- `pub fn (mut c LruCache[K, V]) get(key K) ?V` — promotes hit to MRU and updates `hits`/`misses`.
- `pub fn (c &LruCache[K, V]) peek(key K) ?V` — inspects value without altering LRU recency or stats.
- `pub fn (mut c LruCache[K, V]) set(key K, value V, weight u64) !` — rejects `weight == 0` or `weight > max_weight` (`err_invalid_weight`, state unchanged); evicts LRU entries until weight and entry budgets fit.
- `pub fn (mut c LruCache[K, V]) remove(key K) ?V`
- `pub fn (c &LruCache[K, V]) stats() CacheStats`, `len() int`, `weight() u64`, `is_empty() bool`
- `pub fn (mut c LruCache[K, V]) clear()`, `pub fn (mut c LruCache[K, V]) destroy()`

### `TinyLfuPolicy`
4-bit saturating Count-Min frequency sketch + doorkeeper filter with explicit
periodic halving (`reset_threshold`). **Heuristic estimator only**, never a
correctness constraint. Single owner (`destroy()` idempotent).
- `pub struct TinyLfuConfig { pub: sketch_width int; reset_threshold u64; seed hash.HashSeed }` (`sketch_width >= 16` power of two, `reset_threshold >= 1`)
- `pub fn new_tiny_lfu_policy(cfg TinyLfuConfig) !TinyLfuPolicy`
- `pub fn (mut p TinyLfuPolicy) record_access(key_hash u64) !` — records access; halves all counters when `sample_count >= reset_threshold`; fails with `err_uninitialized` on zero value.
- `pub fn (p &TinyLfuPolicy) estimate(key_hash u64) u8` — frequency estimate in `[0, 15]`.
- `pub fn (p &TinyLfuPolicy) admit(candidate_hash u64, victim_hash u64) bool` — returns `true` iff `estimate(candidate_hash) >= estimate(victim_hash)`.
- `pub fn (mut p TinyLfuPolicy) reset()`, `pub fn (mut p TinyLfuPolicy) destroy()`

### `Cache[K, V]` (Thread-Safe Bounded LRU / TinyLFU / S3-FIFO + Monotonic TTL Cache)
Internally mutex-synchronized (`&sync.Mutex`), ref-counted shared-state bounded
cache (`clone_handle()` / `destroy()`) combining weight + entry limits,
explicit `AdmissionMode` (`.always_admit`, `.tiny_lfu`, or `.s3fifo`), and explicit
monotonic-clock TTL expiry (`base.context.MonotonicClockRef`).
- **Lifetime & sharing:** Call `clone_handle()` (while source handle is live)
  before sharing across threads; each thread calls `destroy()` on its own
  handle. The borrowed clock backing referenced by `MonotonicClockRef` must
  outlive every live `Cache` handle. Target: 0 races under `make tsan` and 0
  leaks under `make lsan`.
- **Unified monotonic clock high-water mark & O(1) TTL fast path:** Protected by the mutex,
  `last_now_ns` tracks the highest timestamp observed. Implicit reads (`get`,
  `peek`, `set`, `expire_now`) sample `clock.now_ns()`, compute
  `eff = max(sample, last_now_ns)`, advance `last_now_ns = eff`, and compute
  TTL deadlines as checked `eff + ttl_ns` (`err_invalid_expiry` on `u64`
  overflow). `CacheState` tracks live `expiry_count` and a conservative
  `min_expiry_ns` lower bound so non-TTL caches and pre-deadline writes skip
  full expiration scans in O(1). Explicit `expire(now_ns)` rejects
  `now_ns < last_now_ns` with `err_clock_regression` leaving state and stats
  unchanged, and otherwise advances `last_now_ns = now_ns`.
- **S3-FIFO policy (`.s3fifo`):** Explicit three-queue FIFO eviction (Yang et al.,
  SOSP 2023) with a Small FIFO queue (`small_max_entries`, `small_max_weight`,
  typically ~10% of cache budget; these act as Small eviction-preference
  thresholds so cold-start inserts can fill up to `max_entries`/`max_weight`
  without premature eviction), Main FIFO queue (remainder), and a compact
  open-addressed hash-ring Ghost FIFO queue (`ghost_max_entries`, storing keyed
  64-bit `u64` hashes with an independent occupancy bitset and no key/value
  payloads). Live read hits (`get`) increment a per-entry 2-bit saturating
  frequency counter (`[0, 3]`) without relinking list pointers; `peek` leaves
  frequency and stats untouched; live overwrites via `set` increment `freq`
  (capped at 3) and relink the updated entry to its queue head. Incoming Ghost
  membership is consumed before capacity eviction so tight ghost queues never
  drop a hit during eviction. On eviction, Small tail entries with `freq > 0`
  promote to Main (`freq = 0`), while `freq == 0` entries evict to Ghost;
  re-inserting a key present in Ghost (or any entry with
  `weight > small_max_weight`) routes directly to Main. Main tail entries with
  `freq > 0` receive FIFO second-chance reinsertion (`freq--`) and `freq == 0`
  entries evict without entering Ghost. Expired entries are reclaimed without
  entering Ghost, and `clear()` clears Small, Main, and Ghost queues.
- `pub struct CacheConfig { pub: max_entries int; max_weight u64; admission AdmissionMode; sketch_width int; reset_threshold u64; small_max_entries int; small_max_weight u64; ghost_max_entries int; seed hash.HashSeed; clock bctx.MonotonicClockRef }`
  - `admission` must not be `.unset`; when `.tiny_lfu`, `sketch_width` (power of two `>= 16`) and `reset_threshold >= 1` are required; when `.s3fifo`, `small_max_entries` in `[1, max_entries]`, `small_max_weight` in `[1, max_weight]`, and `ghost_max_entries` in `[1, max_i32]` are required; `clock.is_valid()` must be `true`.
- `pub fn new_cache[K, V](cfg CacheConfig, hash_fn hash.HasherFn[K], eq_fn hash.EqFn[K]) !Cache[K, V]`
- `pub fn (c &Cache[K, V]) clone_handle() !Cache[K, V]`
- `pub fn (mut c Cache[K, V]) get(key K) ?V` — checks effective monotonic time; lazily removes expired entry (`expirations++`, `misses++`) or promotes live hit / increments S3-FIFO frequency (`hits++`).
- `pub fn (mut c Cache[K, V]) peek(key K) ?V` — returns live value if unexpired without promoting recency, incrementing S3-FIFO frequency, or changing stats.
- `pub fn (mut c Cache[K, V]) set(key K, value V, weight u64, expiry ExpirySpec) !bool` — validates weight and expiry atomically; returns `true` if admitted/updated, `false` if rejected by `.tiny_lfu` admission against LRU victim (`rejected_by_policy++`, cache contents unchanged!).
- `pub fn (mut c Cache[K, V]) remove(key K) ?V`
- `pub fn (mut c Cache[K, V]) expire(now_ns u64) !int` — sweeps entries with `expiry_ns <= now_ns`; rejects `now_ns < last_now_ns` with `err_clock_regression` leaving state unchanged.
- `pub fn (mut c Cache[K, V]) expire_now() int` — sweeps using `max(clock.now_ns(), last_now_ns)`.
- `pub fn (mut c Cache[K, V]) stats() CacheStats`, `len() int`, `weight() u64`, `clear()`, `destroy()`
