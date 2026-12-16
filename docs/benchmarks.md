# Differential Benchmarks — `radoxv/collections`

`tools/bench/collections_bench.v` provides a deterministic, zero-external-dependency
differential benchmark harness for `collections.hash`, `collections.search`, and
`collections.queue`.

## Purpose and Claim Boundaries

Per Design Standard 0.2 §10, these benchmarks exist to measure **relative
behaviour on a specific host, OS, and compiler configuration**—not to prove
universal speedups or substitute for correctness verification:

- **Correctness first:** every benchmark group asserts **exact semantic output
  equivalence** across all compared implementations before any timing begins, and
  accumulates a sink checksum inside every timed loop to prevent dead-code
  elimination under `-prod` while verifying output parity on every trial.
- **No portable performance guarantees:** absolute timings (`ns/op`) depend on
  CPU microarchitecture, cache hierarchy, frequency scaling, OS scheduler
  behaviour, and C compiler codegen. Compare implementations on the target
  machine under identical flags rather than extrapolating single-host numbers.

## Methodology

- **Pinned seeds:** `bench_seed = 0x9e3779b97f4a7c15` (SplitMix64) for workload
  generation and shuffling; `hash_seed = (0x0706050403020100, 0x0f0e0d0c0b0a0908)`
  for keyed SipHash-2-4 maps.
- **Warmup & trials:** `1` warmup pass followed by `7` measured trials per
  implementation.
- **Reported statistics:** `median_ns` (`s[3]`), `iqr_ns` (`s[5] - s[1]`),
  `min_ns` (`s[0]`), and `max_ns` (`s[6]`), all normalized per operation (`ns/op`),
  plus the verified `checksum`.

## Benchmark Suites

1. **Suite 1 — `hash` vs native V `map[u64]u64`:**
   - Sizes `N = 1024` and `N = 16384`, `32768` mixed lookups per trial (50% hit /
     50% miss, deterministically shuffled).
   - Compares `hash.HashMap[u64, u64]` (Swiss-metadata open addressing, SipHash-2-4),
     `hash.RobinHoodMap[u64, u64]` (linear probing + backward-shift deletion,
     SipHash-2-4), and V native `map[u64]u64`.
   - Asserts exact per-query value equivalence before timing and identical lookup
     sums on every trial.

2. **Suite 2 — `search` static layouts:**
   - Sizes `N = 1024`, `N = 16384`, and `N = 65536` over deterministic sorted
     `[]int` inputs containing duplicate runs and gaps; `16384` queries per trial
     (`lower_bound` + `find` across hits, misses, `< min`, and `> max`).
   - Compares `search.SortedView[int]`, `search.Eytzinger[int]`, and
     `search.ImplicitBTree[int]` with `block_len = 4, 8, 16`.
   - Asserts exact `lower_bound` and `find` parity for every query before timing
     and identical index sums on every trial.

3. **Suite 3 — `queue` local & concurrent throughput (`cap = 1024`, `65536` items):**
   - `Ring[u64]` local single-thread FIFO wrap (`512` prefill, `65024`
     pop+push pairs, `512` drain).
   - `SpscQueue[u64]` (`cache_line_bytes = 64`) vs `Queue[u64]` in a 2-thread
     1-producer / 1-consumer (`1P1C`) run.
   - `MpscQueue[u64]` in a 5-thread 4-producer / 1-consumer (`4P1C`, `4 * 16384`
     items) run.
   - Asserts exact sum conservation (`popped_sum == 65536 * 65537 / 2`) on every
     trial.

## How to Run

Run via `make bench` (when wired in the repository `Makefile`) or directly with
V `-prod -gc none`:

```sh
make vmod-shim
V_C_ERROR_BUG_REPORT_DISABLED=1 \
  VMODULES="$PWD/.build/vmodules:$(dirname "$PWD"):$HOME/.vmodules" \
  v -W -prod -cflags '-ffp-contract=off -fno-lto' -gc none \
  -o .build/collections_bench tools/bench/collections_bench.v
.build/collections_bench
```

To verify zero memory leaks under `-gc none` with ASan/LSan/UBSan:

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 \
  VMODULES="$PWD/.build/vmodules:$(dirname "$PWD"):$HOME/.vmodules" \
  v -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' \
  -o .build/collections_bench_lsan tools/bench/collections_bench.v
ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
  UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 .build/collections_bench_lsan
