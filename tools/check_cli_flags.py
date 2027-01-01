#!/usr/bin/env python3
"""Regression checks for CLI flags, CSV bounds, --disable-image-textures,
--display-server (tev TCP loopback), and unknown/unsupported flag handling."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import gzip
import math
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile

from check_sppm import command


BASE_SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" {w} "integer yresolution" {h}
LookAt 0 0 -4  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" {spp}
Integrator "path" "integer maxdepth" 2
WorldBegin
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "sphere" "float radius" 1
'''

MIRROR_SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 16
LookAt 0 0 -3  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" 4
Integrator "path" "integer maxdepth" 2
WorldBegin
LightSource "infinite" "rgb L" [0.2 0.2 0.2]
AttributeBegin
  AreaLightSource "diffuse" "rgb L" [10 10 10]
  Shape "sphere" "float radius" 0.3
AttributeEnd
Material "conductor" "rgb eta" [0.2 0.2 0.2] "rgb k" [3.0 3.0 3.0] "float roughness" 0.0
Shape "trianglemesh" "point3 P" [-3 -3 1  3 -3 1  3 3 1  -3 3 1] "integer indices" [0 1 2 0 2 3]
'''


def read_pfm(path):
    magic, size, scale, data = path.read_bytes().split(b'\n', 3)
    assert magic == b'PF', magic
    w, h = map(int, size.split())
    assert float(scale) < 0, scale
    vals = struct.unpack(f'<{w * h * 3}f', data)
    return w, h, vals


def write_checker_pfm(path, w=4, h=4):
    vals = []
    for y in range(h):
        for x in range(w):
            v = 0.9 if (x + y) & 1 else 0.1
            vals.extend([v, 0.5, 1.0 - v])
    hdr = f'PF\n{w} {h}\n-1.0\n'.encode('ascii')
    path.write_bytes(hdr + struct.pack(f'<{len(vals)}f', *vals))


def receive_tev_packets(server, cancel, timeout):
    def wait(sock):
        readable, _, _ = select.select([sock, cancel], [], [], timeout)
        if cancel in readable:
            raise InterruptedError('render ended before display stream closed')
        if not readable:
            raise TimeoutError(f'no display data within {timeout}s')

    def read(n, *, allow_eof=False):
        buf = bytearray()
        while len(buf) < n:
            wait(conn)
            chunk = conn.recv(n - len(buf))
            if not chunk:
                if allow_eof and not buf:
                    return None
                raise EOFError(f'expected {n} bytes, got {len(buf)}')
            buf.extend(chunk)
        return bytes(buf)

    wait(server)
    conn, _ = server.accept()
    packets = []
    with conn:
        while (hdr := read(4, allow_eof=True)) is not None:
            total_len, = struct.unpack('<I', hdr)
            if total_len < 5:
                raise ValueError(f'bad tev packet len: {total_len}')
            packets.append(read(total_len - 4))
    return packets


def run_tev_preview(render, timeout):
    """Run a bounded render and capture its display stream on loopback."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
        server.bind(('127.0.0.1', 0))
        server.listen(1)
        address = f'127.0.0.1:{server.getsockname()[1]}'
        # Wake accept or recv immediately on subprocess failure, even when
        # the renderer has a long timeout and never connected to the server.
        cancel, signal = socket.socketpair()
        with cancel, signal, ThreadPoolExecutor(max_workers=1) as pool:
            stream = pool.submit(receive_tev_packets, server, cancel, timeout)
            try:
                saved = render(address)
                try:
                    return saved, stream.result(timeout=min(5, timeout))
                except Exception as exc:
                    raise ValueError(f"Display receiver: {str(exc) or 'timed out'}") from exc
            finally:
                signal.close()


