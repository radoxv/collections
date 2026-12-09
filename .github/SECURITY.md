# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |

## Reporting a Vulnerability

Do not disclose vulnerabilities in public issues, discussions, or pull requests.
Use one of these private channels:

1. [GitHub Private Vulnerability Reporting](https://github.com/radoxv/collections/security/advisories/new).
2. Email `rad-ox@users.noreply.github.com` with `[SECURITY] collections` in the subject.

Include the affected version, OS and architecture, V version (`v version`),
a minimal reproduction, and the impact and conditions needed to trigger it.

## Security Model and Verification

- **Minimal acyclic dependencies.** All 12 modules depend exclusively on
  `radoxv/base`, `radoxv/memory`, V 0.5.3 `vlib`, and platform C ABI, enforced
  by `python3 tools/check_imports.py`.
- **Fail-closed defaults and policy separation.** Zero values (`Struct{}`,
  `.unset`), invalid capacities, stale/cross-store handles, malformed UTF-8,
  non-finite spatial coordinates, unsorted views, and out-of-bounds indices fail
  closed rather than falling back to hidden defaults.
- **Collision-resistant keyed hashing.** Hash tables, caches, interners,
  probabilistic sketches, and persistent maps require explicit caller-supplied
  `HashSeed` values for adversarial input resistance.
- **Manual-memory and concurrency safety.** `make lsan` compiles and runs every
  module test suite and example under `-gc none` with ASan, LSan, and UBSan
  (`0` leaks), `make tsan` checks concurrent queue/cache/persistent suites under
  GCC ThreadSanitizer (`0` data races), and `vlint` enforces `VL001`–`VL046`.
- **Offline verification.** The Makefile exports
  `V_C_ERROR_BUG_REPORT_DISABLED=1` so V compiler checks do not send compile
  snippets externally. `make bridge-provenance` checks the vendored MIT DRIFT V
  bridge against `tools/drift/bridges/drift_v/PROVENANCE.sha256`.