```

## Sample Local Observation

Observed on a single development host (`x86_64`, 10 cores, `AMD Ryzen 7 PRO 250 w/ Radeon 780M Graphics`,
`V 0.5.3 c53fad0`, compiled with `v -W -prod -cflags -ffp-contract=off -gc none`).
Treat these numbers strictly as a single-host reference point, not a portable
guarantee:

```text
suite    | implementation               |      n |     ops |  median_ns |    iqr_ns |    min_ns |    max_ns | checksum
---------+------------------------------+--------+---------+------------+-----------+-----------+-----------+---------
hash     | HashMap[u64,u64]             |   1024 |   32768 |      49.40 |      4.05 |     45.99 |     52.12 | 8122425173052489896
hash     | RobinHoodMap[u64,u64]        |   1024 |   32768 |      58.26 |      4.17 |     55.37 |     63.57 | 8122425173052489896
hash     | V native map[u64]u64         |   1024 |   32768 |      32.50 |      1.72 |     31.51 |     35.78 | 8122425173052489896
hash     | HashMap[u64,u64]             |  16384 |   32768 |      51.27 |      4.86 |     48.35 |     72.17 | 1500768091811517500
hash     | RobinHoodMap[u64,u64]        |  16384 |   32768 |      73.99 |     13.46 |     69.45 |    103.92 | 1500768091811517500
hash     | V native map[u64]u64         |  16384 |   32768 |      36.01 |      2.30 |     34.77 |     37.32 | 1500768091811517500
search   | SortedView[int]              |   1024 |   16384 |     372.83 |     25.05 |    358.34 |    431.91 | 11898667
search   | Eytzinger[int]               |   1024 |   16384 |     136.63 |     36.88 |    105.43 |    154.53 | 11898667
search   | ImplicitBTree[int] b=4       |   1024 |   16384 |     141.29 |      4.62 |    139.05 |    193.11 | 11898667
search   | ImplicitBTree[int] b=8       |   1024 |   16384 |     189.80 |     13.62 |    174.26 |    199.64 | 11898667
search   | ImplicitBTree[int] b=16      |   1024 |   16384 |     177.75 |     33.28 |    171.94 |    430.39 | 11898667
search   | SortedView[int]              |  16384 |   16384 |     481.42 |     20.63 |    464.19 |    493.07 | 189638025
search   | Eytzinger[int]               |  16384 |   16384 |     219.96 |      6.63 |    209.77 |    223.31 | 189638025
search   | ImplicitBTree[int] b=4       |  16384 |   16384 |     349.54 |     31.22 |    331.22 |    403.33 | 189638025
search   | ImplicitBTree[int] b=8       |  16384 |   16384 |     316.19 |     21.57 |    289.96 |    328.77 | 189638025
search   | ImplicitBTree[int] b=16      |  16384 |   16384 |     212.14 |     20.53 |    206.98 |    327.75 | 189638025
search   | SortedView[int]              |  65536 |   16384 |     534.55 |     52.12 |    513.06 |    569.08 | 763693498
search   | Eytzinger[int]               |  65536 |   16384 |     186.59 |      8.38 |    179.90 |    193.19 | 763693498
search   | ImplicitBTree[int] b=4       |  65536 |   16384 |     316.63 |     46.74 |    308.73 |    358.15 | 763693498
search   | ImplicitBTree[int] b=8       |  65536 |   16384 |     320.70 |     30.18 |    293.83 |    362.73 | 763693498
search   | ImplicitBTree[int] b=16      |  65536 |   16384 |     262.68 |     26.64 |    242.00 |    286.67 | 763693498
queue    | Ring[u64] local FIFO         |   1024 |   65536 |       3.08 |      0.71 |      2.57 |      5.18 | 2147516416
queue    | SpscQueue[u64] 1P1C          |   1024 |   65536 |      49.41 |    102.94 |     16.49 |    129.39 | 2147516416
queue    | Queue[u64] 1P1C              |   1024 |   65536 |     128.48 |    124.74 |     93.35 |    397.99 | 2147516416
queue    | MpscQueue[u64] 4P1C          |   1024 |   65536 |     431.23 |    398.64 |    265.15 |    701.55 | 2147516416
```