def check_tev_packets(packets, expect_w, expect_h):
    assert packets, 'no tev packets received'
    cr = packets[0]
    assert cr[0] == 4, f'expected CreateImage type 4, got {cr[0]}'
    off = 2  # type + grab_focus
    end = cr.index(0, off)
    off = end + 1
    w, h, nch = struct.unpack_from('<iii', cr, off)
    assert (w, h, nch) == (expect_w, expect_h, 3), (w, h, nch)
    off += 12
    chans = []
    for _ in range(nch):
        cend = cr.index(0, off)
        chans.append(cr[off:cend].decode('ascii'))
        off = cend + 1
    assert chans == ['R', 'G', 'B'], chans
    seen = set()
    for pkt in packets[1:]:
        assert pkt[0] == 3, f'expected UpdateImage type 3, got {pkt[0]}'
        pos = 2
        pos = pkt.index(0, pos) + 1  # title
        cend = pkt.index(0, pos)
        ch = pkt[pos:cend].decode('ascii')
        pos = cend + 1
        tx, ty, tw, th = struct.unpack_from('<iiii', pkt, pos)
        pos += 16
        assert tw == expect_w and th == expect_h and tx == 0 and ty == 0, (tx, ty, tw, th)
        vals = struct.unpack_from(f'<{tw * th}f', pkt, pos)
        assert all(v == v and abs(v) < 1e30 for v in vals), f'non-finite tev pixel in {ch}'
        seen.add(ch)
    assert seen == {'R', 'G', 'B'}, seen


def check_numeric_crops(run, root, fp64):
    # Halfway values round to 0.5, while a decimal just above the midpoint
    # adds one column. Check scene and CLI paths against integer pixel bounds.
    path = root / 'numeric.pbrt'
    out = root / 'numeric.pfm'
    source = BASE_SCENE.format(w=16, h=8, spp=1)

    def render(film='', *flags):
        path.write_text(source.replace('Film "rgb"', 'Film "rgb" ' + film), encoding='ascii')
        out.unlink(missing_ok=True)
        run(['--quiet', '--nthreads', '1', '--outfile', str(out), *flags, str(path)])
        return read_pfm(out)

    if fp64:
        tie = '0.500000000000000055511151231257827021181583404541015625'
        above, scientific = '0.50000000000000005552', '50000000000000005552e-20'
    else:
        tie = '0.5000000298023223876953125'
        above, scientific = '0.50000002980232238770', '50000002980232238770e-20'
    for value, width in ((tie, 8), (above, 9), (scientific, 9)):
        expected = render('', '--pixelbounds', f'0,{width},0,8')
        assert expected[:2] == (width, 8)
        assert render(f'"float cropwindow" [0 {value} 0 1]') == expected, ('film crop', value)
        assert render('', '--cropwindow', f'0,{value},0,1') == expected, ('CLI crop', value)
    expected = render('', '--pixelbounds', '4,12,0,8')
    for value in ('0x1p-2,0.75,0,1', '0.25,0X1.8P-1,0,1'):
        assert render('', '--cropwindow', value) == expected, ('hexadecimal crop', value)

    # The CLI treats inexact underflow as an error.
    # Exact subnormals and a decimal rounding up to the normal range pass.
    exact, normal, tiny, rounded = (
        ('0x1p-1074', '2.2250738585072014e-308', '1e-310', '0x1.1p-1074') if fp64
        else ('0x1p-149', '1.17549435e-38', '1e-40', '0x1.1p-149'))
    expected = render('', '--pixelbounds', '1,8,0,8')
    for value in (exact, normal):
        assert render('', '--cropwindow', f'{value},0.5,0,1') == expected, value
    # Some libc versions lose this quarter-step when deciding ERANGE.
    quarter = '0x1.00000000000008p-1023' if fp64 else '0x1.000001p-127'
    for value in (tiny, rounded, quarter):
        out.unlink(missing_ok=True)
        r = run(['--quiet', '--nthreads', '1', '--outfile', str(out),
                 '--cropwindow', f'{value},0.5,0,1', str(path)], check=False)
        assert r.returncode == 1 and '--cropwindow' in r.stderr and not out.exists(), value

    # A truncated exponent used to turn this zero endpoint into 0.5.
    value = '5' + '0' * 9999 + 'e-100000'
    film = f'Film "rgb" "float cropwindow" [0 {value} 0 1]'
    path.write_text(source.replace('Film "rgb"', film), encoding='ascii')
    out.unlink(missing_ok=True)
    r = run(['--quiet', '--nthreads', '1', '--outfile', str(out), str(path)], check=False)
    assert r.returncode == 1 and 'pixel bounds' in r.stderr and not out.exists(), r


