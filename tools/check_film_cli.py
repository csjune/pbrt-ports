#!/usr/bin/env python3
"""Film precision, EXR metadata and SPPM output checks shared across ports."""

import argparse
import math
from pathlib import Path
import struct
import subprocess
import tempfile

from check_sppm import command, decode_pfm, render


SCENE = '''Film "{kind}" "integer xresolution" 16 "integer yresolution" 12
LookAt 0 0 -4 0 0 0 0 1 0
Camera "perspective" "float fov" 38
Sampler "sobol" "integer pixelsamples" 2
Integrator "{integrator}" "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
Material "diffuse" "rgb reflectance" [0.3 0.5 0.8]
Shape "sphere" "float radius" 1
'''


def attributes(image):
    data = image.read_bytes()
    assert struct.unpack_from('<II', data) == (20000630, 2)
    attrs = {}
    offset = 8
    while data[offset]:
        end = data.index(0, offset)
        name = data[offset:end]
        size_at = data.index(0, end + 1) + 1
        if name in (b'worldToCamera', b'worldToNDC'):
            assert data[end + 1:size_at - 1] == b'm44f', name
            assert name not in attrs, name
        size, = struct.unpack_from('<I', data, size_at)
        offset = size_at + 4 + size
        attrs[name] = data[size_at+4:offset]
    return attrs


def check_camera_failures(renderer, root, cases, column):
    """Invalid Camera directives must fail at their original Include location."""
    src, inner = root / 'rejected.pbrt', root / 'camera-options.pbrt'
    dst = root / 'rejected.pfm'
    src.write_text('Film "rgb" "integer xresolution" 2 "integer yresolution" 2\n'
                   'Camera "perspective"\nInclude "camera-options.pbrt"\nWorldBegin\n',
                   encoding='ascii')
    location = f'camera-options.pbrt:3:{column}:'.encode()
    for i, (transform, camera, reason) in enumerate(cases):
        inner.write_text(f'# Declared in a nested file.\n{transform}\n  Camera {camera}\n',
                         encoding='ascii')
        dst.unlink(missing_ok=True)
        if i % 2:
            dst.write_bytes(b'unchanged')
        result = subprocess.run([renderer, '--nthreads', '1', '--outfile', dst, src],
                                cwd=root, capture_output=True, timeout=30)
        untouched = dst.is_file() and dst.read_bytes() == b'unchanged' if i % 2 else not dst.exists()
        if (result.returncode <= 0 or not untouched or location not in result.stderr
                or reason.encode() not in result.stderr.lower()):
            raise ValueError(f'{renderer} {transform} Camera {camera}: expected {reason} at the Camera directive '
                             f'without writing output, got {result.returncode}, {result.stderr[:256]!r}')


def check_camera_transforms(renderer, root, *, column):
    singular = 'Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]'
    # The first 4x4 is invertible but sends the camera origin to infinity.
    # The second has a finite origin and a singular linear block in its inverse.
    at_infinity = 'Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]'
    no_rotation = 'Transform [-1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]'
    bad = (
        'Scale 1 0 1', singular, at_infinity,
        'Rotate 17 1 2 3 Scale 0 1 1 Rotate 43 2 3 4',
        'Concat' + singular + ' CoordinateSystem "bad" Identity CoordSysTransform "bad"',
        'Rotate 32 0 0 0',
        'LookAt 0 0 0  0 0 0  0 1 0',
        'LookAt 0 0 0  0 0 1  0 0 0',
        'LookAt 0 0 0  0 0 1  0 0 -1',
        'LookAt 0 0 0  1 2 3  3 6 9',
        'Scale 1e32 1 1 ' * 10,
        'Scale 1e-32 1 1 ' * 10,
        'ActiveTransform EndTime Scale 1 0 1 ActiveTransform All',
        f'ActiveTransform StartTime {at_infinity} ActiveTransform All',
        f'ActiveTransform EndTime {no_rotation} ActiveTransform All',
    )
    cases = [(transform, '"perspective"', 'transform') for transform in bad]
    cases.append((singular, '"realistic"', 'transform'))
    check_camera_failures(renderer, root, cases, column)

    # Defer the error until WorldBegin. Replacing the camera must also reset
    # its diagnostic, and a later transform must not alter the saved camera.
    def frame(prefix, transform='Scale -1 1 1'):
        (root / 'scene.pbrt').write_text(f"""Film "rgb" "integer xresolution" 4 "integer yresolution" 4
Sampler "independent" "integer pixelsamples" 2
Integrator "path" "integer maxdepth" 0
{prefix}
Identity
{transform}
Camera "perspective"
Scale 1 0 1
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
""", encoding='ascii')
        return render(renderer, root, 1, 4, 4, flags=('--quiet',))

    replaced = '\n'.join(f'Identity\n{t}\nCamera "orthographic"' for t in bad)
    if frame(replaced) != frame(''):
        raise ValueError('A replaced camera changed the final frame')
    # The unscaled cross product of these nonparallel vectors underflows in FP32.
    frame('', 'LookAt 0 0 0  1e-18 0 0  1e-18 1e-28 0')


