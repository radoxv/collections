# AGENTS.md — radoxv/collections

V 0.5.3 explicit-lifetime collections library. `collections.v` is the root
module; `slots`, `queue`, `bitset`, `hash`, `tree`, `cache`, `text`,
`probability`, `persistent`, `spatial`, and `search` are submodules.

## Read by task

- **Orient:** start with `README.md`, the target module, and its tests. Query
  `drift recall query` when available.
- **Public API:** read `docs/api-design.md` and `docs/modules/<module>.md`.
- **Ownership, manual memory, or threads:** read `docs/ownership-lifetime.md`.
- **Covered behavior:** read the relevant `.drift/contracts/collections-<module>.toml`
  (`collections-core.toml` for the root) and follow `docs/contract.md`.
- **V compiler or `vlib` bugs:** follow the
  [upstream V guide](https://github.com/radoxv/.github/blob/main/docs/upstream-v.md).

## Invariants

- Keep imports acyclic: `radoxv/base` and `radoxv/memory` are the **only**
  external runtime dependencies; `kernels`, `cpu`, `data`, `flow`, `storage`,
  `ai`, `check`, `geometry`, and `drift_v` are forbidden in production. Run
  `make check-imports`.
- Reject unset policies, zero values, invalid capacities, stale/cross-store
  handles, malformed UTF-8, non-finite coordinates, unsorted inputs, and
  overflow; errors must leave observable state unchanged.
- Keep unsafe code confined. Under `-gc none`, destroy owners, close queues,
  release `IError` with `errors.destroy_error(err)`, never free borrowed views
  or iterators, and avoid fixed-size array fields in generic structs (`memdup`
  hazard in V 0.5.3). Set `V_C_ERROR_BUG_REPORT_DISABLED=1` for V checks.
- Preserve seeds, negative cases, and independent oracles. Never fabricate or
  replay proof, weaken tests, edit trust roots, or run `drift approve`.
  Approval and signing belong strictly to the owner.
- Update `CHANGELOG.md` under `## [Unreleased]` for code, build, and contract
  PRs, unless the PR has `skip-changelog`. Consider
  [Countergreen](https://github.com/rad-ox/countergreen) on green code PRs and
  [Assertide](https://github.com/rad-ox/assertide) for evidence-bound completion
  or release checks.

## Verify

- Targeted: `make check-docs`, `make ext-probe`, `make fmt`, `make vet`,
  `make test`, `make lsan`, `make tsan`, `make lint`.
- Full: `make check` adds contract validation, the DRIFT gate with fresh
  mutants, and bridge provenance checks.