def check_integer_limits(run, port):
    # --help stops after argument parsing. Even the largest valid bounds
    # must be checked without allocating an image or starting workers.
    valid = [
        ('--pixel', '2147483646,-2147483648'),
        ('--pixelbounds', '0,2147483647,0,1'),
    ]
    invalid = [
        ('--pixel', '2147483647,0'),
        ('--pixel', '0,2147483647'),
        ('--pixel', '4294967297,0'),
        ('--pixelbounds', '0,1,-2147483649,1'),
        ('--spp', '4294967297'),
        ('--nthreads', '4294967297'),
        ('--seed', '-2147483649'),
        ('--seed', ''),
    ]
    if port not in ('ll', 'minst'):
        valid.append(('--pixelmaterial', '2147483647,0'))
        invalid.append(('--pixelmaterial', '0,2147483648'))
    for flag, value in valid:
        run([flag, value, '--help'])
    for flag, value in invalid:
        result = run([flag, value, '--help'], check=False)
        assert result.returncode > 0, (flag, value, result.returncode)


def check_option_names(run, root):
    # Only normalize the option name. Both input and output paths contain
    # separators, upper-case letters and a second '='.
    scene = root / 'Scene-A_B=1.pbrt'
    scene.write_text(BASE_SCENE.format(w=12, h=8, spp=1), encoding='ascii')
    ref = root / 'standard.pfm'
    out = root / 'Result-B_C=2.pfm'
    run(['--quiet', '--nthreads', '1', '--seed', '73', '--spp', '2',
         '--pixelbounds', '2,6,1,5', '--disable-pixel-jitter',
         '--render-coord-sys', 'world', '--outfile', str(ref), str(scene)])
    run(['-Q_u-IeT', '-N_Threads=1', '--S_e_Ed', '73', '--S-P-P=2',
         '--Pixel_Bounds=2,6,1,5', '--DisablePIXEL_Jitter', '--RenderCoordSys=world',
         f'--Out_File={out}', str(scene)])
    w, h, values = read_pfm(out)
    assert (w, h) == (4, 4) and max(values) > 0
    assert (w, h, values) == read_pfm(ref)
    for arg in ('--R_enderCoordSys=World', '--RenderCoordSys=world=ignored',
                '--Q_uietExtra', '--' + 's' * 128 + '=1'):
        out.unlink(missing_ok=True)
        result = run(['--quiet', '--outfile', str(out), arg, str(scene)], check=False)
        assert result.returncode > 0 and not out.exists(), (arg, result.stderr)


def check_sample_counts(run, root):
    scene = root / 'sample-count.pbrt'
    out = root / 'sample-count.pfm'

    def render(sampler, spp, *flags, actual=None):
        source = BASE_SCENE.format(w=16, h=16, spp=spp).replace('"halton"', f'"{sampler}"')
        scene.write_text(source, encoding='ascii')
        out.unlink(missing_ok=True)
        result = run(['--nthreads', '1', '--seed', '7', *flags, '--outfile', str(out), str(scene)])
        text = ' '.join((result.stdout + '\n' + result.stderr).split())
        message = 'ZSobolSampler requires a power-of-two sample count.'
        if actual is None:
            assert message not in text, text
        else:
            requested, used = actual
            assert text.count(message) == 1, text
            assert f'Requested {requested} samples per pixel, using {used}.' in text, text
        w, h, pixels = read_pfm(out)
        size = 4 if '--quick' in flags else 16
        assert (w, h) == (size, size) and max(pixels) > 0 and all(map(math.isfinite, pixels))
        return pixels

    # Check the rendered sample stream as well as the count in the diagnostic.
    assert render('zsobol', 17, actual=(17, 16)) == render('zsobol', 16)
    assert render('zsobol', 17, '--spp', '33', actual=(33, 32)) == render('zsobol', 32)
    assert render('zsobol', 17, '--spp', '33', '--quick') == render('zsobol', 1, '--quick')
    assert render('independent', 1, '--quick', '--spp', '17') == render('independent', 17, '--quick')
    assert render('independent', 17, '--quick') != render('independent', 1, '--quick')


