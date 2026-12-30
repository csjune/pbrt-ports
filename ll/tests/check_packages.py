#!/usr/bin/env python3
"""Exercise dependency resolution, shared IR layouts and source contracts."""

import argparse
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
SCENE_AUX = '%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }'


# Optional contraction is allowed only in independently reviewed kernels.
# Test at IR level too: a backend without hardware FMA can mask the bug.
OPTIONAL = {
    'bxdf.ll': {'hair_mp4': {'asym'}},
    'bssrdf.ll': {'pbrt_burley_s': {'s'}, 'pbrt_burley_eval_sr': {'es'},
                  'pbrt_burley_sample_sr': {'r_hi', 's13'}},
    'bvh.ll': {
        'mbvh8_slab_test': {f'b{axis}_{side}' for axis in 'xyz' for side in 'ab'},
        'mbvh8_slab_test_aa_cold': {name for axis in 'xyz' for name in
                                   (f'm_b{axis}', f'b{axis}_mn0', f'b{axis}_mx0',
                                    f'bn{axis}', f'bf{axis}')},
    },
    'shapes.ll': {'pbrt_shape_emitter_measure': {'j2'}},
}

# Do not turn a v4 FMA into an optional one (or two operations).
REQUIRED = {
    'cpu_math.ll': {'pm_fma': {'0'}},
    'texture_io.ll': {'pack16': {f'{prefix}{i}' for prefix in ('p', 'q') for i in range(4)}},
    'texture.ll': {'srgb_gain': {f'{prefix}{i}' for prefix in ('p', 'q') for i in range(5)}},
    'cpu_helpers.ll': {'pbrt_cpu_erfinv': {'radicand', 'denominator'} |
                       {f'{prefix}{i}' for prefix in ('m', 't') for i in range(8)}},
    'animated.ll': {'scene_matrix_product': {'sum'}},
    'lights.ll': {'pbrt_equal_area_sphere_to_square': {'p6', 'p5', 'p4', 'p3', 'p2', 'phi0'}},
    'bssrdf.ll': {
        'pbrt_sample_catmull_rom_2d': {'F_3', 'F_2', 'F_1', 'Fhat', 'f_2', 'f_1', 'fhat_l'},
        'pl2d_lookup2_iso': {'res'}, 'pl2d_lookup2_aniso': {'res'},
        'pl2d_lookup3_iso': {'res'}, 'pl2d_lookup3_aniso': {'res'},
        'pl2d_eval0': {'r0', 'r1', 'res'}, 'pl2d_eval2_pw': {'r0', 'r1', 'raw'},
        'pl2d_eval3_spec4_pw': {'r0', 'r1', 'val'},
        # Sample and Invert use the same v4 FMA on the recovered coordinate.
        'pl2d_sample2_pw': {'ri_mv', 'cvi0', 'cvi1', 'c0', 'c1', 'pdf_raw'},
        'pl2d_invert2_pw': {'c0', 'c1', 'pdf_raw'},
    },
    'bvh.ll': {'quantize_axis': {'s_top_f', 'q0_fma', 'q1_fma'},
               'tri8_edge': {'diff', 'err'}},
    'shapes_ext.ll': {'blp_det': {'det'}, 'blp_dop4': {'p1', 'err'}},
    'linalg_shims.ll': {'pbrt_dot_normal': {'err', 'sum', 'd'},
                        'pbrt_mat3_mul': {'first', 'second', 'sum'},
                        'matrix_add_product': {'prod_err'}, 'inverse3_cpu': {'det'}},
}


def required_sites(fp64):
    sites = REQUIRED.copy()
    sites['spectrum.ll'] = {
        'invert_color_matrix': {'det'},
        'pbrt_rgb_poly4_eval': {'t0', 'x'}, 'pbrt_rgb_sigmoid_poly_sample4': {'t0', 'x'},
    }
    sites['float_bits.ll'] = {f'pbrt_{op}_of_products': {'value', 'error'}
                              for op in ('sum', 'diff')}
    if not fp64:
        sites['media.ll'] = {'nvdb_world_to_index_vec3r': {'rx0', 'rx', 'ry0', 'ry', 'rz0', 'rz'}}
        sites['mlt.ll'] = {'pbrt_mlt_erf_inv': {'r'} | {f'tail{i}' for i in range(8)} |
                                          {f'middle{i}' for i in range(9)}}
    return sites


# LML may use a wider monotone lerp or contract vector dots. CPU v4 does not.
GENERIC_ROUNDING = re.compile(
    r'@lml_(?:(?:safe_|sampling_)?(?:a?(?:sin|cos|tan)h?|atan2|sincos|log(?:1p|2|4|10)?|'
    r'exp(?:2|4|m1)?|pow|erf(?:c|inv)?|cbrt|ldexp|fmod)(?:f|_f64)?|lerpf|lerp_f64|vec3_(?:dot|abs_dot|len_sq|len|normalize|face_forward)(?:_f32|_f64)?)\('
)


def check_contraction(root, *, fp64=False):
    errors = []
    files = [path for folder in ('lib', 'src') for path in (root / folder).rglob('*.ll')]
    sites = required_sites(fp64)
    for name in sites.keys() - {path.name for path in files}:
        errors.append(f'missing required module {name}')
    for path in sorted(files):
        name = path.name
        required = sites.get(name, {})
        missing = {(fn, var) for fn, results in required.items() for var in results}
        fn = None
        for number, line in enumerate(path.read_text().splitlines(), 1):
            code = line.partition(';')[0].strip()
            if code.startswith('define '):
                fn = code.split('@', 1)[1].split('(', 1)[0]
            if 'call ' not in code:
                continue
            if GENERIC_ROUNDING.search(code):
                errors.append(f'{name}:{number}: use the CPU rounding helper in {fn}')
            result = code.split('=', 1)[0].strip().lstrip('%')
            if '@llvm.fmuladd.' in code and result not in OPTIONAL.get(name, {}).get(fn, ()):
                errors.append(f'{name}:{number}: optional contraction in {fn} %{result}')
            if '@llvm.fma.' in code:
                if (fn, result) not in missing:
                    errors.append(f'{name}:{number}: unreviewed FMA in {fn} %{result}')
                missing.discard((fn, result))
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fp64-ir', type=Path, help='only check generated FP64 contraction sites')
    args = parser.parse_args()
    if args.fp64_ir:
        check_contraction(args.fp64_ir, fp64=True)
        print('PASS: generated FP64 contraction sites')
        raise SystemExit(0)
    check_renderer_fp()
    pins = {}
    with tempfile.TemporaryDirectory() as tmp:
        check(ROOT, pins, Path(tmp))
        for manifest in sorted(ROOT.glob('apps/*/lml.json')):
            check(manifest.parent, pins, Path(tmp))
