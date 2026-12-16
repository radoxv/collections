# Verification Strategy — `radoxv/collections`

Verification separates native tests, Linux `-gc none` sanitizer checks,
ThreadSanitizer concurrency checks, static policy linting, documentation and
import audits, external consumer probes, and owner-controlled DRIFT gates.

## Verification Gates

| Command | Scope | Pass criterion |
|---|---|---|
| `make check-imports` (`python3 tools/check_imports.py`) | All production `.v` files across root, 11 submodules, and `examples/` | 0 import cycles, 0 `kernels`/`cpu`/`data`/`flow`/`storage`/`ai`/`check`/`geometry`/`drift_v` production imports, strictly allow-listed `base` + `memory` + `vlib` |
| `make check-docs` | Version parity, Markdown links, DRIFT counts, module doc coverage, and the README Quick Start | Documentation checks pass and Quick Start compiles with `-W -gc none -check` |
| `make ext-probe` | External `VMODULES` consumer importing `collections` and all 11 submodules | Compiles and **executes** cleanly under both default GC and `-gc none` + ASan/LSan/UBSan (`0` leaks) |
| `make fmt` | Root `*.v`, 11 submodules, `examples/`, `tools/bench/` | 0 formatting diffs (`v fmt -verify`) |
| `make vet` | Per-file `v vet` across root `*.v`, 11 submodules, `examples/`, `tools/bench/` (matches CI) | 0 diagnostics (empty stdout/stderr) |
| `make bench` | Differential benchmarks (`tools/bench/collections_bench.v`) under `-prod -cflags '-ffp-contract=off -fno-lto' -gc none` | Quality-equivalence assertions pass; median/IQR reported ([`docs/benchmarks.md`](benchmarks.md)) |
| `make test` (`python3 tools/test.py`) | Every `*_test.v` + `examples/**/main.v` (GC default) | All unit, boundary, negative, model, and law tests pass; examples exit 0 |
| `make lsan` | Every module `*_test.v` and `examples/*/main.v` compiled under `-gc none` with GCC ASan/LSan/UBSan | **0 leaks** (`LSAN_OPTIONS=exitcode=23`), 0 ASan/UBSan/UAF/OOB findings |
| `make tsan` | `queue/{queue_test,queue_laws_test}.v`, `cache/{cache_test,cache_laws_test}.v`, `persistent/{persistent_test,persistent_laws_test}.v`, `slots/slots_test.v`, `text/text_test.v` under `-gc none` with GCC ThreadSanitizer and `setarch -R` | 0 data races reported |
| `make lint` | All 66 rules in the `vlint` v2 policy (`gc_none = true`, `v_version = "0.5.3"`); shared CI selects the latest compatible release (`0.3.1` or later for this rule set) | 0 errors and **0 warnings** (warning output fails target) |
| `make drift-check` | `.drift/` config, profile, and 12 module contracts | `drift check .drift` passes with 0 findings |
| `make drift-gate` | Local development DRIFT pilot (`bridge-provenance` + `tools/drift/tests/` + contract mutants) | All 12 contracts `verified` and mutants `killed` (release qualification uses `bash tools/drift/run-drift.sh release`) |
| `make bridge-provenance` | `tools/drift/bridges/drift_v/PROVENANCE.sha256` | All vendored bridge SHA-256 digests match |

## Test Categories Required per Module

Every module ships both focused unit/boundary/negative tests (`<module>_test.v`)
and mathematical law / stateful model tests (`<module>_laws_test.v`):

1. **Boundary & negative inputs:** zero values (`Struct{}`), zero/negative
   capacities, `.unset` policy enums, `u64`/`int` overflow boundaries,
   out-of-bounds indices/ranges, stale and cross-store handles, malformed UTF-8
   and mid-codepoint offsets, `NaN`/`Inf` spatial coordinates, zero-direction
   rays, unsorted search inputs, incompatible sketch merge parameters, and
   backwards monotonic clock arguments.
2. **Error atomicity:** every mutating operation that fails leaves observable
   state completely untouched (including full `Ring`/`FixedVec`/`SmallVec`/`Deque`,
   duplicate `insert`, oversized `Cache` weight, failed `CuckooFilter`
   relocation rollback, invalid UTF-8 edit, frozen `Transient*`).
3. **Independent oracles & state-aware model testing:** fixed-seed deterministic
   sequences with independent reference models (plain `[]T`, linear key-value
   maps, exact `map[u32]bool` bitsets, brute-force spatial/interval/search
   scans, plain UTF-8 string model) covering empty, interior, boundary, wrap,
   and rejected transitions, printing the seed on failure.
4. **Mathematical laws (`docs/laws.md`):** FIFO/wrap refinement, ABA retirement
   and non-zero wraparound, dense/sparse bijection, Boolean set algebra &
   rank/select Galois inverse, hash-equality coherence, ordered range/interval
   and heap invariants, LRU recency & monotonic TTL, UTF-8 round-trip, sketch
   no-false-negatives & merge commutativity, persistent version independence &
   reverse teardown order, Morton bijection & conservative spatial recall, and
   static search layout equivalence.
5. **Concurrency & reference counting:** multi-threaded producer/consumer stress
   on `Queue[T]`, `SpscQueue[T]`, and `MpscQueue[T]`, context cancellation &
   deadline wakeups, concurrent `Cache[K, V]` access, and concurrent
   snapshot destruction on `PersistentMap`/`PersistentVector` under `make tsan`.
6. **Memory safety & lifecycle under `-gc none`:** every test destroys all owned
   containers, queues, snapshots, and `IError` values so `make lsan` proves 0
   leaked bytes, 0 UAF, and 0 OOB across both success and error paths.

## Claim Boundaries

- Native tests with fixed seeds are fast falsification, not exhaustive formal proof.
- Probabilistic sketch guarantees (`Bloom`, `CountMin`, `Hll`, `CuckooFilter`)
  are statistical bounds over explicitly seeded independent inputs, not
  adversarial cryptographic guarantees.
- `TinyLfuPolicy` admission estimates are heuristics, never correctness invariants.
- Ordinary CI is not the protected DRIFT release gate; see `docs/governance.md`
  and `docs/evidence.md`.
