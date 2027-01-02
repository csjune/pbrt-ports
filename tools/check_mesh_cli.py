#!/usr/bin/env python3
"""Check mesh input errors, deep traversal, compaction and bilinear sampling maps."""

import argparse
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile

from check_sppm import decode_pfm
from render_cases import ptex_faces, ptex_ply


SCENE = Path(__file__).resolve().parents[1] / 'll/tests/data/compact-meshes.pbrt'
ON, OFF = '--compact-meshes', '--no-compact-meshes'
PENTAGON = '5 7 8 9 10 11 0'


def absolute_command(command):
    # Isolate default outputs and --toply side effects. CI may pass a relative
    # renderer path or a dotnet command with a relative DLL argument.
    return [Path(arg).absolute() if Path(arg).is_file() else arg for arg in command]


def check_toply(command, root):
    """An invalid last face must not create or overwrite a PLY file."""
    command = absolute_command(command)
    scene = root / 'convert.pbrt'
    mesh = root / 'probe_00001.ply'

    def convert(last):
        # With more than 500 indices the formatter exports a separate PLY.
        faces = '0 1 2 ' * 166 + f'0 1 {last}'
        scene.write_text('WorldBegin\nShape "trianglemesh" "point3 P" [0 0 0 1 0 0 0 1 0] '
                         f'"integer indices" [{faces}]\n', encoding='ascii')
        return subprocess.run([*command, '--toply', scene], env={**os.environ, 'PLY_PREFIX': 'probe'},
                              cwd=root, capture_output=True, timeout=30)

    for last in (-1, 3):
        if last == 3:
            mesh.write_bytes(b'previous mesh')
        before = set(root.glob('*.ply'))
        result = convert(last)
        if (not 0 < result.returncode < 128 or b'convert.pbrt:2:' not in result.stderr or
                b'index' not in result.stderr.lower() or b'probe_00001.ply' in result.stdout or
                set(root.glob('*.ply')) != before or (last == 3 and mesh.read_bytes() != b'previous mesh')):
            raise AssertionError(f'--toply index {last}: exit {result.returncode}, {result.stderr[-512:]!r}')
    mesh.unlink()
    result = convert(2)
    if (result.returncode or b'probe_00001.ply' not in result.stdout or not mesh.is_file() or
            b'element face 167' not in mesh.read_bytes()):
        raise AssertionError(f'--toply valid mesh: exit {result.returncode}, {result.stderr[-512:]!r}')


def check_ply_inputs(command, root):
    """An absent shape must never yield a successful, incomplete render."""
    root = root.resolve()
    command = absolute_command(command)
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

    def run(*args, preserve=False):
        image.unlink(missing_ok=True)
        if preserve:
            image.write_bytes(b'previous render')
        before = set(root.iterdir())
        result = subprocess.run([*command, '--quiet', '--nthreads', '2', *args, scene],
                                cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                encoding='utf-8', errors='replace', timeout=30)
        written = set(root.iterdir()) - before
        if written:
            raise AssertionError(f'{args}: unexpected files {sorted(written)}')
        if preserve and (not image.is_file() or image.read_bytes() != b'previous render'):
            raise AssertionError(f'{args}: failed input changed the existing output')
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
        result = run('--outfile', image, preserve=label in ('included shape', 'area light'))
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


def render_probe(command, scene, text, size, threads=1, *, allow_black=False):
    """Render a fixed set of rays without reusing any previous output."""
    scene.write_text(text, encoding='ascii')
    image = scene.with_suffix('.pfm')
    image.unlink(missing_ok=True)
    result = subprocess.run([*command, '--quiet', '--nthreads', str(threads), '--disable-pixel-jitter',
                             '--disable-wavelength-jitter', '--outfile', image, scene],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            encoding='utf-8', errors='replace', timeout=30)
    if result.returncode or not image.is_file():
        raise AssertionError(f'{scene.name}: expected a successful render, got exit {result.returncode}\n'
                             f'{result.stdout[-512:]}')
    return decode_pfm(image.read_bytes(), *size, allow_black=allow_black)


