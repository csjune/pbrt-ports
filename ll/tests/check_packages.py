#!/usr/bin/env python3
"""Exercise dependency resolution, shared IR layouts and source contracts."""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
LML = os.environ.get('LML', 'lml')
TARGETS = ['linux-x64', 'linux-arm64', 'windows-x64', 'windows-arm64', 'macos-arm64']
# All four users must describe the full prototype and emission storage, not just the prefix.
SCENE_AUX = '%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr }'


# Optional contraction is allowed only in independently reviewed kernels.
# Test at IR level too: a backend without hardware FMA can mask the bug.
OPTIONAL = {
    'bxdf.ll': {'hair_mp4', 'hair_np4'},
    'bssrdf.ll': {'pbrt_burley_s', 'pbrt_burley_eval_sr', 'pbrt_burley_sample_sr',
                  'pl2d_check_uniform'},
    'bvh.ll': {'mbvh8_slab_test', 'mbvh8_slab_test_aa_cold'},
    'shapes.ll': {'pbrt_shape_emitter_measure'},
}

# Do not turn a v4 FMA into an optional one (or two operations).
REQUIRED = {
    'lights.ll': {'pbrt_equal_area_sphere_to_square': {'p6', 'p5', 'p4', 'p3', 'p2', 'phi0'}},
    'bssrdf.ll': {
        'pbrt_sample_catmull_rom_2d': {'F_3', 'F_2', 'F_1', 'Fhat', 'f_2', 'f_1', 'fhat_l'},
        'pl2d_lookup2_iso': {'res'}, 'pl2d_lookup2_aniso': {'res'},
        'pl2d_lookup3_iso': {'res'}, 'pl2d_lookup3_aniso': {'res'},
        'pl2d_eval0': {'r0', 'r1', 'res'}, 'pl2d_eval2_pw': {'r0', 'r1', 'raw'},
        'pl2d_eval3_spec4_pw': {'r0', 'r1', 'val'},
        'pl2d_sample2_pw': {'ri_mv', 'cvi0', 'cvi1', 'c0', 'c1'},
        'pl2d_invert2_pw': {'c0', 'c1', 'pdf_raw'},
    },
    'bvh.ll': {'quantize_axis': {'s_top_f', 'q0_fma', 'q1_fma'},
               'tri8_edge': {'diff', 'err'}},
}


def check_contraction(root):
    errors = []
    files = [path for folder in ('lib', 'src') for path in (root / folder).rglob('*.ll')]
    for name in REQUIRED.keys() - {path.name for path in files}:
        errors.append(f'missing required module {name}')
    for path in sorted(files):
        name = path.name
        allowed = OPTIONAL.get(name, set())
        required = REQUIRED.get(name, {})
        missing = {(fn, var) for fn, results in required.items() for var in results}
        fn = None
        for number, line in enumerate(path.read_text().splitlines(), 1):
            code = line.partition(';')[0].strip()
            if code.startswith('define '):
                fn = code.split('@', 1)[1].split('(', 1)[0]
            if 'call ' not in code:
                continue
            if '@llvm.fmuladd.' in code and fn not in allowed:
                errors.append(f'{name}:{number}: optional contraction in {fn}')
            if '@llvm.fma.' in code:
                missing.discard((fn, code.split('=', 1)[0].strip().lstrip('%')))
        errors.extend(f'{name}: missing required FMA {fn} %{var}' for fn, var in sorted(missing))
    if errors:
        raise AssertionError('\n'.join(errors))


def check_renderer_fp():
    check_contraction(ROOT)
    # These IR instructions can feed sign-sensitive hashes, intersection
    # decisions or texture derivatives. Keep intentional fma/fmuladd calls
    # explicit rather than granting contraction over arbitrary operations.
    flag = re.compile(r'(?<![\w%.@])(?:fast|nnan|ninf|nsz|reassoc|arcp|afn|contract)(?=\s)')
    for folder in (ROOT / 'src', ROOT / 'lib'):
        for path in sorted(folder.rglob('*.ll')):
            for number, line in enumerate(path.read_text().splitlines(), 1):
                code = line.partition(';')[0]
                if not code.strip().startswith(('%', 'call ')):
                    continue
                if match := flag.search(code):
                    raise AssertionError(f'{path}:{number}: relaxed FP flag {match[0]}')
    print('PASS: renderer IR uses explicit FP operations')


def check(project, pins, tmp):
    lock = project / 'lml.lock'
    packages = json.loads(lock.read_text())['packages']
    for entries in packages.values():
        for entry in entries if isinstance(entries, list) else [entries]:
            repo = entry['spec'].split('@', 1)[0]
            if repo not in ('github:lml-pkg/lml-std', 'github:lml-pkg/lml-ext'):
                continue
            commit = entry['commit']
            expected = pins.setdefault(repo, commit)
            if not re.fullmatch('[0-9a-f]{40}', commit) or expected != commit:
                raise AssertionError(f'{lock}: inconsistent pin for {repo}: {commit}')

    # Both commands merge same-named types across the resolved package graph.
    # Keep package fetch diagnostics out of the generated IR on a cold cache.
    for tgt in TARGETS:
        flags = ['--dev', '--target', tgt]
        ir = tmp / f'deps_{tgt}.ll'
        md = tmp / f'deps_{tgt}.md'
        subprocess.run([LML, 'decls', *flags, '-o', ir], cwd=project, check=True)
        subprocess.run(['opt', '-passes=verify', '-disable-output', ir], check=True)
        if project == ROOT and ir.read_text().splitlines().count(SCENE_AUX) != 1:
            raise AssertionError(f'{tgt}: expected one full PbrtSceneAux definition')

        subprocess.run([LML, 'doc', *flags, '-o', md], cwd=project, check=True)
        doc = md.read_text(encoding='utf-8')
        # Hidden helpers may be in decls but are not public API. PBRT declarations
        # need not carry LML library contracts.
        decl = r'^    declare .+?@(lml_\w+)\('
        names = re.findall(decl, doc, re.M)
        contracts = re.findall(r'^    ; .+\n' + decl, doc, re.M)
        if not names or len(names) != len(set(names)) or names != contracts:
            raise AssertionError(f'{project} ({tgt}): missing or duplicate LML documentation')
        if ('lml/test' in packages) != ('lml_test_record' in names):
            raise AssertionError(f'{project} ({tgt}): incorrect development dependencies')
    print(f'PASS: {project.name}: {len(TARGETS)} targets verified')


if __name__ == '__main__':
    check_renderer_fp()
    pins = {}
    with tempfile.TemporaryDirectory() as tmp:
        check(ROOT, pins, Path(tmp))
        for manifest in sorted(ROOT.glob('apps/*/lml.json')):
            check(manifest.parent, pins, Path(tmp))
