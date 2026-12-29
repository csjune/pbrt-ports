#!/usr/bin/env python3
"""Compare FP32 photon sums across worker counts, including dense deposits."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


# Diffuse floor and back wall, as in the small surface training scene. Use
# non-multiples of the chunk size to exercise the final partial block.
SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 0 1.6 -5  0 0.95 0.5  0 1 0
Camera "perspective" "float fov" 36
Sampler "sobol" "integer pixelsamples" {iterations}
Integrator "sppm" "integer photonsperiteration" {photons} "integer maxdepth" 6 "float radius" {radius}
WorldBegin
AttributeBegin
    AreaLightSource "diffuse" "rgb L" [12 10 8] "bool twosided" true
    Shape "trianglemesh" "point3 P" [-2 4 -1  1 4 -1  1 4 1  -2 4 1] "integer indices" [0 1 2  0 2 3]
AttributeEnd
Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]
Shape "trianglemesh" "point3 P" [-7 0 -4  7 0 -4  7 0 4  -7 0 4  -7 6 4  7 6 4]
    "integer indices" [0 2 1  0 3 2  3 4 5  3 5 2]
'''


def render(exe, root, threads, width=24, height=16, *, seed=0, allow_black=False, timeout=60, flags=()):
    src, dst = root / 'scene.pbrt', root / 'out.pfm'
    dst.unlink(missing_ok=True)
    cmd = ['dotnet', exe] if Path(exe).suffix.lower() == '.dll' else [exe]
    subprocess.run([*cmd, *flags, '--nthreads', str(threads), '--seed', str(seed), '--outfile', dst, src],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=timeout)
    return decode_pfm(dst.read_bytes(), width, height, allow_black=allow_black)


def decode_pfm(frame, width, height, *, allow_black=False):
    magic, size, scale, data = frame.split(b'\n', 3)
    if magic != b'PF' or size != f'{width} {height}'.encode('ascii') or float(scale) != -1:
        raise ValueError(f'Expected a {width}x{height} little-endian RGB PFM')
    if len(data) != width * height * 12:
        raise ValueError(f'Expected {width * height * 12} bytes of RGB, got {len(data)}')
    values = struct.unpack(f'<{3 * width * height}f', data)
    if not all(map(math.isfinite, values)) or (not allow_black and max(values) <= 0):
        raise ValueError('Invalid PFM image')
    return data


def check(exe, root):
    for photons, iterations, radius in [(8197, 12, 1), (1539, 4, 16)]:
        scene = SCENE.format(photons=photons, iterations=iterations, radius=radius)
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        reference = render(exe, root, 1)
        for threads in (2, 4, 4):
            data = render(exe, root, threads)
            if data != reference:
                count = sum(data[i:i+12] != reference[i:i+12] for i in range(0, len(data), 12))
                raise ValueError(f'{photons} photons, {threads} threads: {count} pixels differ')

    # SPPM is not BDPT: v4 does not multiply photon bounces by the
    # adjoint shading-normal correction. Tilt the vertex normals so this
    # distinction is visible (flat normals would give a factor of one).
    scene = SCENE.format(photons=4096, iterations=16, radius=0.75)
    normals = ' '.join(['0.8 0.6 0'] * 4 + ['0.8 0 -0.6'] * 2)
    (root / 'scene.pbrt').write_text(scene + f'    "normal N" [{normals}]\n', encoding='ascii')
    count = 3 * 24 * 16
    mean = math.fsum(math.fsum(struct.unpack(f'<{count}f', render(exe, root, 1, seed=i)))
                     for i in range(4)) / (4 * count)
    if not math.isclose(mean, 0.15981061, rel_tol=0.005):
        raise ValueError(f'v4 tilted-normal photon weight: {mean}')

    # v4 hashes every covered cell with Hash(Point3i) % NextPrime(nPixels).
    # There is no cell ID test in a bucket, so repeated entries count again.
    # Small grids make the previous deduplication and hash-size changes visible.
    for w, h, photons, radius, expected in [(2, 2, 1024, 1, 0.42607808),
                                             (8, 6, 2048, 1, 0.35638289),
                                             (8, 5, 2048, 0.04, 0.33177281)]:
        scene = SCENE.format(photons=photons, iterations=16, radius=radius)
        scene = scene.replace('xresolution" 24', f'xresolution" {w}')
        scene = scene.replace('yresolution" 16', f'yresolution" {h}')
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        frames = [render(exe, root, 1, w, h, seed=i) for i in range(4)]
        if frames[0] != render(exe, root, 4, w, h):
            raise ValueError(f'Unstable photon replay ({w}x{h})')
        count = 3 * w * h
        mean = math.fsum(math.fsum(struct.unpack(f'<{count}f', data))
                         for data in frames) / (4 * count)
        if not math.isclose(mean, expected, rel_tol=0.01):
            raise ValueError(f'v4 photon grid ({w}x{h}): {mean} vs {expected}')

    # Explicit left-to-right order draws lobe before direction at photon bounces.
    # The bottom centre (PFM starts at the bottom) is sensitive to the indirect
    # component. v4 and ports at 8 iterations give mean RGB 0.62877935 there.
    scene = SCENE.format(photons=1536, iterations=8, radius=1)
    src = root / 'scene.pbrt'
    src.write_text(scene, encoding='ascii')
    frame = render(exe, root, 1)
    tile = [v for y in range(4) for v in struct.unpack_from('<24f', frame, 12 * (24 * y + 8))]
    mean = sum(tile) / len(tile)
    if not math.isclose(mean, 0.62877935, rel_tol=0.01):
        raise ValueError(f'Photon stream or pass wavelength mismatch: {mean}')

    # The default budget is the cropped pixel count, not the full frame or
    # a minimum photon count. Verify the count matters on this scene too.
    crop = scene.replace('Film "rgb"', 'Film "rgb" "float cropwindow" [0.25 0.75 0.25 0.75]')
    arg = '"integer photonsperiteration" 1536'

    def budget(value):
        src.write_text(crop.replace(arg, value), encoding='ascii')
        return render(exe, root, 2, 12, 8)

    expected = budget('"integer photonsperiteration" 96')
    if expected != budget('') or expected == budget('"integer photonsperiteration" 384'):
        raise ValueError('Default photon count is not the crop area')

    # Camera and photon seeds independently default to the CLI seed. An
    # explicit parameter overrides only its stream, regardless of file order.
    def seeded(camera, photon, default, *, reverse=False, depth=6):
        text = scene.replace('"integer maxdepth" 6', f'"integer maxdepth" {depth}')
        for kind, value in [('Sampler "sobol"', camera), ('Integrator "sppm"', photon)]:
            if value is not None:
                text = text.replace(kind, f'{kind} "integer seed" {value}')
        if reverse:
            lines = text.splitlines(keepends=True)
            i = next(i for i, line in enumerate(lines) if line.startswith('Sampler '))
            j = next(i for i, line in enumerate(lines) if line.startswith('Integrator '))
            lines[i], lines[j] = lines[j], lines[i]
            text = ''.join(lines)
        src.write_text(text, encoding='ascii')
        return render(exe, root, 1, seed=default)

    separate = seeded(5, 7, 0)
    if separate != seeded(None, 7, 5) or separate != seeded(5, None, 7, reverse=True):
        raise ValueError('Sampler and photon seeds did not inherit independent defaults')
    if separate == seeded(5, 5, 0) or separate == seeded(7, 7, 0):
        raise ValueError('Explicit sampler or photon seed was ignored')
    # There is no photon contribution at depth one.
    if seeded(5, 7, 0, depth=1) != seeded(5, 0, 3, depth=1):
        raise ValueError('Photon/CLI seed changed the fixed camera stream')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        check(Path(sys.argv[1]).resolve(), Path(directory))
    print('PASS: SPPM FP32 repeatability, photon streams, crop budget and independent seeds')