def check_final_integrator(run, root):
    scene = root / 'final-integrator.pbrt'
    out = root / 'final-integrator.pfm'
    source = BASE_SCENE.format(w=4, h=4, spp=1)
    original = 'Integrator "path" "integer maxdepth" 2'
    bad = 'Integrator "unknownIntegrator"'
    args = ['--nthreads', '1', '--outfile', str(out), str(scene)]
    scene.write_text(source.replace(original, bad), encoding='ascii')
    result = run(args, check=False)
    text = result.stderr + result.stdout
    assert result.returncode > 0 and not out.exists(), (result.returncode, text)
    assert 'unknownIntegrator' in text and f'{scene.name}:5:' in text, text
    run(['--wavefront', *args])
    assert read_pfm(out)[:2] == (4, 4)
    out.unlink()
    scene.write_text(source.replace(original, bad + '\n' + original), encoding='ascii')
    run(args)
    assert read_pfm(out)[:2] == (4, 4)


def check_gzip_members(run, root):
    # A gzip boundary can split a keyword. Decode and validate the entire
    # stream, even when the first member alone is already a complete scene.
    plain = root / 'members.pbrt'
    scene = root / 'members.pbrt.gz'
    out = root / 'members.pfm'
    source = BASE_SCENE.format(w=4, h=4, spp=2).encode('ascii')
    plain.write_bytes(source)
    args = ['--nthreads', '1', '--seed', '73', '--outfile', str(out)]
    run([*args, str(plain)])
    expected = read_pfm(out)
    assert expected[:2] == (4, 4) and max(expected[2]) > 0
    out.unlink()
    split = source.index(b'WorldBegin') + len(b'World')
    scene.write_bytes(b''.join(gzip.compress(part) for part in
                               (source[:split], b'', source[split:], b'')))
    run([*args, str(scene)])
    assert read_pfm(out) == expected
    out.unlink()

    suffix = bytearray(gzip.compress(b'# trailing comment\n'))
    for kind in ('truncated', 'crc'):
        if kind == 'truncated':
            tail = suffix[:-8]
        else:
            tail = suffix.copy()
            tail[-8] ^= 1
        scene.write_bytes(gzip.compress(source) + tail)
        result = run([*args, str(scene)], check=False)
        assert result.returncode > 0 and not out.exists(), (
            kind, result.returncode, result.stderr, result.stdout)


def check_boolean_options(run, root):
    scene = root / 'boolean.pbrt'
    scene.write_text(BASE_SCENE.format(w=12, h=8, spp=2), encoding='ascii')
    out = root / 'boolean.pfm'
    common = ['--quiet', '--nthreads', '1', '--seed', '73', '--outfile', str(out)]

    def render(*flags):
        out.unlink(missing_ok=True)
        run([*common, *flags, str(scene)])
        return read_pfm(out)

    # Check the actual pixels. A parser that accepts but ignores the suffix
    # would otherwise pass on both spellings of the switch.
    jittered = render()
    centered = render('--disable-pixel-jitter')
    assert jittered != centered
    assert render('-DisablePIXEL_Jitter=Tr_U-e') == centered
    assert render('--disable-pixel-jitter', '--DisablePIXEL_Jitter=FaLse') == jittered
    assert render('--quick', '--quick=f-AL_se', '--quiet=false', '--quiet=true',
                  '--disable-wavelength-jitter=false', '--disable-texture-filtering=false',
                  '--disable-image-textures=false', '--stats=false', '--wavefront=false',
                  '--force-diffuse=false', '--format=false', '--upgrade=false',
                  '--toply=false') == jittered

    for arg in ('--DisablePIXEL_Jitter=true=ignored', '--quiet=', '--quick=0',
                '--wavefront=yes', '--format=1', '--force-diffuse=false!'):
        out.unlink(missing_ok=True)
        result = run([*common, arg, str(scene)], check=False)
        assert result.returncode > 0 and not out.exists(), (arg, result.stderr)


def check_render_coord_sys(run, root, fp64):
    # Translate the double-precision scene so the three frames remain
    # distinguishable after PFM rounds the result to float.
    x = 10000000123 if fp64 else 0
    text = f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 12
