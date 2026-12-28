"""Portable camera motion checks using analytic shutter and endpoint controls."""

import math
from pathlib import Path
import struct
import subprocess
import tempfile

from check_cli_flags import read_pfm
from check_film_cli import attributes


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
    if b'worldToNDC' in expected:
        # Changing the projection invalidates NDC but retains the camera frame.
        assert write('makeequiarea', '--resolution', '4') == {
            b'worldToCamera': expected[b'worldToCamera']}


def check_camera_attributes(renderer, root, imgtool):
    # The shutter opens a quarter of the way through a four-unit move.
    # EXR keeps the view at that instant even in the moving camera frame.
    view = (1, 0, 0, -1, 0, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 1)
    ortho = (.5, 0, 0, 0, 0, .5, 0, .5, 0, 0, .5, 2.5, 0, 0, 0, 1)
    depth = 1000 / (1000 - .01)
    z = (depth + 1) / 2
    persp = (.5, 0, .5, 1.5, 0, .5, .5, 2, 0, 0, z, 4 * z - .005 * depth, 0, 0, 1, 4)
    src = root / 'attributes.pbrt'
    dst = root / 'attributes.exr'

    for film, camera, frame, flags, ndc in (
            ('rgb', 'perspective', 'cameraworld', (), persp),
            ('gbuffer', 'orthographic', 'camera', (), ortho),
            ('spectral', 'perspective', 'world', (), persp),
            ('rgb', 'spherical', 'camera', ('--wavefront',), None)):
        src.write_text(f'''Film "{film}" "integer xresolution" 8 "integer yresolution" 4
TransformTimes 1 3
ActiveTransform StartTime
Translate 0 0 4
ActiveTransform EndTime
Translate -4 0 4
ActiveTransform All
Camera "{camera}" "float shutteropen" 1.5 "float shutterclose" 2.75
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "infinite"
Shape "sphere"
''', encoding='ascii')
        dst.unlink(missing_ok=True)
        subprocess.run([renderer, '--quiet', '--nthreads', '1', '--render-coord-sys', frame,
                        *flags, '--outfile', dst, src],
                       cwd=root, capture_output=True, timeout=60, check=True)
        attrs = attributes(dst)
        for name, expected in ((b'worldToCamera', view), (b'worldToNDC', ndc)):
            if expected is None:
                assert name not in attrs, (film, camera, name)
                continue
            values = struct.unpack('<16f', attrs[name])
            assert all(math.isclose(a, b, rel_tol=2e-6, abs_tol=2e-6)
                       for a, b in zip(values, expected)), (film, camera, name, values)
        if film == 'rgb':
            check_camera_tools(imgtool, root, dst, attrs)


def check_motion(renderer: Path, imgtool: Path):
    # The sphere is directly visible. Its image needs neither indirect light
    # nor a particular light sampler. Normalizing removes exposure differences.
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        check_camera_attributes(renderer, root, imgtool)
        src = root / 'camera.pbrt'
        out = root / 'frame.pfm'

        def render(camera, begin, end, shutter, *, flags, space):
            motion = f"""ActiveTransform StartTime
{begin}
ActiveTransform EndTime
{end}
ActiveTransform All""" if end else begin
            extra = '"float fov" 40' if camera == 'perspective' else ''
            src.write_text(f"""Film "rgb" "bool savefp16" false "integer xresolution" 40 "integer yresolution" 24
PixelFilter "box"
TransformTimes 1 3
{motion}
Camera "{camera}" {extra} "float shutteropen" {shutter[0]} "float shutterclose" {shutter[1]}
Sampler "halton" "integer pixelsamples" 32
Integrator "path" "integer maxdepth" 1
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "sphere" "float radius" 0.35
""", encoding='ascii')
            out.unlink(missing_ok=True)
            command = [renderer, '--nthreads', '1', '--quiet',
                       '--disable-wavelength-jitter', '--render-coord-sys', space,
                       *flags, '--outfile', out, src]
            result = subprocess.run(command, cwd=root, capture_output=True, timeout=60)
            assert result.returncode == 0, (command, result.stderr[:500])
            w, h, rgb = read_pfm(out)
            assert (w, h) == (40, 24) and all(map(math.isfinite, rgb))
            intensity = [sum(rgb[i:i+3]) for i in range(0, len(rgb), 3)]
            total = sum(intensity)
            assert total > 0
            return [v / total for v in intensity]

        def center(weights):
            return sum((i % 40) * p for i, p in enumerate(weights))

        def sweep(camera, start, end, *, space='cameraworld', flags=()):
            def frame(a, b, times):
                return render(camera, a, b, times, space=space, flags=flags)

            fixed_a = frame(start, None, (0, 1))
            fixed_b = frame(end, None, (3, 4))
            before = frame(start, end, (0, 1))
            after = frame(start, end, (3, 4))
            full = frame(start, end, (1, 3))
            early = frame(start, end, (1, 2))
            late = frame(start, end, (2, 3))
            equal = frame(start, start, (1, 3))
            # v4 consumes the same samples but fixes the shutter at its
            # midpoint when pixel jitter is disabled.
            frozen = render(camera, start, end, (1, 3), space=space,
                            flags=(*flags, '--disable-pixel-jitter'))
            a, b = center(fixed_a), center(fixed_b)
            case = (camera, space, flags)
            assert abs(a - b) > 8, (case, a, b)
            for fixed, endpoint in ((fixed_a, before), (fixed_b, after), (fixed_a, equal)):
                error = sum(abs(x - y) for x, y in zip(fixed, endpoint))
                assert error < 1e-3, (case, 'endpoint error', error)
            for t, frame_weights in ((0.25, early), (0.5, full), (0.75, late)):
                expected = (1 - t) * a + t * b
                assert abs(center(frame_weights) - expected) < 1, (case, t, center(frame_weights), expected)
            assert abs(center(frozen) - (a + b) / 2) < 1, (case, 'midpoint')
            assert max(full) < 0.8 * min(max(before), max(after), max(frozen)), (case, 'no blur')

        left = 'LookAt -0.75 0 -4  -0.75 0 0  0 1 0'
        right = 'LookAt 0.75 0 -4  0.75 0 0  0 1 0'
        sweep('perspective', left, right)
        sweep('orthographic', left, right, space='world')
        sweep('perspective', 'LookAt 0 0 -4  -1 0 0  0 1 0',
              'LookAt 0 0 -4  1 0 0  0 1 0', space='camera', flags=('--wavefront',))
    print('PASS: camera motion, shutter intervals, stationary endpoints and EXR camera transforms')
