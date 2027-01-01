"""Shared non-PFM diagnostics for the renderer coverage workload."""

from hashlib import sha256
import math
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_film_cli import SCENE, attributes
from check_function import CASES, FILM
from check_render_parity import check_feature_response
from check_sppm import command
from render_cases import decoder_case

# One ZIP chunk and power-of-two dimensions, so a texture lookup at a pixel
# center does not involve resizing or a conversion back to half precision.
WIDTH, HEIGHT = 16, 8
CHANNELS = {
    'rgb': sorted('RGB'),
    'gbuffer': sorted('''R G B Albedo.R Albedo.G Albedo.B P.X P.Y P.Z dzdx dzdy
        N.X N.Y N.Z Ns.X Ns.Y Ns.Z u v Variance.R Variance.G Variance.B
        RelativeVariance.R RelativeVariance.G RelativeVariance.B'''.split()),
    'spectral': sorted('R G B S0.440,000nm S0.520,000nm S0.600,000nm S0.680,000nm'.split()),
}


def scanlines(image, attrs, size):
    """Read the one ZIP scanline block used by these fixtures, including the raw fallback."""
    data = image.read_bytes()
    pos = 8
    for key, value in attrs.items():
        # Skip each name, type, size and value in header order.
        pos = data.index(0, pos + len(key) + 1) + 5 + len(value)
    offset, y, count = struct.unpack_from('<Qii', data, pos + 1)
    if (data[pos] or offset != pos + 9 or y != 0 or count != len(data) - offset - 8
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


def read_exr(image, kind, bits):
    """Check channel layout and payload. Return scanlines and bottom-up Float32 RGB."""
    attrs = attributes(image)
    names = CHANNELS[kind]
    entry = struct.pack('<i4xii', bits // 16, 1, 1)
    channels = b''.join(name.encode('ascii') + b'\0' + entry for name in names) + b'\0'
    window = struct.pack('<4i', 0, 0, WIDTH - 1, HEIGHT - 1)
    expected = {b'channels': channels, b'dataWindow': window, b'displayWindow': window,
                b'compression': b'\x03'}
    if kind == 'spectral':
        expected.update({b'spectralLayoutVersion': b'1.0', b'emissiveUnits': b'W.m^-2.sr^-1'})
    for key, value in expected.items():
        if attrs.get(key) != value:
            raise ValueError(f'{image.name}: wrong {key.decode()} for {kind} FP{bits}')
    row = struct.Struct(f'<{WIDTH}' + ('e' if bits == 16 else 'f'))
    raw = scanlines(image, attrs, row.size * HEIGHT * len(names))
    planes = {name: [] for name in names}
    for i, line in enumerate(row.iter_unpack(raw)):
        planes[names[i % len(names)]].append(line)
    for name, plane in planes.items():
        if not all(math.isfinite(v) for line in plane for v in line):
            raise ValueError(f'{image.name}: non-finite {name}')
        if (name in ('R', 'G', 'B', 'N.Z', 'P.Z', 'Albedo.G') or name.startswith('S0.')):
            if not any(v for line in plane for v in line):
                raise ValueError(f'{image.name}: empty {name}')
    rgb = b''.join(struct.pack('<3f', *(planes[c][y][x] for c in 'RGB'))
                   for y in reversed(range(HEIGHT)) for x in range(WIDTH))
    return raw, rgb


def mse_curve(path, name, fp64):
    lines = path.read_text(encoding='ascii').splitlines()
    rows = [[int(i), float(v)] for i, v in map(str.split, lines)]
    check_mse_curve(rows, name, fp64)
    return rows


def check_mse_curve(rows, name, fp64):
    _, counts, single, wide = CASES[name]
    if tuple(i for i, _ in rows) != counts:
        raise ValueError(f'{name}: wrong MSE sample counts')
    # As in check_function, only the Gaussian fixtures predate the exp/erf change.
    tolerance = (5e-15 if fp64 else 2e-7) if name == 'gaussian' else 0
    for (i, value), expected in zip(rows, wide if fp64 else single, strict=True):
        if not math.isclose(value, expected, rel_tol=0, abs_tol=tolerance):
            raise ValueError(f'{name} at {i} samples: expected MSE {expected}, got {value}')


def diagnostics(renderer, fp64, timeout):
    """Run six film outputs, six MSE reports and five texture readbacks."""
    renderer = Path(renderer).resolve()
    with TemporaryDirectory() as tmp:
        root = Path(tmp)

        def run(scene, target, flags=()):
            src, out = root / 'scene.pbrt', root / target
            src.write_text(scene, encoding='ascii')
            proc = subprocess.run([*command(renderer), '--quiet', '--nthreads', '1', '--seed', '0',
                                   *flags, '--outfile', out, src], cwd=root, capture_output=True,
                                  timeout=timeout)
            if proc.returncode or not out.is_file():
                raise ValueError(f'{target}: exit {proc.returncode}, stderr={proc.stderr[-512:]!r}')
            return out

        films, sources = [], {}
        for kind, names in CHANNELS.items():
            scene = SCENE.format(kind=kind, integrator='path').replace('yresolution" 12', 'yresolution" 8')
            options = (' "integer nbuckets" 4 "float lambdamin" 400 "float lambdamax" 720'
                       if kind == 'spectral' else '')
            for bits in (16, 32):
                settings = f' "bool savefp16" {str(bits == 16).lower()}' + options
                path = run(scene.replace('\n', settings + '\n', 1), f'{kind}-{bits}.exr')
                raw, rgb = read_exr(path, kind, bits)
                films.append(dict(film=kind, bits=bits, channels=names, sha256=sha256(raw).hexdigest()))
                if kind == 'rgb':
                    sources[bits] = path, rgb
                if bits == 32:
                    if not any(abs(value) > 65504 or
                               struct.unpack('<e', struct.pack('<e', value))[0] != value
                               for (value,) in struct.iter_unpack('<f', rgb)):
                        raise ValueError(f'{kind}: FP32 pixels have only half precision')

        curves = {}
        for name, (sampler, *_) in CASES.items():
            options = ' "bool skipbad" false' if name == 'step' else ''
            scene = (FILM + f'Sampler {sampler}\nIntegrator "function" "string function" '
                     f'"{name}"{options}\nWorldBegin\n')
            curves[name] = mse_curve(run(scene, f'{name}.txt'), name, fp64)
            if (root / 'film.exr').exists():
                raise ValueError(f'{name}: unexpected film output')

        # Feed the renderer its own EXR and a separately decoded, lossless
        # representation of the same texels. A shared white map must differ.
        roundtrip, white = [], None
        for bits, (source, rgb) in sources.items():
            control = f'control-{bits}.pfm', f'PF\n{WIDTH} {HEIGHT}\n-1\n'.encode('ascii') + rgb
            case = decoder_case(f'image/exr/{bits}', WIDTH, HEIGHT, (source.name, b''), control)
            for name, data in case.files[1:]:
                (root / name).write_bytes(data)

            def lookup(text, target):
                return read_exr(run(text, target, case.flags), 'rgb', 32)[1]

            if white is None:
                white = lookup(case.contrast, 'white.exr')
            actual = lookup(case.text, f'lookup-{bits}.exr')
            expected = lookup(case.control, f'expected-{bits}.exr')
            check_feature_response(case, actual, expected, white)
            roundtrip.append(dict(bits=bits, sha256=sha256(actual).hexdigest()))
        return dict(exr=films, functions=curves, roundtrip=roundtrip)