def check_camera_errors(renderer, root):
    (root / 'truncated.dat').write_text('50 5 1.5 30\n0 2 1.0\n', encoding='ascii')
    (root / 'malformed.dat').write_text('50 5 junk 1.5 30\n', encoding='ascii')
    cases = [
        ('', '"perspective" "float shutteropen" 1 "float shutterclose" 1', 'shutterclose'),
        ('', '"orthographic" "float shutterclose" -1', 'shutterclose'),
        ('', '"realistic"', 'lensfile'),
        ('', '"realistic" "string lensfile" ""', 'lensfile'),
        ('', '"realistic" "string lensfile" "absent.dat"', 'lensfile'),
        ('', '"realistic" "string lensfile" "truncated.dat"', 'lensfile'),
        ('', '"realistic" "string lensfile" "malformed.dat"', 'lensfile'),
    ]
    check_camera_failures(renderer, root, cases, 3)
    check_camera_transforms(renderer, root, column=3)


def check_camera_tools(imgtool, root, source, attrs):
    names = {b'worldToCamera': 'camera from world', b'worldToNDC': 'NDC from world'}

    def transforms(header):
        return {name: header[name] for name in names if name in header}

    expected = transforms(attrs)
    info = subprocess.check_output([imgtool, 'info', source], cwd=root, timeout=60, text=True)
    for name, label in names.items():
        rows = [line.split(': ', 1)[1] for line in info.splitlines()
                if line.strip().startswith(label + ': ')]
        assert len(rows) == int(name in expected), (label, rows)
        if rows:
            values = [float(v) for v in rows[0].replace('[', '').replace(']', '').split(',')]
            assert struct.pack('<16f', *values) == expected[name], (label, values)

    def write(command, *flags):
        out = root / (command + '.exr')
        out.unlink(missing_ok=True)
        subprocess.run([imgtool, command, *flags, '--outfile', out, source],
                       cwd=root, capture_output=True, timeout=60, check=True)
        return transforms(attributes(out))

    assert write('convert') == expected
    # Changing the projection invalidates NDC but retains the camera frame.
    expected.pop(b'worldToNDC', None)
    assert write('makeequiarea', '--resolution', '4') == expected


def check_crop_camera(attrs):
    # The crop is in full-film coordinates. It cannot move the camera or
    # rescale the projection derived from the 38-degree field of view.
    view = (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 1)
    assert struct.unpack('<16f', attrs[b'worldToCamera']) == view
    xy = .5 / math.tan(math.radians(19))
    depth = 1000 / (1000 - .01)
    z = (1 + depth) * .5
    ndc = (xy, 0, .5, 2, 0, xy, .5, 2, 0, 0, z, 4 * z - .005 * depth, 0, 0, 1, 4)
    projection = struct.unpack('<16f', attrs[b'worldToNDC'])
    assert all(math.isclose(a, b, rel_tol=2e-6, abs_tol=2e-6)
               for a, b in zip(projection, ndc)), projection


def check_pfm_precision(renderer, tmp, timeout=30):
    """PFM always stores full float values, even when the EXR default is HALF."""
    src = tmp / 'precision.pbrt'
    scene = '''Film "rgb" "integer xresolution" 1 "integer yresolution" 1 {options}
PixelFilter "box"
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
LightSource "infinite" "rgb L" [{level} {level} {level}]
'''

    def frame(level, settings, override):
        out = tmp / 'sample.pfm'
        out.unlink(missing_ok=True)
        filename = 'unused.exr' if override else out.name
        options = f'"string filename" "{filename}" {settings}'
        src.write_text(scene.format(level=level, options=options))
        flags = ['--outfile', out] if override else []
        subprocess.run([*command(renderer), '--quiet', '--nthreads', '1', '--seed', '0',
                        '--disable-pixel-jitter', '--disable-wavelength-jitter', *flags, src],
                       cwd=tmp, check=True, capture_output=True, timeout=timeout)
        return decode_pfm(out.read_bytes(), 1, 1)

    for level in (1, 100000):
        control = frame(level, '"bool savefp16" false', True)
        red, = struct.unpack_from('<f', control)
        if level == 1:
            # Make the fixture sensitive to rounding as well as saturation.
            assert 1 < red < 2 and red != struct.unpack('<e', struct.pack('<e', red))[0], red
        else:
            assert red > 65504, red
        for settings, override in (('', False), ('"bool savefp16" true', True)):
            image = frame(level, settings, override)
            assert image == control, (level, settings, struct.unpack('<3f', image),
                                      struct.unpack('<3f', control))


