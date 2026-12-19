#!/usr/bin/env python3
"""End-to-end regressions for LL's named-channel OpenEXR scanline writer."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


SCENE = '''Film "{film}" "integer xresolution" 24 "integer yresolution" 16 {options}
LookAt 0 0 -4  0 0 0  0 1 0
Camera "perspective" "float fov" 38
Sampler "sobol" "integer pixelsamples" 8
Integrator "{integrator}" "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
Material "diffuse" "rgb reflectance" [0.3 0.5 0.8]
Shape "sphere" "float radius" 1
'''
RGB = set('RGB')
GBUFFER = (RGB | {'u', 'v', 'dzdx', 'dzdy'} |
           {f'{k}.{c}' for k in ['Albedo', 'Variance', 'RelativeVariance'] for c in 'RGB'} |
           {f'{k}.{c}' for k in ['P', 'N', 'Ns'] for c in 'XYZ'})
SPECTRAL = RGB | {f'S0.{nm},000nm' for nm in [450, 550, 650, 750]}
SPECTRAL_OPTIONS = '"integer nbuckets" 4 "float lambdamin" 400 "float lambdamax" 800'


def read_exr(path, names, half, window):
    # This is specific to the uncompressed, single-part output for named films.
    def cstring(buf, i):
        end = buf.index(0, i)
        return buf[i:end].decode('ascii'), end + 1

    data = path.read_bytes()
    assert struct.unpack_from('<II', data) == (20000630, 2)
    i = 8
    attrs = {}
    while data[i]:
        key, i = cstring(data, i)
        _, i = cstring(data, i)
        size, = struct.unpack_from('<I', data, i)
        attrs[key] = data[i+4:i+4+size]
        i += 4 + size
    assert attrs['compression'] == b'\0'
    assert struct.unpack('<4i', attrs['dataWindow']) == window
    assert struct.unpack('<4i', attrs['displayWindow']) == (0, 0, 23, 15)
    assert len(attrs['chromaticities']) == 32
    if names == SPECTRAL:
        assert attrs['spectralLayoutVersion'] == b'1.0'
        assert attrs['emissiveUnits'] == b'W.m^-2.sr^-1'
    channels = attrs['channels']
    j = 0
    order = []
    while channels[j]:
        name, j = cstring(channels, j)
        assert struct.unpack_from('<i4xii', channels, j) == (1 if half else 2, 1, 1)
        j += 16
        order.append(name)
    assert j + 1 == len(channels) and order == sorted(names), order
    x0, y0, x1, y1 = window
    row = struct.Struct(f'<{x1 - x0 + 1}{"e" if half else "f"}')
    pixels = {name: [] for name in order}
    for y in range(y0, y1 + 1):
        offset, = struct.unpack_from('<Q', data, i + 1 + 8*(y - y0))
        assert struct.unpack_from('<ii', data, offset) == (y, len(order) * row.size)
        for k, name in enumerate(order):
            pixels[name].extend(row.unpack_from(data, offset + 8 + k * row.size))
    for name, values in pixels.items():
        assert all(map(math.isfinite, values)), name
    return pixels


def check(renderer, tmp):
    scene, out = tmp / 'scene.pbrt', tmp / 'image.exr'

    def render(film, options='', *, half=False, integrator='path', wave=False, crop=False, bad=False):
        if not half:
            options += ' "bool savefp16" false'
        scene.write_text(SCENE.format(film=film, options=options, integrator=integrator))
        out.unlink(missing_ok=True)
        args = [renderer, '--nthreads', '1', '--seed', '11', '--outfile', out]
        if wave:
            args.append('--wavefront')
        if crop:
            args.extend(['--pixelbounds', '4', '20', '3', '13'])
        ret = subprocess.run([*args, scene], capture_output=True, timeout=30)
        if bad:
            assert ret.returncode > 0 and not out.exists(), ret
            return
        assert ret.returncode == 0, ret.stderr
        return read_exr(out, GBUFFER if film == 'gbuffer' else SPECTRAL, half,
                        (4, 3, 19, 12) if crop else (0, 0, 23, 15))

    for settings in [{}, {'integrator': 'volpath'}, {'wave': True}]:
        p = render('gbuffer', **settings)
        for name in GBUFFER:
            assert any(p[name]), (name, settings)
        for name in ['dzdx', 'dzdy', 'Variance.G']:
            assert min(p[name]) >= 0, (name, settings)
        for normal in ['N', 'Ns']:
            for v in zip(*(p[f'{normal}.{k}'] for k in 'XYZ')):
                norm = math.hypot(*v)
                assert norm == 0 or abs(norm - 1) < 2e-6
    camera = render('gbuffer')
    world = render('gbuffer', '"string coordinatesystem" "world"')
    for zc, zw in zip(camera['P.Z'], world['P.Z']):
        assert (zc == zw == 0) or abs(zc - zw - 4) < 1e-5
    assert all(camera[c] == world[c] for c in RGB)
    spectra = render('spectral', SPECTRAL_OPTIONS)
    for name in SPECTRAL:
        assert any(spectra[name]), name
    for kind, options, fp32 in [('gbuffer', '', camera), ('spectral', SPECTRAL_OPTIONS, spectra)]:
        fp16 = render(kind, options, half=True)
        cropped = render(kind, options, crop=True)
        for k, values in fp32.items():
            fmt = f'<{len(values)}e'
            assert fp16[k] == list(struct.unpack(fmt, struct.pack(fmt, *values))), k
            assert cropped[k] == [values[24*y+x] for y in range(3, 13) for x in range(4, 20)], k
    render('spectral', '"integer nbuckets" 0', bad=True)
    render('spectral', '"float lambdamax" 360', bad=True)
    render('gbuffer', '"string coordinatesystem" "unknown"', bad=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        check(Path(sys.argv[1]).resolve(), Path(directory))
    print('PASS: GBuffer / spectral OpenEXR channels')
