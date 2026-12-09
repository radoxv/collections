## Summary & linked issue

<!-- Explain what changed and why. Link related issues (e.g. Fixes #123) and call out any intentional behaviour changes. -->

## Affected surface

- [ ] `collections` (root module)
- [ ] `collections.slots`
- [ ] `collections.queue`
- [ ] `collections.bitset`
- [ ] `collections.hash`
- [ ] `collections.tree`
- [ ] `collections.cache`
- [ ] `collections.text`
- [ ] `collections.probability`
- [ ] `collections.persistent`
- [ ] `collections.spatial`
- [ ] `collections.search`
- [ ] Build, Tools & CI (`Makefile`, `tools/`, `.github/`)
- [ ] DRIFT Contracts (`.drift/`, `tools/drift/tests/`)
- [ ] Documentation (`*.md`, `docs/`)

## Engineering & Compatibility Checklist

- [ ] `radoxv/base` and `radoxv/memory` remain the only external runtime dependencies of `radoxv/collections` (`make check-imports`).
- [ ] Fail-closed defaults, bounds/UTF-8/finite checks, explicit seeds, and error atomicity preserved.
- [ ] Manual-memory safety under `-gc none` verified (`make lsan` passes with 0 leaks on Linux).
- [ ] Concurrency safety verified where applicable (`make tsan` passes with 0 data races).
- [ ] `v fmt -verify`, `v vet`, and `vlint` produce no diagnostics.
- [ ] Docs and DRIFT contracts updated where behaviour changed (no weakened tests or unapproved contract edits).
- [ ] *(Recommended on green PRs)* Test-adequacy review considered with [Countergreen](https://github.com/rad-ox/countergreen) before merge.

Report suspected vulnerabilities privately per the [security policy](https://github.com/radoxv/collections/blob/main/.github/SECURITY.md).

## Local validation

```bash
make check-imports
make check-docs
make ext-probe
make fmt
make vet
make test
make lsan
make tsan
make bridge-provenance
# When DRIFT and vlint are available:
make check
```

## License

- [ ] I confirm that this contribution is submitted under the MIT License as set out in [`LICENSE`](https://github.com/radoxv/collections/blob/main/LICENSE) and the [organization contribution guide](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md).
