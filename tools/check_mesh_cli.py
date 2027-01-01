#!/usr/bin/env python3
"""Check PLY input errors, mesh compaction and bilinear sampling maps in CI."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

from check_sppm import decode_pfm
from render_cases import ptex_faces, ptex_ply


SCENE = Path(__file__).resolve().parents[1] / 'll/tests/data/compact-meshes.pbrt'
ON, OFF = '--compact-meshes', '--no-compact-meshes'
PENTAGON = '5 7 8 9 10 11 0'


def check_ply_inputs(command, root):
    """An absent shape must never yield a successful, incomplete render."""
    # Isolate default outputs and --toply side effects. CI may pass a relative
    # renderer path or a dotnet command with a relative DLL argument.
    root = root.resolve()
    command = [Path(arg).absolute() if Path(arg).is_file() else arg for arg in command]
    base = '''Film "rgb" "integer xresolution" 2 "integer yresolution" 2
Camera "perspective"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''
    mesh = 'Shape "plymesh" "string filename" "{}"\n'
    missing = mesh.format('missing.ply')
    scene = root / 'mesh-input.pbrt'
    image = root / 'mesh-input.pfm'
    (root / 'piece.pbrt').write_text(missing, encoding='ascii')
    (root / 'broken.ply').write_bytes(b'not a PLY file\n')
    (root / 'empty.ply').write_text(ptex_ply([]), encoding='ascii')
    (root / 'unsupported.ply').write_text(ptex_ply([PENTAGON], foreground=True), encoding='ascii')

    def run(*args):
        image.unlink(missing_ok=True)
        before = set(root.iterdir())
        result = subprocess.run([*command, '--quiet', '--nthreads', '2', *args, scene],
                                cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                encoding='utf-8', errors='replace', timeout=30)
        written = set(root.iterdir()) - before
        if written:
            raise AssertionError(f'{args}: unexpected files {sorted(written)}')
        return result

    for label, diagnostic, body in [
            ('missing', 'missing.ply', missing),
            ('unreadable header', 'broken.ply', mesh.format('broken.ply')),
            ('no faces', 'empty.ply', mesh.format('empty.ply')),
            # v4 reads the file and then reports an empty plymesh at the Shape.
            ('no usable faces', 'ply', mesh.format('unsupported.ply')),
            ('empty emitter', 'ply', 'AreaLightSource "diffuse"\n' + mesh.format('unsupported.ply')),
            ('area light', 'missing.ply', 'AreaLightSource "diffuse"\n' + missing),
            ('included shape', 'missing.ply', 'Include "piece.pbrt"\n'),
            ('shared mesh', 'missing.ply', missing * 2)]:
        scene.write_text(base + body, encoding='ascii')
        result = run('--outfile', image)
        if not 0 < result.returncode < 128 or diagnostic not in result.stderr.lower():
            raise AssertionError(f'{label}: expected a diagnostic containing {diagnostic} and no image, '
                                 f'got exit {result.returncode}\n{result.stderr[-512:]}')

    # Editing commands preserve the reference without loading the mesh.
    scene.write_text(base + missing, encoding='ascii')
    for flag in ('--format', '--toply', '--upgrade'):
        result = run(flag)
        if result.returncode or 'missing.ply' not in result.stdout:
            raise AssertionError(f'{flag}: expected the original mesh reference\n'
                                 f'{result.stderr[-512:]}')


def check_filtered_faces(command, root):
    """Skipped polygons must neither occlude the scene nor shift its Ptex IDs."""
    image = root / 'faces.pfm'
    scene = root / 'faces.pbrt'
    for case in ptex_faces():
        if not case.name.startswith('ptex/ply/'):
            continue
        files = dict(case.files)
        (root / 'faces.ptx').write_bytes(files['faces.ptx'])
        scene.write_text(case.text, encoding='ascii')

        def render(mesh):
            (root / 'mixed.ply').write_text(mesh, encoding='ascii')
            image.unlink(missing_ok=True)
            result = subprocess.run([*command, '--quiet', '--nthreads', '1', *case.flags,
                                     '--outfile', image, scene], stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, encoding='utf-8', errors='replace',
                                    timeout=30)
            if result.returncode or not image.is_file():
                raise AssertionError(f'{case.name}: expected a successful render\n{result.stdout[-512:]}')
            return decode_pfm(image.read_bytes(), *case.size)

        baseline = render(files['mixed.ply'])
        faces = files['mixed.ply'].splitlines()[-2:]
        mixed = ptex_ply([PENTAGON, *faces], foreground=True)
        if render(mixed) != baseline:
            raise AssertionError(f'{case.name}: a skipped pentagon changed the image')
        if render(files['swapped.ply']) == baseline:
            raise AssertionError(f'{case.name}: the visible face indices had no effect')


def check_patch_images(command, root):
    scene = root / 'patch.pbrt'
    image = root / 'patch.pfm'
    base = '''Film "rgb" "integer xresolution" 2 "integer yresolution" 2
Camera "perspective"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "bilinearmesh" "point3 P" [-5 -5 2  5 -5 2  -5 5 2  5 5 2]
    "integer indices" [0 1 2 3]
'''
    (root / 'broken.pfm').write_bytes(b'invalid PFM\n')

    def run(params):
        image.unlink(missing_ok=True)
        scene.write_text(base + params + '\n', encoding='ascii')
        return subprocess.run([*command, '--nthreads', '1', '--outfile', image, scene],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              encoding='utf-8', errors='replace', timeout=30)

    for name in ('missing.pfm', 'broken.pfm'):
        result = run(f'    "string emissionfilename" "{name}"')
        if result.returncode <= 0 or image.exists() or name not in result.stdout:
            raise AssertionError(f'{name}: expected a file error and no image, '
                                 f'got exit {result.returncode}\n{result.stdout[-512:]}')

    # Explicit UVs disable the distribution. The missing file must never be opened.
    uv = '    "point2 uv" [0 0  1 0  0 1  1 1]'
    reference = None
    for params in (uv, uv + ' "string emissionfilename" "missing.pfm"'):
        result = run(params)
        if result.returncode or not image.is_file():
            raise AssertionError(f'{params}: expected a successful render\n{result.stdout[-512:]}')
        frame = decode_pfm(image.read_bytes(), 2, 2)
        if reference is not None and frame != reference:
            raise AssertionError('An unused distribution changed the UV-mapped patch')
        reference = frame


def check(command, *, inputs_only=False):
    # PFM contains float RGB without variable EXR metadata such as render time.
    with tempfile.TemporaryDirectory() as tmp:
        check_ply_inputs(command, Path(tmp))
        check_filtered_faces(command, Path(tmp))
        check_patch_images(command, Path(tmp))
        if inputs_only:
            return
        reference = None
        for i, (flags, expected) in enumerate([
            ([], 'on'), ([OFF], 'off'), ([ON], 'on'), ([ON, OFF], 'off'), ([OFF, ON], 'on'),
        ]):
            image = Path(tmp) / f'{i}.pfm'
            result = subprocess.run([*command, '--nthreads', '1', '--stats', '--seed', '31',
                                     *flags, '--outfile', image, SCENE], stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, encoding='utf-8',
                                    errors='replace', timeout=60)
            if result.returncode or f'Mesh compaction option: {expected}' not in result.stdout:
                raise AssertionError(f'{flags}: expected {expected}\n{result.stdout}')
            magic, size, scale, rgb = image.read_bytes().split(b'\n', 3)
            if magic != b'PF' or size != b'48 48' or float(scale) != -1 or len(rgb) != 48 * 48 * 12:
                raise AssertionError(f'{flags}: invalid RGB PFM')
            if not all(math.isfinite(v) for v, in struct.iter_unpack('<f', rgb)):
                raise AssertionError(f'{flags}: non-finite RGB')
            if reference is None:
                reference = rgb
            elif rgb != reference:
                raise AssertionError(f'{flags}: RGB changed from the default render')


if __name__ == '__main__':
    inputs_only = sys.argv[1:2] == ['--inputs-only']
    command = sys.argv[2:] if inputs_only else sys.argv[1:]
    if not command:
        sys.exit('usage: check_mesh_cli.py [--inputs-only] <renderer command...>')
    check(command, inputs_only=inputs_only)
