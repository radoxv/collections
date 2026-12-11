# Release checklist

1. Verify the pinned V version (`.v-version`, `tools/v-commit`), `radoxv/base` (`v0.2.2`) and `radoxv/memory` (`v0.1.0`) tags in CI `v_deps`, and DRIFT revision (`tools/drift/revision`). Run `make check` and confirm native CI passes on Linux and Windows.
2. Distinguish local pilot validation (`make drift-check`, `make drift-gate`) from authenticated release qualification: run `bash tools/drift/run-drift.sh release` (which checks the owner-pinned executable digest `tools/drift/cli.sha256`, bridge provenance `tools/drift/bridges/drift_v/PROVENANCE.sha256`, isolates run artifacts under `.drift-work/run.*`, and runs `--phase release`) after owner approval of all 12 DRIFT contracts.
3. Review API compatibility, `v.mod` / `collections.v` version parity, and `CHANGELOG.md`. Never claim hard real-time, functional safety, or cryptographic guarantees beyond declared probabilistic/keyed-hash bounds.
4. Run `make package` and verify the archive with `sha256sum -c SHA256SUMS` from `.build/dist` before creating the annotated release tag (`vX.Y.Z`) and publishing GitHub Release artifacts.