def check_deep_traversal(command, root):
    """Only the deferred face emits. Dropping it turns a bright pixel black."""
    def render(text):
        return render_probe(command, root / 'pending-hit.pbrt', text, (1, 1))

    for kd in (False, True):
        # Look down the long branch before testing its oldest pending sibling.
        # Middle splits isolate the largest z. Tied kd costs pick the smallest.
        camera = '81  .5 .5 0' if kd else '0  .5 .5 1'
        accelerator = ('"kdtree" "integer intersectcost" 0 "integer traversalcost" 0 '
                       '"integer maxdepth" 75' if kd else
                       '"bvh" "string splitmethod" "middle" "integer maxnodeprims" 1')
        base = f'''Option "rendercoordsys" "world"
Film "rgb" "integer xresolution" 1 "integer yresolution" 1
PixelFilter "box"
LookAt .5 .5 {camera}  0 1 0
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
Accelerator {accelerator}
WorldBegin
AttributeBegin
    AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
    Shape "trianglemesh" "point3 P" [1 1 1  1 -1 1  -1 1 1] "integer indices" [0 1 2]
AttributeEnd
'''
        # Same x/y bounds, opposite half of the square. None of these is a hit.
        layers = [i + 1 if kd else .4375 ** i for i in range(1, 80)]
        points = ' '.join(f'-1 -1 {z}  1 -1 {z}  -1 1 {z}' for z in layers)
        indices = ' '.join(map(str, range(3 * len(layers))))
        mesh = f'Shape "trianglemesh" "point3 P" [{points}] "integer indices" [{indices}]\n'
        if render(base) != render(base + mesh):
            raise AssertionError(f'{accelerator}: deferred emitter changed behind missed triangles')


def check_displacement_normals(command, root):
    """Moving the plane along +z should expose all nine samples of a disk."""
    # 128 x 128 pairs reach the parallel normal reduction threshold. Leave
    # normals unspecified so the displacement needs all three components.
    n = 128
    lines = ['ply', 'format ascii 1.0', f'element vertex {(n + 1) ** 2}',
             'property float x', 'property float y', 'property float z',
             'property float u', 'property float v', f'element face {2 * n * n}',
             'property list uchar int vertex_indices', 'end_header']
    for j in range(n + 1):
        for i in range(n + 1):
            u, v = i / n, j / n
            lines.append(f'{4 * u - 2} {4 * v - 2} 0 {u} {v}')
    for j in range(n):
        for i in range(n):
            a = j * (n + 1) + i
            b = a + n + 1
            lines.extend([f'3 {a} {a + 1} {b + 1}', f'3 {a} {b + 1} {b}'])
    (root / 'grid.ply').write_text('\n'.join(lines) + '\n', encoding='ascii')

    for height in (0, 0.5):
        text = f'''Film "rgb" "integer xresolution" 3 "integer yresolution" 3
PixelFilter "box"
LookAt 0.007 0.011 -4  0.007 0.011 0  0 1 0
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
Texture "height" "float" "constant" "float value" {height}
Shape "plymesh" "string filename" "grid.ply" "texture displacement" "height" "float edgelength" 1
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "disk" "float height" 0.25 "float radius" 4
'''
        scene = root / 'displace.pbrt'
        # The disk lies between the original and displaced positions.
        rgb = render_probe(command, scene, text, (3, 3), 4, allow_black=True)
        visible = sum(max(pixel) > 0 for pixel in struct.iter_unpack('<3f', rgb))
        if visible != (9 if height else 0):
            raise AssertionError(f'displacement {height}: saw {visible}/9 disk samples')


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


def check(command, *, inputs_only=False, toply=False):
    # PFM contains float RGB without variable EXR metadata such as render time.
    with tempfile.TemporaryDirectory() as tmp:
        if toply:
            check_toply(command, Path(tmp).resolve())
        check_ply_inputs(command, Path(tmp))
        check_deep_traversal(command, Path(tmp))
        check_displacement_normals(command, Path(tmp))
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--inputs-only', action='store_true')
    parser.add_argument('--check-toply', action='store_true')
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if not args.command:
        parser.error('provide a renderer command')
    check(args.command, inputs_only=args.inputs_only, toply=args.check_toply)