LookAt {x + 3.25} -1.25 -4.5  {x} 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" 2
Integrator "path" "integer maxdepth" 2
WorldBegin
Translate {x} 0 0
LightSource "infinite" "rgb L" [0.5 0.6 0.7]
LightSource "point" "point3 from" [3 1 -2] "rgb I" [7 4 1]
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "sphere" "float radius" 1
'''
    source = root / 'coords.pbrt'
    out = root / 'coords.pfm'
    args = ['--quiet', '--nthreads', '1', '--outfile', str(out)]

    def pixels(*flags, option=None, after_camera=False):
        directive = f'Option "rendercoordsys" "{option}"\n' if option else ''
        scene = text.replace('Sampler', directive + 'Sampler') if after_camera else directive + text
        source.write_text(scene, encoding='ascii')
        out.unlink(missing_ok=True)
        run([*args, *flags, str(source)])
        w, h, values = read_pfm(out)
        assert (w, h) == (16, 12) and max(values) > 0
        assert all(-1e30 < value < 1e30 for value in values)
        return values

    expected = {mode: pixels(option=mode) for mode in ('camera', 'cameraworld', 'world')}
    assert len(set(expected.values())) == 3, 'Coordinate system fixture did not distinguish the three frames'
    assert pixels() == expected['cameraworld']
    for mode, reference in expected.items():
        assert pixels('--render-coord-sys', mode) == reference, mode
    assert pixels('--render-coord-sys=world') == expected['world']
    assert pixels('-Render_Coord_Sys', 'camera') == expected['camera']
    assert pixels('--render-coord-sys', 'world', '--render-coord-sys', 'camera') == expected['camera']
    assert pixels('--render-coord-sys', 'camera', option='world') == expected['world']
    assert pixels('--render-coord-sys', 'camera', option='world', after_camera=True) == expected['camera']
    source.write_text(text, encoding='ascii')
    for invalid in (['--render-coord-sys', 'bogus'], ['--render-coord-sys='], ['--render-coord-sys']):
        result = run([*args, str(source), *invalid], check=False)
        assert result.returncode > 0, (invalid, result.returncode)


def check_camera_medium(run, root):
    # Hold geometry, time and wavelengths fixed. For four units of a pure
    # absorber at sigma_a = 0.25 the expected transmittance is exp(-1).
    src = root / 'camera-medium.pbrt'
    dst = root / 'camera-medium.pfm'

    def brightness(fog, *, threads=1, seed=11, wavefront=True):
        interface = 'MediumInterface "fog" "fog"' if fog else ''
        src.write_text(f'''Film "rgb" "integer xresolution" 1 "integer yresolution" 1
PixelFilter "box"
Sampler "independent" "integer pixelsamples" 4096
Integrator "volpath" "integer maxdepth" 2
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.25 830 0.25]
{interface}
Camera "perspective"
MediumInterface "" ""
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1]
ReverseOrientation
Shape "disk" "float height" 4 "float radius" 6
''', encoding='ascii')
        dst.unlink(missing_ok=True)
        flags = ['--wavefront'] if wavefront else []
        run(['--quiet', '--disable-pixel-jitter', '--disable-wavelength-jitter',
             '--nthreads', str(threads), '--seed', str(seed), *flags,
             '--outfile', str(dst), str(src)])
        w, h, values = read_pfm(dst)
        assert (w, h) == (1, 1) and all(map(math.isfinite, values)), (w, h, values)
        return sum(values)

    clear = brightness(False)
    assert clear > 0
    first = brightness(True)
    assert first == brightness(True, threads=2)
    second = brightness(True, seed=12)
    assert first != second, 'medium stream ignored the seed'
    # Exercise concurrent camera construction in both CPU integrators.
    for total in (first, second, brightness(True, threads=4, wavefront=False)):
        # About five standard deviations for 4096 Bernoulli samples.
        assert abs(total / clear - math.exp(-1)) < .04, (total, clear)


def check_shadow_medium(run, root):
    """Reusing a geometry-only stream gives exactly zero or one transmission."""
    src = root / 'shadow.pbrt'
    dst = root / 'shadow.pfm'

    def brightness(text, wavefront, seed=11, threads=1):
        src.write_text(text, encoding='ascii')
        dst.unlink(missing_ok=True)
        flags = ['--wavefront'] if wavefront else []
        run(['--quiet', '--disable-pixel-jitter', '--disable-wavelength-jitter',
             '--nthreads', str(threads), '--seed', str(seed), *flags,
             '--outfile', str(dst), str(src)])
        w, h, values = read_pfm(dst)
        assert (w, h) == (1, 1) and all(map(math.isfinite, values)), (w, h, values)
        return sum(values)

    # The camera ray stays in vacuum. The shadow segment from (0, 0, 4)
    # to (3, 0, 0) has length five and, with fog, optical depth one.
    point = '''Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
