#!/usr/bin/env python3
"""Local V import DAG and strict allow-list audit for radoxv/collections."""
import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXCLUDED = {'vendor', 'drift_tests', 'dist', 'build', 'profiles', 'governance', 'verifier', 'bridges', 'tools', '__pycache__'}
IMPORT = re.compile(r'^\s*import\s+([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)(?:\s|$|\{)', re.M)
MODULE = re.compile(r'^\s*module\s+([A-Za-z_]\w*)', re.M)
VMOD_NAME = re.compile(r"^\s*name:\s*'([^']+)'", re.M)

# Strict per-module allowed runtime imports (Level-3 DAG):
# - External runtime dependencies ONLY: `base` (`base.errors`, `base.context`, `base.resources`)
#   and `memory` (`memory`)
# - Zero imports of `kernels`, `cpu`, `data`, `flow`, `storage`, `ai`, `check`, `drift_v`, `geometry`
# - Strictly acyclic internal DAG + audited vlib only
ALLOWED_RUNTIME_IMPORTS = {
    'collections': {'memory', 'base.errors', 'base.resources'},
    'collections.slots': {'memory', 'base.errors', 'sync.stdatomic'},
    'collections.queue': {'memory', 'base.errors', 'base.context', 'base.resources', 'sync', 'sync.stdatomic', 'time'},
    'collections.bitset': {'memory', 'base.errors', 'math.bits'},
    'collections.hash': {'memory', 'base.errors'},
    'collections.tree': {'collections', 'memory', 'base.errors'},
    'collections.cache': {'collections.hash', 'memory', 'base.errors', 'base.context', 'sync', 'sync.stdatomic'},
    'collections.text': {'collections.hash', 'memory', 'base.errors', 'sync.stdatomic'},
    'collections.probability': {'collections.bitset', 'collections.hash', 'memory', 'base.errors', 'math', 'math.bits'},
    'collections.persistent': {'collections.hash', 'memory', 'base.errors', 'sync.stdatomic'},
    'collections.spatial': {'memory', 'base.errors', 'math'},
    'collections.search': {'collections', 'collections.text', 'collections.bitset', 'memory', 'base.errors', 'math.bits'},
}

ALLOWED_ENTRYPOINT_IMPORTS = {
    'collections',
    'collections.slots',
    'collections.queue',
    'collections.bitset',
    'collections.hash',
    'collections.tree',
    'collections.cache',
    'collections.text',
    'collections.probability',
    'collections.persistent',
    'collections.spatial',
    'collections.search',
    'memory',
    'base.errors',
    'base.context',
    'base.resources',
    'time',
}

FORBIDDEN_PREFIXES = (
    'drift_v',
    'kernels',
    'cpu',
    'data',
    'flow',
    'storage',
    'ai',
    'check',
    'geometry',
)


def root_module_name(root: Path) -> str:
    vmod = root / 'v.mod'
    if vmod.is_file():
        m = VMOD_NAME.search(vmod.read_text(encoding='utf-8'))
        if m:
            return m[1]
    return root.name


def module_key_for_path(root: Path, root_mod: str, path: Path) -> str:
    rel_parts = path.parent.relative_to(root).parts
    if not rel_parts:
        return root_mod
    if rel_parts[0] == root_mod:
        return '.'.join(rel_parts)
    return '.'.join((root_mod, *rel_parts))


def scan(root: Path):
    root_mod = root_module_name(root)
    paths = [
        p for p in root.rglob('*.v')
        if not any(x.startswith('.') or x in EXCLUDED for x in p.relative_to(root).parts)
    ]
    modules = {}
    file_mod = {}
    for p in paths:
        m = MODULE.search(p.read_text(encoding='utf-8'))
        if m and m[1] != 'main' and not p.name.endswith('_test.v'):
            key = module_key_for_path(root, root_mod, p)
            modules.setdefault(key, set()).add(m[1])
            file_mod[p] = key

    edges, entrypoints, external, violations = set(), set(), set(), []
    for mod_key in sorted(modules):
        if mod_key not in ALLOWED_RUNTIME_IMPORTS:
            violations.append(f'undeclared production module {mod_key}')
    for p in paths:
        if p.name.endswith('_test.v'):
            continue
        src = file_mod.get(p, '')
        rel = str(p.relative_to(root))
        for dst in IMPORT.findall(p.read_text(encoding='utf-8')):
            if any(dst == pref or dst.startswith(pref + '.') for pref in FORBIDDEN_PREFIXES):
                violations.append(f'{rel} imports forbidden dependency {dst} in production')
            if src in modules:
                allowed = ALLOWED_RUNTIME_IMPORTS.get(src)
                if allowed is None:
                    violations.append(f'{rel}: undeclared production module {src}')
                elif dst not in allowed:
                    violations.append(f'{rel}: disallowed runtime import {dst} from {src}')
                if dst in modules:
                    edges.add((src, dst))
                else:
                    external.add((rel, dst))
            elif dst in modules:
                entrypoints.add((rel, dst))
            else:
                if dst not in ALLOWED_ENTRYPOINT_IMPORTS:
                    violations.append(f'{rel}: disallowed entrypoint import {dst}')
                external.add((rel, dst))

    adj = {n: [] for n in modules}
    for a, b in edges:
        adj[a].append(b)
    visiting, done = set(), set()

    def visit(n):
        if n in visiting:
            violations.append(f'local import cycle through {n}')
            return
        if n in done:
            return
        visiting.add(n)
        for x in adj[n]:
            visit(x)
        visiting.remove(n)
        done.add(n)

    for n in sorted(adj):
        visit(n)

    return {
        'scope': 'direct local source imports with strict layer, Level-3 DAG (base+memory only), and vlib allow-list enforcement',
        'modules': sorted(modules),
        'runtime_import_candidates': sorted(edges),
        'entrypoint_import_candidates': sorted(entrypoints),
        'allowed_external_and_vlib_imports': sorted(external),
        'violations': sorted(violations),
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--root', type=Path, default=ROOT)
    a = p.parse_args()
    report = scan(a.root.resolve())
    print(json.dumps(report, indent=2))
    raise SystemExit(1 if report['violations'] else 0)


if __name__ == '__main__':
    main()
