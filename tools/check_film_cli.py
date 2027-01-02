#!/usr/bin/env python3
"""Film precision, EXR metadata, BDPT and SPPM output checks shared across ports."""

import argparse
import math
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import zlib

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


def scanlines(image, attrs, size):
    """Read the one ZIP scanline block used by these fixtures, including the raw fallback."""
    data = image.read_bytes()
    pos = 8
    for key, value in attrs.items():
        # Skip each name, type, size and value in header order.
        pos = data.index(0, pos + len(key) + 1) + 5 + len(value)
    offset, y, count = struct.unpack_from('<Qii', data, pos + 1)
    y0 = struct.unpack('<4i', attrs[b'dataWindow'])[1]
    if (data[pos] or offset != pos + 9 or y != y0 or count != len(data) - offset - 8
            or not 0 < count <= size):
        raise ValueError(f'{image.name}: invalid EXR chunk')
    payload = data[offset + 8:]
    if count == size:
        return payload
    decoder = zlib.decompressobj()
    decoded = bytearray(decoder.decompress(payload, size + 1))
    if not decoder.eof or decoder.unused_data or len(decoded) != size:
        raise ValueError(f'{image.name}: invalid EXR ZIP size')
    # Undo the biased delta predictor, then interleave the even and odd bytes.
    for i in range(1, size):
        decoded[i] = (decoded[i] + decoded[i - 1] - 128) & 255
    raw = bytearray(size)
    raw[::2], raw[1::2] = decoded[:size // 2], decoded[size // 2:]
    return raw


def check_rec2020(chromaticities):
    xy = struct.unpack('<8f', chromaticities)
    ref = (0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.31273, 0.32902)
    if not all(abs(x - y) < 6e-6 for x, y in zip(xy, ref)):
        raise ValueError(f'Wrong Rec. 2020 chromaticities: {xy}')


def bdpt_pixels(image, half):
    """Decode the 4-by-1 crop as planar B, G, R without a color conversion."""
    attrs = attributes(image)
    entry = struct.pack('<i4xii', 1 if half else 2, 1, 1)
    channels = b''.join(c + b'\0' + entry for c in (b'B', b'G', b'R')) + b'\0'
    expected = {b'channels': channels, b'compression': b'\x03',
                b'dataWindow': struct.pack('<4i', 1, 2, 4, 2),
                b'displayWindow': struct.pack('<4i', 0, 0, 5, 5)}
    for key, value in expected.items():
        if attrs.get(key) != value:
            raise ValueError(f'{image.name}: wrong {key.decode()}')
    fmt = struct.Struct('<12e' if half else '<12f')
    values = fmt.unpack(scanlines(image, attrs, fmt.size))
    if not all(map(math.isfinite, values)):
        raise ValueError(f'{image.name}: non-finite BDPT contribution')
    # The reference omits the optional attribute for the default sRGB space.
    return values, attrs.get(b'chromaticities')


def check_bdpt_films(renderer, root):
    """Each strategy writes a fixed filename, so isolate every invocation."""
    def run(name, source, half):
        work = root / name
        work.mkdir()
        src, dst = work / 'scene.pbrt', work / 'main.exr'
        src.write_text(source, encoding='ascii')
        result = subprocess.run([*command(renderer), '--nthreads', '1', '--outfile', dst, src],
                                cwd=work, capture_output=True, timeout=30)
        if result.returncode:
            raise ValueError(f'{name}: exit {result.returncode}, stderr={result.stderr[-512:]!r}')
        main, chroma = bdpt_pixels(dst, half)
        if not half:
            if chroma is None:
                raise ValueError('No chromaticities for the Rec. 2020 film')
            check_rec2020(chroma)

        def strategy(path):
            pixels, space = bdpt_pixels(work / path, half)
            if space != chroma:
                raise ValueError(f'{path}: strategy and main film color spaces differ')
            return pixels

        return main, strategy

    # At depth zero the only strategy has unit MIS weight. Camera samples
    # that miss the emitter still count towards the filter denominator.
    for option, kernel, edge in [('visualizeweights', 'box', 10),
                                 ('visualizestrategies', 'gaussian', 0)]:
        main, strategy = run(option, f'''
Film "rgb" "integer xresolution" 6 "integer yresolution" 6 "integer pixelbounds" [1 5 2 3]
PixelFilter "{kernel}" "float xradius" 1.25 "float yradius" 1.25
Camera "orthographic"
Sampler "sobol" "integer pixelsamples" 128
Integrator "bdpt" "integer maxdepth" 0 "bool {option}" true
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "trianglemesh" "point3 P" [-10 -10 2  {edge} -10 2  {edge} 10 2  -10 10 2]
    "integer indices" [0 2 1 0 3 2]
''', half=True)
        white, _, gray, black = main[4:8]  # green channel
        if white <= 0 or (edge == 0 and not (0 < gray < white and black == 0)):
            raise ValueError(f'{option}: unexpected emitter coverage {main[4:8]}')
        if strategy('bdpt_d00_s00_t02.exr') != main:
            raise ValueError(f'{option}: the single strategy differs from the main film')

    # At depth one, camera samples and light-to-camera splats reconstruct
    # the same weighted image even with a different ISO and color space.
    main, strategy = run('weighted', '''
ColorSpace "rec2020"
Film "rgb" "integer xresolution" 6 "integer yresolution" 6 "integer pixelbounds" [1 5 2 3]
    "bool savefp16" false "float iso" 240
PixelFilter "gaussian"
Camera "orthographic"
Sampler "sobol" "integer pixelsamples" 256
Integrator "bdpt" "integer maxdepth" 1 "bool visualizeweights" true
WorldBegin
LightSource "point" "point3 from" [0 0 0.5] "rgb I" [1 0.7 0.4]
Material "diffuse"
Shape "trianglemesh" "point3 P" [-1 -1 1  1 -1 1  1 1 1  -1 1 1]
    "integer indices" [0 2 1 0 3 2]
''', half=False)
    direct = strategy('bdpt_d01_s01_t02.exr')
    splats = strategy('bdpt_d01_s02_t01.exr')
    if direct[5] <= 0 or splats[5] <= 0:  # second pixel, green channel
        raise ValueError('BDPT needs both direct lighting and camera splats')
    for i, value in enumerate(main):
        if abs(direct[i] + splats[i] - value) > 1e-6 * max(1, abs(value)):
            raise ValueError(f'BDPT channel value {i}: {direct[i]} + {splats[i]} != {value}')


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


def check_output_failures(renderer, tmp, *, extra_formats=False):
    """Require a diagnostic and a failed exit for open and delayed write errors."""
    scene = tmp / 'output.pbrt'
    template = '''Film "{film}" "integer xresolution" 2 "integer yresolution" 2
PixelFilter "box"
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator {integrator}
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''
    check_full = Path('/dev/full').is_char_device()
    environment = dict(os.environ)
    environment.pop('SPPM_RADIUS', None)
    retries = 0

    def validate_retry(target):
        # Check the requested dimensions and the format-specific end markers.
        data = target.read_bytes()
        size = struct.pack('>II', 2, 2)
        if target.suffix == '.pfm':
            decode_pfm(data, 2, 2)
        elif target.suffix == '.exr':
            attrs = attributes(target)
            if attrs.get(b'dataWindow') != struct.pack('<4i', 0, 0, 1, 1):
                raise ValueError(f'{target.name}: wrong EXR dimensions')
        elif target.suffix == '.png':
            if (not data.startswith(b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR' + size) or
                    not data.endswith(b'IEND\xaeB\x60\x82')):
                raise ValueError(f'{target.name}: invalid PNG retry')
        elif target.suffix == '.qoi':
            if not data.startswith(b'qoif' + size) or not data.endswith(bytes(7) + b'\x01'):
                raise ValueError(f'{target.name}: invalid QOI retry')

    def probe(name, integrator, *, film='rgb', flags=(), auxiliary=None):
        nonlocal retries
        scene.write_text(template.format(film=film, integrator=integrator), encoding='ascii')
        output = tmp / name
        target = tmp / auxiliary if auxiliary else output
        env = {**environment, 'SPPM_RADIUS': '1'} if auxiliary == 'sppm_radius.png' else environment
        label = f'{integrator}, {flags}, {target.name}'
        args = [*command(renderer), '--quiet', '--nthreads', '1', *flags, '--outfile', output, scene]

        def run():
            return subprocess.run(args, cwd=tmp, capture_output=True, timeout=30, env=env)

        def expect_error():
            result = run()
            # Some writers put the filename before the failed operation,
            # others quote it after. In both cases require a reason as well.
            lines = result.stderr.decode(errors='replace').splitlines()
            filename = re.escape(target.name)
            diagnostic = (rf'(?:{filename}: unable to write image|'
                          rf'failed to write (?:output )?image .*{filename}["\']?): \S')
            if (not 0 < result.returncode < 128 or
                    not any(re.search(diagnostic, line, re.I) for line in lines)):
                raise ValueError(f'{label}: expected an image write error with filename and cause, '
                                 f'got exit {result.returncode} and {result.stderr[-512:]!r}')

        target.mkdir()
        marker = target / 'keep'
        marker.write_bytes(b'untouched')
        expect_error()
        if marker.read_bytes() != b'untouched':
            raise ValueError(f'{label}: changed an existing directory')
        marker.unlink()
        target.rmdir()
        if check_full:
            target.symlink_to('/dev/full')
            expect_error()
            if not target.is_symlink():
                raise ValueError(f'{label}: replaced the output symlink')
            target.unlink()

        result = run()
        if result.returncode or not target.is_file():
            raise ValueError(f'{label}: retry failed, exit {result.returncode}, {result.stderr[-512:]!r}')
        validate_retry(target)
        retries += 1

    path = '"path" "integer maxdepth" 1'
    sppm = '"sppm" "integer maxdepth" 1 "integer photonsperiteration" 4'
    probe('cpu.pfm', path)
    probe('cpu.exr', path)
    probe('wavefront.pfm', path, flags=('--wavefront',))
    probe('sppm.pfm', sppm)
    for kind in ('gbuffer', 'spectral'):
        probe(kind + '.exr', path, film=kind)
    probe('mlt.pfm', '"mlt" "integer maxdepth" 0 "integer chains" 2 '
                     '"integer bootstrapsamples" 32 "integer mutationsperpixel" 4')
    probe('bdpt.exr', '"bdpt" "integer maxdepth" 0 "bool visualizeweights" true',
          auxiliary='bdpt_d00_s00_t02.exr')
    probe('curve.txt', '"function" "string imagefilename" "function.png"', auxiliary='function.png')
    if extra_formats:
        probe('cpu.png', path)
        probe('cpu.qoi', path)
        probe('radius.pfm', sppm, auxiliary='sppm_radius.png')
    print(f'PASS: {retries * (1 + check_full)} output failures and {retries} successful retries:', renderer)


def check(renderer, tmp, imgtool=None, *, require_location=False, extra_formats=False):
    check_output_failures(renderer, tmp, extra_formats=extra_formats)
    check_pfm_precision(renderer, tmp)
    check_bdpt_films(renderer, tmp)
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
    check_rec2020(attrs[b'chromaticities'])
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
    parser.add_argument('--extra-formats', action='store_true',
                        help='Check PNG and QOI film writes and the optional SPPM radius map')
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
                  require_location=args.require_sppm_location, extra_formats=args.extra_formats)
        print('PASS: final writes, PFM precision, BDPT films, SPPM output and RGB EXR metadata:', exe)