PixelFilter "box"
Sampler "independent" "integer pixelsamples" 4096
Integrator "volpath" "integer maxdepth" 2
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.2 830 0.2]
Camera "perspective" "float fov" 20
WorldBegin
LightSource "point" "point3 from" [3 0 0] "rgb I" [75 75 75]
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
{boundary}
Translate 1 0 0
ReverseOrientation
Shape "disk" "float height" 4 "float radius" 6
'''
    fog = point.format(boundary='MediumInterface "" "fog"')
    for wave in (False, True):
        clear = brightness(point.format(boundary=''), wave)
        assert clear > 0
        first = brightness(fog, wave)
        second = brightness(fog, wave, seed=12)
        assert first == brightness(fog, wave, threads=2)
        assert first != second, ('shadow stream ignored the seed', wave)
        for total in (first, second):
            assert abs(total / clear - math.exp(-1)) < .04, (wave, total, clear)

    # A point light can illuminate a scattering medium without any surfaces.
    # The wavefront shadow queue still needs to integrate the full segment.
    empty = '''Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 256
Integrator "volpath" "integer maxdepth" 1
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0.2 830 0.2] "spectrum sigma_a" [360 0.1 830 0.1]
MediumInterface "fog" "fog"
Camera "perspective"
WorldBegin
LightSource "point" "point3 from" [3 0 0] "rgb I" [75 75 75]
'''
    assert brightness(empty, True) > 0, 'no single scattering without geometry'
    check_bidirectional_medium(brightness, point, empty)


def check_bidirectional_medium(brightness, point, empty):
    # BDPT and MLT use a separate connection estimator and their own
    # primary sample streams. Reusing an endpoint-only key gives 0 or 1.
    for integrator in (
        '"bdpt" "integer maxdepth" 1',
        '"mlt" "integer maxdepth" 1 "integer bootstrapsamples" 8192 '
        '"integer chains" 128 "integer mutationsperpixel" 8192',
    ):
        case = point.replace('"volpath" "integer maxdepth" 2', integrator)
        clear = brightness(case.format(boundary=''), False)
        total = brightness(case.format(boundary='MediumInterface "" "fog"'), False)
        assert clear > 0 and abs(total / clear - math.exp(-1)) < .04, (
            integrator, total, clear)

    # No surface can contribute here. Both strategies need medium vertices.
    for integrator in ('"bdpt"', '"mlt" "integer bootstrapsamples" 1024 '
                       '"integer chains" 8 "integer mutationsperpixel" 256'):
        source = empty.replace('"volpath"', integrator)
        assert brightness(source, False) > 0, ('missing medium vertices', integrator)


def check_include_links(exe, root):
    import os

    # A link followed by ".." must visit the target's parent. Place a
    # different, valid light at the path a lexical simplification would pick.
    scene = root / 'project'
    assets = scene / 'assets'
    (assets / 'sub').mkdir(parents=True)
    (scene / 'link Ω').symlink_to('assets/sub', target_is_directory=True)
    (scene / 'alias').symlink_to('assets/sky.pbrt.gz')
    sky = 'LightSource "infinite" "rgb L" [1 0 0]\n'
    other = 'LightSource "infinite" "rgb L" [0 1 0]\n'
    (scene / 'sky.pbrt').write_text(sky, encoding='ascii')
    (scene / 'light.pbrt').write_text(other, encoding='ascii')
    (assets / 'light.pbrt').write_text('Include "sky.pbrt"\n', encoding='ascii')
    # The nested Include must still prefer the top-level scene directory.
    (assets / 'sky.pbrt').write_text(other, encoding='ascii')
    # Its lexical spelling matches the open file, but this is a distinct file.
    (assets / 'entry.pbrt').write_text(sky, encoding='ascii')
    (assets / 'sky.pbrt.gz').write_bytes(gzip.compress(sky.encode('ascii')))
    (root / 'fallback.pbrt').write_text(sky, encoding='ascii')
    src = scene / 'entry.pbrt'
    out = scene / 'result.pfm'
    header = BASE_SCENE.format(w=8, h=8, spp=1).split('LightSource')[0]

    def render(directive, *, fail=False):
        src.write_text(header + directive + '\n', encoding='utf-8')
        out.unlink(missing_ok=True)
        result = subprocess.run([*command(exe), '--quiet', '--nthreads', '1', '--outfile',
                                 str(out), str(src.relative_to(root))], cwd=root,
                                capture_output=True, timeout=30)
        if fail:
            assert result.returncode == 1 and not out.exists(), (directive, result)
            return
        assert result.returncode == 0, (directive, result)
        return read_pfm(out)

    direct = render(sky)
    assert all(math.isfinite(v) for v in direct[2]) and sum(direct[2][::3]) > 0
    for directive in ('Include "link Ω/../light.pbrt"', 'Import "link Ω/../light.pbrt"',
                      'Include "link Ω/../entry.pbrt"', 'Import "link Ω/../entry.pbrt"',
                      'Include "alias"', 'Include "fallback.pbrt"', 'Import "fallback.pbrt"'):
        assert render(directive) == direct, directive
    render('Include "missing.pbrt"', fail=True)

    # An existing unreadable file must not fall back to a namesake in cwd.
    denied = scene / 'fallback.pbrt'
    denied.write_text(other, encoding='ascii')
    denied.chmod(0)
    try:
        if not os.access(denied, os.R_OK):
            render('Include "fallback.pbrt"', fail=True)
    finally:
        denied.chmod(0o600)


def run_cli_checks(exe, port, *, fp64=False):
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        scene = root / 'base.pbrt'
        out = root / 'out.pfm'
        scene.write_text(BASE_SCENE.format(w=64, h=64, spp=4), encoding='ascii')

        def run(args, check=True):
            return subprocess.run(command(exe) + args, capture_output=True, text=True, timeout=30, check=check)

        check_integer_limits(run, port)
        check_sample_counts(run, root)
        check_final_integrator(run, root)
        check_gzip_members(run, root)
        check_camera_medium(run, root)
        check_shadow_medium(run, root)
        if port in ('cpp', 'cs', 'c', 'zig', 'll', 'minst') and sys.platform in ('linux', 'darwin'):
            check_include_links(exe, root)

        # --quick shrinks 64x64 -> 16x16 and succeeds
        out.unlink(missing_ok=True)
        run(['--quiet', '--quick', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (16, 16), f'--quick expected 16x16, got {w}x{h}'

        # --pixel 3,4 produces 1x1 output
        out.unlink(missing_ok=True)
        run(['--quiet', '--pixel', '3,4', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (1, 1), f'--pixel expected 1x1, got {w}x{h}'

        # CSV --pixelbounds and --cropwindow
        out.unlink(missing_ok=True)
        run(['--quiet', '--pixelbounds', '2,6,1,5', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (4, 4), f'--pixelbounds CSV expected 4x4, got {w}x{h}'

        out.unlink(missing_ok=True)
        run(['--quiet', '--cropwindow', '0.25,0.75,0.25,0.75', '--outfile', str(out), str(scene)])
        w, h, _ = read_pfm(out)
        assert (w, h) == (32, 32), f'--cropwindow CSV expected 32x32, got {w}x{h}'

        # Jitter / texture filtering / displacement edge scale flags
        small = root / 'small.pbrt'
        small.write_text(BASE_SCENE.format(w=16, h=12, spp=2), encoding='ascii')
        run(['--quiet', '--disable-pixel-jitter', '--disable-wavelength-jitter',
             '--disable-texture-filtering', '--displacement-edge-scale', '2.0',
             '--outfile', str(out), str(small)])
        assert read_pfm(out)[:2] == (16, 12)

        # --disable-image-textures collapses 4x4 checkerboard to uniform average color
        tex = root / 'checker.pfm'
        write_checker_pfm(tex, 4, 4)
        tex_scene = root / 'tex.pbrt'
        tex_scene.write_text(f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 16
LookAt 0 0 -2  0 0 0  0 1 0
Camera "perspective" "float fov" 45
Sampler "halton" "integer pixelsamples" 2
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "distant" "point3 from" [0 0 -1] "point3 to" [0 0 0] "rgb L" [1 1 1]
Texture "chk" "spectrum" "imagemap" "string filename" ["{tex.name}"]
Material "diffuse" "texture reflectance" "chk"
Shape "trianglemesh" "point3 P" [-5 -5 0  5 -5 0  5 5 0  -5 5 0] "point2 uv" [0 0  1 0  1 1  0 1] "integer indices" [0 1 2 0 2 3]
''', encoding='ascii')
        out_on = root / 'tex_on.pfm'
        out_off = root / 'tex_off.pfm'
        run(['--quiet', '--disable-texture-filtering', '--disable-pixel-jitter',
             '--disable-wavelength-jitter', '--outfile', str(out_on), str(tex_scene)])
        run(['--quiet', '--disable-image-textures', '--disable-pixel-jitter',
             '--disable-wavelength-jitter', '--outfile', str(out_off), str(tex_scene)])
        _, _, von = read_pfm(out_on)
        _, _, voff = read_pfm(out_off)
        span_on = max(von[0::3]) - min(von[0::3])
        span_off = max(voff[0::3]) - min(voff[0::3])
        assert span_on > 0.1, f'expected varied checker texture, span={span_on}'
        assert span_off < 1e-4, f'--disable-image-textures expected uniform color, span_off={span_off} (span_on={span_on})'

        # --force-diffuse changes mirror conductor appearance
        mir = root / 'mir.pbrt'
        mir.write_text(MIRROR_SCENE, encoding='ascii')
        out_m = root / 'mir.pfm'
        out_fd = root / 'mir_fd.pfm'
        run(['--quiet', '--outfile', str(out_m), str(mir)])
        run(['--quiet', '--force-diffuse', '--outfile', str(out_fd), str(mir)])
        _, _, vm = read_pfm(out_m)
        _, _, vfd = read_pfm(out_fd)
        assert vm != vfd, '--force-diffuse did not change mirror conductor render'
        out_fd.unlink()
        result = run(['--quiet', '--nthreads', '1', '--wavefront', '--force-diffuse',
                      '--outfile', str(out_fd), str(mir)], check=False)
        assert result.returncode == 1, result
        assert 'wavefront' in result.stderr and '--force-diffuse' in result.stderr
        assert not out_fd.exists(), 'Rejected wavefront flags produced an image'
        # Unknown flag must fail
        p_unk = run(['--nonexistent-flag-xyz', str(small)], check=False)
        assert p_unk.returncode != 0, 'unknown flag should exit non-zero'

        # --display-server loopback tev test
        def preview(address):
            return run(['--quiet', '--display-server', address, '--outfile', str(out), str(small)])

        _, packets = run_tev_preview(preview, 30)
        check_tev_packets(packets, 16, 12)

        check_render_coord_sys(run, root, fp64)
        check_option_names(run, root)
        check_boolean_options(run, root)
        check_numeric_crops(run, root, fp64)

        if port in ('c', 'zig'):
            # Unsupported compatibility flags emit explicit stderr warnings (0 silent no-ops)
            for args in (
                ['--log-level', 'verbose'],
                ['--log-file', str(root / 'x.log')],
                ['--mse-reference-image', 'ref.exr'],
                ['--mse-reference-out', 'mse.txt'],
                ['--debugstart', '0,0,0'],
                ['--pixelstats'],
                ['--log-utilization'],
                ['--write-partial-images'],
            ):
                p_w = run(['--quiet'] + args + ['--outfile', str(out), str(small)], check=True)
                assert 'warning: option' in p_w.stderr, f'missing warning for {args}: {p_w.stderr!r}'
            for flag in ('--pixelstats', '--log-utilization', '--write-partial-images'):
                bad = run([flag + '=true=ignored', '--help'], check=False)
                assert bad.returncode > 0 and 'invalid' in bad.stderr.lower(), (flag, bad.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--port', choices=('c', 'll', 'minst', 'zig', 'cpp', 'v4o', 'cs'), required=True)
    ap.add_argument('--fp64', action='store_true', help='Use the double-precision camera fixture')
    ap.add_argument('renderer', type=Path)
    args = ap.parse_args()
    run_cli_checks(args.renderer.resolve(strict=True), args.port, fp64=args.fp64)
    print(f'PASS: CLI flags ({args.port}): {args.renderer}')


if __name__ == '__main__':
    main()
