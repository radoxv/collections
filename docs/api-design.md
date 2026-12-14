# API Design Guidelines — `radoxv/collections`

Concise design rules and review checklist for public APIs in
`radoxv/collections`. Approved behavioural guarantees live in
`.drift/contracts/collections-*.toml`; this document defines conventions for
evolving the library consistently.

## 1. Core Principles

1. **Native first.** Prefer V's native `[]T`, `map[K]V`, `string`, `?T`, `!T`,
   and `IError` whenever sufficient. Introduce a collection type only for a
   measured semantic, safety, bounding, concurrency, or layout gap.
2. **Concrete types before interfaces.** Prefer concrete generic types and
   non-boxed function-pointer seams (`CompareFn[T]`, `HasherFn[K]`, `EqFn[K]`,
   `base.context.MonotonicClockRef`) over universal interfaces or dynamic
   dispatch.
3. **Mechanism over policy.** Never embed hidden defaults in library code.
   Require explicit capacities, ceilings (`max_cap`, `max_entries`, `max_weight`,
   `max_bytes`), `HashSeed`, `WrapPolicy`, `AdmissionMode`, `ExpiryMode`,
   `Collation`, `block_len`, comparators, and monotonic clocks; fail closed when
   unset or invalid.
4. **Fail-closed zero values.** Struct zero values (`Struct{}`) and `.unset`
   enum values fail closed on every `!`-returning operation (`err_uninitialized`
   or `err_invalid_config`). Non-fallible query/option methods (`get`, `contains`,
   `pop() ?T`, `peek() ?T`, `len()`, `is_empty()`) safely return `none`/`false`/`0`
   without dereferencing nil pointers; `clear()` and `destroy()` are safe no-ops
   on zero values.
5. **Uniform `*_into` slice discipline.** Every `*_into(..., mut out []E) !int`
   method writes sequentially into `out[0 .. n]` where `out.len >= n` (never
   appending or reallocating `out` and never checking `out.cap`), leaves
   `out[n .. out.len]` untouched, validates/counts before the first write, and
   fails atomically with `err_buffer_too_small` (`.invalid_input`) leaving all
   of `out` intact if `out.len < n`.
6. **Visible costs and lifetimes.** Document asymptotic complexity, backing
   allocations vs boxed error-return allocations (`base.errors.new_literal`),
   locks, blocking, copy vs borrow, view/iterator invalidation, and idempotent
   `close()`/`destroy()` under `-gc none`.
7. **Error atomicity.** A failing mutating operation leaves observable state
   identical to pre-call state.
8. **Minimal acyclic dependencies.** Depend solely on `radoxv/base`,
   `radoxv/memory`, and audited V 0.5.3 `vlib`, enforced by
   `python3 tools/check_imports.py` (no `kernels`, `cpu`, `data`, `flow`,
   `storage`, `ai`, `check`, `geometry`, or `drift_v` production imports).

## 2. Public Naming Conventions & Documented Exceptions

Use English identifiers: `snake_case` for functions/fields and `PascalCase` for
types. Avoid filler suffixes (`Manager`, `Helper`, `Service`, `Base`, `Impl`).

| Verb / Name | Meaning | Avoid using for |
| --- | --- | --- |
| `new_*` | Construct a local container/value | Starting background threads or network I/O |
| `close` | Monotonic idempotent queue closure (drain remaining FIFO items) | Releasing local non-concurrent container memory |
| `destroy` | Release owned memory/resources (idempotent under `-gc none`) | Partial clear |
| `clear` | Remove all entries while retaining capacity (as specified) | Freeing backing storage |
| `len` / `cap` | Element count / slot capacity (`BitSet` uses `universe()` + `count()`) | Byte footprint (use `byte_len` / `used_bytes`) |
| `at` / `set` | Indexed read / assign or upsert (per container contract) | Unchecked raw pointer indexing |
| `get` / `find` | Local lookup returning `?V` or `?int` | Auto-inserting missing entries |
| `insert` | Add a new unique entry (`HashMap`/`FlatMap`/`BTree` reject duplicate with error; `HashSet.insert` returns `!bool` where `false` means already present) | Silent overwrite |
| `replace` | Replace an existing entry; rejects missing/stale key or handle | Creating missing entries |
| `remove` | Delete an entry; absence vs error declared per container | Freeing external resources owned by caller |
| `push` / `pop` / `peek` | Ordered end insertion, extraction, and non-consuming inspect | Undeclared blocking |
| `try_push` / `try_pop` | Non-waiting attempt (`!bool` / `!(T, bool)`) | Blocking for availability |
| `with` / `without` | Functional persistent update returning a new snapshot (`PersistentVector` also uses `append`/`with_at`/`pop` per V6 atlas) | In-place mutation of prior snapshot |
| `freeze` | Finalize a `Transient*` builder into an immutable snapshot | Leaving a mutable alias behind |
| `estimate` | Approximate sketch estimate (`CountMin.estimate`, `Hll.estimate`, `TinyLfuPolicy.estimate`) | Exact cardinality |
| `as_view` / `dense_view` | Borrowed non-owning `memory.View[T]` | Heap-allocating clone |
| `copy_into` / `*_into` | Overwrite caller-provided `out[0..n]` (`out.len >= n`), zero growth; documented exception: `radix_sort_*_into(mut data, mut scratch) !` sorts `data` in place using caller-provided `scratch` (unspecified contents on success, both slices untouched on error) | Appending or reallocating output |
| `iter` / `next` | Native V iterator (`next() ?T`) or fallible cursor (`next() !(T, bool)`) | Capturing `&Container` (heap-promotion hazard) |

## 3. Absence, Errors, and Codes

- Use `?T` for ordinary absence (`get`, `pop` on local `Ring`/`Deque`/`Heap`,
  `peek`, `SelectIndex.select`, `SortedView.find`) and `!T` for failure
  conditions (`err_full`, `err_closed`, `err_stale_handle`, `err_not_sorted`,
  `err_invalid_utf8`, `err_frozen`, etc.).
- Use disjoint local integer error codes (`20000..21199`) paired with canonical
  `base.errors.Code` categories via `errors.new_literal(...)`. Tests and DRIFT
  contracts assert on stable numeric codes and categories, never prose strings.

## 4. API Review Checklist

- [ ] Native V/`vlib` option considered first; new type justifies its gap.
- [ ] Zero value, `.unset` enums, bounds, overflow, UTF-8, NaN/Inf, and sortedness fail closed.
- [ ] Mutation preserves observable state on error (error atomicity).
- [ ] Ownership, borrowing, iterator invalidation, concurrency, and `-gc none` cleanup (`close`/`destroy`) are explicit and verified with `make lsan` (0 leaks), `make tsan` (0 races), and `make lint`.
- [ ] Import DAG stays strictly acyclic (`make check-imports`) with `radoxv/base` and `radoxv/memory` as the sole external runtime dependencies.
- [ ] Unit tests, law tests with independent oracles, module docs, and DRIFT contracts are consistent.
