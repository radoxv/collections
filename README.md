# collections

[![CI](https://img.shields.io/github/actions/workflow/status/radoxv/collections/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/radoxv/collections/actions/workflows/ci.yml)
![V 0.5.3](https://img.shields.io/badge/V-0.5.3-5D87BF?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-455A64?style=flat-square)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-rad--ox-EA4AAA?style=flat-square&logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Bounded data structures for V: vectors, deques, generational slot stores,
rings and concurrent queues, Roaring bitsets, keyed hash maps, trees, TTL/TinyLFU
caches, UTF-8 text buffers, sketches, persistent tries, spatial indexes, and
cache-friendly search layouts.

- **Manual cleanup:** `destroy()` (and `close()` on concurrent queues) frees backing storage; views and iterators borrow without owning.
- **No silent defaults:** capacities, load factors, wrap policies, hash seeds, clocks, and collation are passed in; `.unset` values return errors.
- **Two dependencies:** builds with default GC or `-gc none` on top of [`radoxv/base`](https://github.com/radoxv/base) and [`radoxv/memory`](https://github.com/radoxv/memory).

## Installation

Add `collections`, `memory`, and `base` to your `v.mod` (exact tested refs live in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)):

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

For verified multi-module installation from pinned release tarballs, see the
[organization distribution guide](https://github.com/radoxv/.github/blob/main/README.md#ecosystem-bill-of-materials-bom-and-clean-room-smoke-test)
([`ecosystem/versions.json`](https://github.com/radoxv/.github/blob/main/ecosystem/versions.json)
and [`tools/bootstrap_vmodules.py`](https://github.com/radoxv/.github/blob/main/tools/bootstrap_vmodules.py)).

## Quick Start

Push and pop values in a bounded ring buffer, then insert and retire a handle
in a generational slot map:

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
	assert store.remove(h)! == 42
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

See [`examples/basic/main.v`](examples/basic/main.v) for a full tour across all
12 modules (verified leak-free under `-gc none` with `make lsan`).

## Modules

| Module | Import | Summary |
| :--- | :--- | :--- |
| [Collections](docs/modules/collections.md) | `import collections` | `FixedVec[T]`, `SmallVec[T]` (inline-8 + spill), `Deque[T]`, `FlatMap[K, V]`, `CompareFn[T]`, stable 8-bit LSD `radix_sort_*_into` |
| [Slots](docs/modules/slots.md) | `import collections.slots` | Generational `Handle`, `SlotMap[T]`, `SparseSet[T]`, `DenseStore[T]` |
| [Queue](docs/modules/queue.md) | `import collections.queue` | Local `Ring[T]`, concurrent cancelable `Queue[T]`, lock-free `SpscQueue[T]`, `MpscQueue[T]` |
| [BitSet](docs/modules/bitset.md) | `import collections.bitset` | Fixed `BitSet`, Roaring `Bitmap` (adaptive galloping intersection), `RankIndex`, `SelectIndex` (`select` / `select_zero`) |
| [Hash](docs/modules/hash.md) | `import collections.hash` | Keyed SipHash-2-4 `HashBuilder`, Swiss-metadata `HashMap[K, V]`, `HashSet[T]`, `RobinHoodMap[K, V]` |
| [Tree](docs/modules/tree.md) | `import collections.tree` | `BTree[K, V]`, `RadixTree[V]` + zero-alloc `RadixCursor[V]`, `Art[V]` (Adaptive Radix Tree), `IntervalTree[T]`, binary `Heap[T]` |
| [Cache](docs/modules/cache.md) | `import collections.cache` | Weight-bounded `LruCache[K, V]`, `TinyLfuPolicy`, monotonic TTL `Cache[K, V]` (LRU / TinyLFU / S3-FIFO) |
| [Text](docs/modules/text.md) | `import collections.text` | UTF-8 `Rope`, `TextIndex`, bounded `Interner` (`SymbolId`), `GapBuffer` |
| [Probability](docs/modules/probability.md) | `import collections.probability` | Seeded `Bloom`, `CountMin`, `Hll` (HyperLogLog), `CuckooFilter`, static `BinaryFuse8` / `BinaryFuse16` |
| [Persistent](docs/modules/persistent.md) | `import collections.persistent` | Ref-counted `PersistentMap[K, V]`, `PersistentVector[T]`, `PersistentSet[T]`, `Transient*` builders |
| [Spatial](docs/modules/spatial.md) | `import collections.spatial` | Checked `morton2`/`morton3`, `SpatialGrid[T]`, `QuadTree[T]`, `Bvh[T]` |
| [Search](docs/modules/search.md) | `import collections.search` | `SortedView[T]` (adaptive galloping `intersect_into`), `Eytzinger[T]`, `ImplicitBTree[T]`, `PrefixIndex`, `EliasFano` |

## Documentation

- [Architecture & Import DAG](docs/architecture.md) · [API Design](docs/api-design.md)
- [Ownership, Lifetime & View Invalidation](docs/ownership-lifetime.md) · [Mathematical Laws](docs/laws.md)
- [Behaviour Contracts (DRIFT)](docs/contract.md) · [Testing](docs/testing.md) · [Benchmarks](docs/benchmarks.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md) · [Release Checklist](docs/release.md)

## Verification & Development

Pins live in [`.v-version`](.v-version), [`tools/v-commit`](tools/v-commit),
[`vlint.toml`](vlint.toml), [`tools/drift/cli-version`](tools/drift/cli-version),
and [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (12 contracts / 140
cases). Install `radoxv/base` and `radoxv/memory` in
`~/.vmodules` or as sibling checkouts.

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 make check   # full local verification gate
make bench                                    # seeded differential benchmarks
make package                                  # source archive and SHA256SUMS in .build/dist
```

<details>
<summary>Individual verification targets</summary>

`make check-imports`, `make check-docs`, `make ext-probe`, `make fmt`, `make vet`, `make test`, `make lsan`, `make tsan`, `make lint`, `make drift-check`, `make drift-gate`, and `make bridge-provenance`.

</details>

Shared CI in [`radoxv/.github`](https://github.com/radoxv/.github) runs docs
checks, native Linux/Windows tests, Linux ASan/LSan/UBSan and TSan checks,
`vlint`, and DRIFT schema validation. The mutation-backed DRIFT gate runs
locally and on protected releases.

## Community & Support

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- Sponsor development on GitHub Sponsors: [rad-ox](https://github.com/sponsors/rad-ox)

## License

MIT — see [`LICENSE`](LICENSE).
