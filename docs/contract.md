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

## Case Definitions

Individual case scenarios, inputs, and expected observations live exclusively in
`.drift/contracts/*.toml` and are verified via `make drift-check` and
`make drift-gate`. They are intentionally not duplicated in Markdown to avoid drift.
