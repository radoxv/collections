# collections

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![V 0.5.3](https://img.shields.io/badge/V-0.5.3-5d87bf.svg)

Explicit-lifetime data structures for **V**: bounded vectors and deques,
generational slot stores, bounded rings and concurrent queues, dense/Roaring
bitsets, keyed hash maps, ordered trees, weight-bounded TTL/TinyLFU caches,
UTF-8 text structures, probabilistic sketches, persistent tries, spatial
indexes, and static search layouts.

- Own containers explicitly: `destroy()` (and `close()` on concurrent queues)
  releases backing storage; views and iterators borrow without owning.
- Choose capacities, load factors, wrap policies, hash seeds, clocks, and
  collation explicitly. Zero values and `.unset` policies fail closed rather
  than silently selecting hidden defaults.
- Use default GC or `-gc none`. [`radoxv/base`](https://github.com/radoxv/base)
  (`0.2.2`) and [`radoxv/memory`](https://github.com/radoxv/memory) (`0.1.0`)
  are the **only** external runtime dependencies (Level-3 acyclic DAG).

## Installation

Add `collections`, `memory`, and `base` to your `v.mod`:

```v
Module {
	name: 'my_app'
	version: '0.1.0'
	dependencies: [
		'https://github.com/radoxv/collections',
		'https://github.com/radoxv/memory',
		'https://github.com/radoxv/base',
	]
}
```

## Quick Start

Create a bounded ring buffer and a generational slot store, insert values,
verify FIFO ordering and stale-handle rejection, and release all owned memory
cleanly under `-gc none`.

```v
module main

import base.errors
import collections.queue
import collections.slots

fn run() ! {
	mut ring := queue.new_ring[int](4)!
	defer {
		ring.destroy()
	}
	ring.push(10)!
	ring.push(20)!
	first := ring.pop() or { return error('expected first element') }
	assert first == 10

	mut store := slots.new_slot_map[int](slots.SlotMapConfig{
		capacity:       8
		max_generation: 16
		wrap_policy:    .retire_slot
		zero_on_remove: true
	})!
	defer {
		store.destroy()
	}
	h := store.insert(42)!
	val := store.get(h) or { return error('expected live handle') }
	assert val == 42
	removed := store.remove(h)!
	assert removed == 42
	assert store.get(h) == none
}

fn main() {
	run() or {
		errors.destroy_error(err)
		eprintln('collections quick start failed')
		exit(1)
	}
}
```

See the [runnable example](examples/basic/main.v) for a tour across core
containers, concurrent queues, Roaring bitmaps, keyed hash maps, caches,
UTF-8 text indexing, sketches, persistent tries, spatial queries, and static
search layouts.

## Modules

| Module | Import | Use it for |
|---|---|---|
| [Collections](docs/modules/collections.md) | `import collections` | `FixedVec[T]`, `SmallVec[T]` (inline-8 + spill), `Deque[T]`, `FlatMap[K, V]`, and shared `CompareFn[T]` comparators |
| [Slots](docs/modules/slots.md) | `import collections.slots` | Generational `Handle`, `SlotMap[T]` (`.retire_slot` / `.wrap_nonzero`), `SparseSet[T]`, and `DenseStore[T]` |
| [Queue](docs/modules/queue.md) | `import collections.queue` | Local bounded `Ring[T]`, concurrent bounded `Queue[T]` (`base.context` cancel/deadline), lock-free `SpscQueue[T]`, and `MpscQueue[T]` |
| [BitSet](docs/modules/bitset.md) | `import collections.bitset` | Fixed-universe `BitSet`, Roaring `Bitmap` (canonical array/bitset containers), `RankIndex`, and `SelectIndex` |
| [Hash](docs/modules/hash.md) | `import collections.hash` | Keyed SipHash-2-4 `HashBuilder`, Swiss-metadata `HashMap[K, V]`, `HashSet[T]`, and backward-shift `RobinHoodMap[K, V]` |
| [Tree](docs/modules/tree.md) | `import collections.tree` | In-memory `BTree[K, V]` (half-open range + versioned iterator), `RadixTree[V]`, `IntervalTree[T]`, and binary `Heap[T]` |
| [Cache](docs/modules/cache.md) | `import collections.cache` | Weight-bounded `LruCache[K, V]`, `TinyLfuPolicy`, and monotonic-clock TTL `Cache[K, V]` with eviction metrics |
| [Text](docs/modules/text.md) | `import collections.text` | UTF-8 validated `Rope`, `TextIndex` (byte/rune line offsets), bounded `Interner` (`SymbolId`), and `GapBuffer` |
| [Probability](docs/modules/probability.md) | `import collections.probability` | Seeded `Bloom`, `CountMin`, `Hll` (HyperLogLog), and explicit-failure `CuckooFilter` |
| [Persistent](docs/modules/persistent.md) | `import collections.persistent` | Structurally shared ref-counted `PersistentMap[K, V]`, `PersistentVector[T]`, `PersistentSet[T]`, and freeze-once `Transient*` builders |
| [Spatial](docs/modules/spatial.md) | `import collections.spatial` | Checked `morton2`/`morton3`, `SpatialGrid[T]`, bounded `QuadTree[T]`, and `Bvh[T]` over minimal self-contained bounds/rays |
| [Search](docs/modules/search.md) | `import collections.search` | Validated `SortedView[T]`, `Eytzinger[T]`, block-layout `ImplicitBTree[T]`, and collation-explicit `PrefixIndex` |

## Documentation

- [Architecture and import DAG](docs/architecture.md) · [API design](docs/api-design.md)
- [Ownership, lifetime, and view invalidation](docs/ownership-lifetime.md) · [Mathematical laws](docs/laws.md)
- [DRIFT contracts](docs/contract.md) · [Testing](docs/testing.md) · [Benchmarks](docs/benchmarks.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md)
- [Release checklist](docs/release.md)

## Verification & Development

Toolchain: **V 0.5.3**, **`vlint` 0.3.1 or later** (policy schema v2), and **DRIFT 0.14.1**
(12 contracts / 120 cases). Install `radoxv/base` 0.2.2 and `radoxv/memory` 0.1.0
in `~/.vmodules/` or check them out as siblings named `base` and `memory`.

```sh
make check   # imports, docs and Quick Start, external probe, fmt, vet, tests,
             # ASan/LSan/UBSan, TSan, lint, DRIFT with mutants, bridge provenance
make bench   # seeded differential benchmarks (hash, search layouts, queues)
make package # source archive and SHA256SUMS in .build/dist
```

[Organization CI](https://github.com/radoxv/.github) runs documentation checks,
native Linux and Windows tests, and Linux sanitizer and lint checks.
`make lsan` tests all 12 modules and examples under `-gc none`; `make tsan`
tests the concurrent queue, cache, and persistent reference-counting suites.
The local DRIFT gate is separate from ordinary CI.

## Community

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- [Sponsor development](https://github.com/sponsors/rad-ox)

Released under the [MIT License](LICENSE).
