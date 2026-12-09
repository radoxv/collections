# DRIFT tooling for `radoxv/collections`

- `bridges/drift_v/`: vendored MIT DRIFT V bridge pinned by `PROVENANCE.sha256` (`make bridge-provenance`).
- `tests/`: DRIFT bridge test suites executing real `collections` and `collections.<submod>` SUTs via qualified imports under `-W -gc none`.
- `run-drift.sh`: local pilot/release runner writing isolated evidence shards under `.drift-work/run.*`.
- `run-pr-tests.sh`: candidate trusted-runner hook for upstream protected CI.
- `cli-version` / `revision`: pinned DRIFT CLI version (`0.14.1`) and upstream reference revision.

Contract approvals in `.drift/` belong exclusively to the repository owner (`docs/governance.md`). Never fabricate `cli.sha256` or self-approve contracts.
