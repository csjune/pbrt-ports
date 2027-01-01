"""Check scene translations against an independent view of the original grid."""

import gzip
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_render_parity import check_mask, difference
from check_sppm import command, render


def grid():
    # Two right triangles per cell. 600 indices exceeds the threshold for
    # v4's --toply, and every vertex survives the PLY float format exactly.
    vertices = '  '.join(f'{x / 4:g} {y / 4:g} 2' for y in range(-5, 6) for x in range(-5, 6))
    offsets = (11 * y + x for y in range(10) for x in range(10))
    indices = '  '.join(f'{i} {i+11} {i+12}  {i} {i+12} {i+1}' for i in offsets)
    return f'''Film    "rgb" "integer xresolution" 32 "integer yresolution" 24
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-2 2 -1.5 1.5]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "point" "point3 from" [0 0 0] "rgb I" [8 8 8]
Material "diffuse" "rgb reflectance" [0.25 0.5 0.75]
Shape "trianglemesh" "point3 P" [{vertices}] "integer indices" [{indices}]
'''


def convert(renderer, timeout):
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / 'scene.pbrt'
        original = grid()
        flags = ('--quiet', '--disable-pixel-jitter', '--disable-wavelength-jitter')

        def frame(text):
            source.write_text(text, encoding='utf-8')
            return render(renderer, root, 1, 32, 24, flags=flags, timeout=timeout)

        reference = frame(original)
        # Four samples per cell, one strictly inside each of its triangles.
        # One center sample per cell would lie on the shared diagonal.
        check_mask(reference, '0' * 64 + ('0' * 6 + '1' * 20 + '0' * 6) * 20 + '0' * 64)

        def check(mode, text):
            mismatch = difference(reference, frame(text), 32, 24)
            if mismatch:
                raise ValueError(f'{mode}: {mismatch}')

        header, world = original.split('WorldBegin\n')
        (root / 'grid.pbrt.gz').write_bytes(gzip.compress(world.encode('ascii'), mtime=0))
        check('gzip', header + 'WorldBegin\nInclude "grid.pbrt.gz"\n')
        # Let each port choose its mesh name inside the temporary directory.
        env = dict(os.environ)
        env.pop('PLY_PREFIX', None)
        for flag in ('--format', '--upgrade', '--toply'):
            text = original
            if flag == '--upgrade':
                text = text.replace('"diffuse" "rgb reflectance"', '"matte" "rgb Kd"') + 'WorldEnd\n'
            source.write_text(text, encoding='ascii')
            proc = subprocess.run([*command(renderer), '--quiet', '--nthreads', '1', flag, source],
                                  cwd=root, env=env, timeout=timeout, capture_output=True)
            if proc.returncode or not proc.stdout:
                raise ValueError(f'{flag}: exit {proc.returncode}, stderr={proc.stderr[-512:]!r}')
            result = proc.stdout.decode('utf-8')
            if flag == '--format' and original.strip() in result:
                raise ValueError('Formatter left input unchanged')
            if flag == '--upgrade' and ('"rgb reflectance"' not in result or '"matte"' in result
                                         or 'WorldEnd' in result):
                raise ValueError('Incomplete v3 material upgrade')
            if flag == '--toply':
                files = list(root.glob('*.ply'))
                if len(files) != 1 or '"plymesh"' not in result or files[0].name not in result:
                    raise ValueError('Expected one external PLY mesh')
                with files[0].open('rb') as ply:
                    header, end, _ = ply.read(4096).partition(b'end_header')
                faces = [row.split() for row in header.splitlines() if row.split()[:2] == [b'element', b'face']]
                if not end or faces != [[b'element', b'face', b'200']]:
                    raise ValueError('Expected a PLY header with 200 faces')
            check(flag, result)
        return dict(rgb_sha256=sha256(reference).hexdigest(), hits=400, triangles=200)