def check_spectral_sppm(renderer, tmp, require_location=False, timeout=30):
    # A dark scene need never reach the RGB conversion that fails on a
    # spectral film. Reject the combination independently of path contents.
    scene = tmp / 'spectral.pbrt'
    source = SCENE.format(kind='spectral', integrator='sppm')
    line = next(i for i, text in enumerate(source.splitlines(), 1) if text.startswith('Integrator '))
    for lighting in ('lit', 'dark'):
        out = tmp / f'spectral-{lighting}.exr'
        text = source if lighting == 'lit' else '\n'.join(
            row for row in source.splitlines() if not row.startswith('LightSource ')) + '\n'
        scene.write_text(text, encoding='ascii')
        out.unlink(missing_ok=True)
        result = subprocess.run([*command(renderer), '--nthreads', '1', '--outfile', out, scene],
                                cwd=tmp, capture_output=True, timeout=timeout)
        if (result.returncode != 1 or out.exists() or
                b'SPPM does not support spectral film' not in result.stderr or
                (require_location and f'{scene.name}:{line}:'.encode() not in result.stderr)):
            raise ValueError(f'{lighting} spectral SPPM: expected a scene error without output, '
                             f'got {result.returncode} and {result.stderr[-512:]!r}')


def check(renderer, tmp, imgtool=None, *, require_location=False):
    check_pfm_precision(renderer, tmp)
    check_spectral_sppm(renderer, tmp, require_location)
    scene = tmp / 'in.pbrt'
    expected = b''.join(c + b'\0' + struct.pack('<i4xii', 2, 1, 1)
                        for c in (b'B', b'G', b'R')) + b'\0'
    for kind in ('rgb', 'gbuffer'):
        out = tmp / (kind + '.exr')
        scene.write_text(SCENE.format(kind=kind, integrator='sppm'))
        result = subprocess.run([renderer, '--nthreads', '1', '--outfile', out, scene],
                                capture_output=True, timeout=30)
        assert result.returncode == 0, result
        assert attributes(out)[b'channels'] == expected, kind

    # Preserve absolute crop coordinates and use the actual illuminant white,
    # not the rounded D65 values commonly used by generic EXR encoders.
    scene.write_text('ColorSpace "rec2020"\n' + SCENE.format(
        kind='rgb', integrator='path').replace('Film "rgb"', 'Film "rgb" "integer pixelbounds" [2 11 1 7]'))
    out = tmp / 'crop.exr'
    subprocess.run([renderer, '--nthreads', '1', '--outfile', out, scene],
                   capture_output=True, timeout=30, check=True)
    attrs = attributes(out)
    assert struct.unpack('<4i', attrs[b'dataWindow']) == (2, 1, 10, 6)
    assert struct.unpack('<4i', attrs[b'displayWindow']) == (0, 0, 15, 11)
    xy = struct.unpack('<8f', attrs[b'chromaticities'])
    ref = (0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.31273, 0.32902)
    assert all(abs(x-y) < 6e-6 for x, y in zip(xy, ref)), xy
    seconds, = struct.unpack('<f', attrs[b'renderTimeSeconds'])
    assert math.isfinite(seconds) and seconds >= 0
    assert struct.unpack('<i', attrs[b'samplesPerPixel']) == (2,)
    check_crop_camera(attrs)
    if imgtool:
        check_camera_tools(imgtool, tmp, out, attrs)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderers', type=Path, nargs='+')
    parser.add_argument('--check-camera-errors', action='store_true',
                        help='Include shutter and lens diagnostics for ports with one-based columns')
    parser.add_argument('--transforms-only', action='store_true')
    parser.add_argument('--require-sppm-location', action='store_true',
                        help='require the Integrator line in the spectral SPPM diagnostic')
    parser.add_argument('--imgtool', type=Path, help='Check EXR transforms through info and conversions')
    args = parser.parse_args()
    for exe in args.renderers:
        with tempfile.TemporaryDirectory() as root:
            if args.check_camera_errors:
                check_camera_errors(exe.resolve(), Path(root))
            else:
                # v4, v4o, cpp and C# count columns from zero.
                check_camera_transforms(exe.resolve(), Path(root), column=2)
            if args.transforms_only:
                print('PASS: camera transforms:', exe)
                continue
            check(exe.resolve(), Path(root), args.imgtool.resolve() if args.imgtool else None,
                  require_location=args.require_sppm_location)
        print('PASS: PFM precision, SPPM output and RGB EXR metadata:', exe)
