#!/usr/bin/env python3
"""End-to-end regressions for LL's named-channel OpenEXR scanline writer."""

import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import zlib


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


def read_exr(path, names, half, window, *, height, spp, expect_zip):
    # Independent ZIP decoder: walk the offset table, not just contiguous rows.
    def cstring(buf, i):
        end = buf.index(0, i)
        return buf[i:end].decode('ascii'), end + 1

    data = path.read_bytes()
    assert struct.unpack_from('<II', data) == (20000630, 2)
    i = 8
    attrs = {}
    while data[i]:
        key, i = cstring(data, i)
        attr_type, i = cstring(data, i)
        assert key not in attrs
        if key == 'samplesPerPixel':
            assert attr_type == 'int'
        if key in ('worldToCamera', 'worldToNDC'):
            assert attr_type == 'm44f'
        size, = struct.unpack_from('<I', data, i)
        attrs[key] = data[i+4:i+4+size]
        i += 4 + size
    assert attrs['compression'] == b'\x03'
    assert struct.unpack('<i', attrs['samplesPerPixel']) == (spp,)
    assert struct.unpack('<4i', attrs['dataWindow']) == window
    assert struct.unpack('<4i', attrs['displayWindow']) == (0, 0, 23, height - 1)
    assert len(attrs['chromaticities']) == 32
    # The camera in SCENE looks along +Z from z=-4. Crops and auxiliary
    # channel formats retain its full-frame view and projection matrices.
    view = (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 1)
    assert struct.unpack('<16f', attrs['worldToCamera']) == view
    xy = 0.5 / math.tan(math.radians(19))
    depth = 1000 / (1000 - .01)
    z = (1 + depth) * .5
    ndc = (xy, 0, .5, 2, 0, xy, .5, 2, 0, 0, z, 4 * z - .005 * depth, 0, 0, 1, 4)
    projection = struct.unpack('<16f', attrs['worldToNDC'])
    assert all(math.isclose(x, y, rel_tol=2e-6, abs_tol=2e-6)
               for x, y in zip(projection, ndc)), projection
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
    count = (y1 - y0 + 16) // 16
    offsets = struct.unpack_from(f'<{count}Q', data, i + 1)
    pos = i + 1 + 8 * count
    compressed = 0
    for y, offset in zip(range(y0, y1 + 1, 16), offsets):
        assert offset == pos
        origin, size = struct.unpack_from('<ii', data, offset)
        lines = min(16, y1 + 1 - y)
        expected = lines * len(order) * row.size
        assert origin == y and 0 < size <= expected
        pos = offset + 8 + size
        block = data[offset + 8:pos]
        if size < expected:
            compressed += 1
            decoded = bytearray(zlib.decompress(block))
            assert len(decoded) == expected
            for k in range(1, expected):
                decoded[k] = (decoded[k-1] + decoded[k] - 128) & 255
            block = bytearray(expected)
            block[::2], block[1::2] = decoded[:expected//2], decoded[expected//2:]
        for j in range(lines):
            for k, name in enumerate(order):
                pixels[name].extend(row.unpack_from(block, (j * len(order) + k) * row.size))
    assert pos == len(data)
    if expect_zip is not None:
        assert bool(compressed) == expect_zip
    for name, values in pixels.items():
        assert all(map(math.isfinite, values)), name
    return pixels


def check(renderer, tmp):
    scene, out = tmp / 'scene.pbrt', tmp / 'image.exr'

    def render(film, options='', *, half=False, integrator='path', wave=False, crop=None,
               bad=False, height=16, spp=None, expect_zip=None, source=SCENE):
        if not half:
            options += ' "bool savefp16" false'
        template = source.replace('"integer yresolution" 16', f'"integer yresolution" {height}')
        scene.write_text(template.format(film=film, options=options, integrator=integrator))
        out.unlink(missing_ok=True)
        args = [renderer, '--nthreads', '1', '--seed', '11', '--outfile', out]
        if wave:
            args.append('--wavefront')
        if spp:
            args.extend(['--spp', str(spp)])
        if crop:
            x0, x1, y0, y1 = crop
            args.extend(['--pixelbounds', *map(str, crop)])
            window = (x0, y0, x1-1, y1-1)
        else:
            window = (0, 0, 23, height - 1)
        ret = subprocess.run([*args, scene], capture_output=True, timeout=30)
        if bad:
            assert ret.returncode > 0 and not out.exists(), ret
            return
        assert ret.returncode == 0, ret.stderr
        return read_exr(out, GBUFFER if film == 'gbuffer' else SPECTRAL, half, window,
                        height=height, spp=spp or 8, expect_zip=expect_zip)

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
    camera = render('gbuffer', expect_zip=True)
    world = render('gbuffer', '"string coordinatesystem" "world"')
    for zc, zw in zip(camera['P.Z'], world['P.Z']):
        assert (zc == zw == 0) or abs(zc - zw - 4) < 1e-5
    assert all(camera[c] == world[c] for c in RGB)
    # A constant Rec.2020 illuminant viewed on a Rec.2020 film should not
    # first be transformed through the sRGB primaries (red would be ~0.57).
    sky = ('ColorSpace "rec2020"\n' + SCENE.split('WorldBegin')[0] +
           'WorldBegin\nAttributeBegin\nColorSpace "srgb"\nAttributeEnd\n'
           'LightSource "infinite" "rgb L" [0.85 0.1 0.2]\n')
    rec = render('gbuffer', spp=64, source=sky)
    for channel, expected in zip('RGB', (0.85, 0.1, 0.2)):
        mean = sum(rec[channel]) / len(rec[channel])
        assert abs(mean - expected) < 0.005, (channel, mean)
    spectra = render('spectral', SPECTRAL_OPTIONS)
    for name in SPECTRAL:
        assert any(spectra[name]), name
    for kind, options, fp32 in [('gbuffer', '', camera), ('spectral', SPECTRAL_OPTIONS, spectra)]:
        fp16 = render(kind, options, half=True, expect_zip=True)
        cropped = render(kind, options, crop=(4, 20, 3, 13))
        for k, values in fp32.items():
            fmt = f'<{len(values)}e'
            assert fp16[k] == list(struct.unpack(fmt, struct.pack(fmt, *values))), k
            assert cropped[k] == [values[24*y+x] for y in range(3, 13) for x in range(4, 20)], k
        # Three blocks including a short final block, with absolute chunk y
        # positions relative to the cropped data window and an SPP override.
        tall = render(kind, options, height=39, spp=4)
        part = render(kind, options, height=39, spp=4, crop=(3, 20, 2, 35))
        for k in tall:
            assert part[k] == [tall[k][24*y+x] for y in range(2, 35) for x in range(3, 20)], k
    # An incompressible single pixel must contain raw, not predicted, bytes.
    reference = render('spectral', SPECTRAL_OPTIONS, half=True)
    tiny = render('spectral', SPECTRAL_OPTIONS, half=True, crop=(3, 4, 5, 6), expect_zip=False)
    for k in tiny:
        assert tiny[k] == [reference[k][24 * 5 + 3]], k
    render('spectral', '"integer nbuckets" 0', bad=True)
    render('spectral', '"float lambdamax" 360', bad=True)
    render('gbuffer', '"string coordinatesystem" "unknown"', bad=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        check(Path(sys.argv[1]).resolve(), Path(directory))
    print('PASS: GBuffer / spectral OpenEXR channels')
