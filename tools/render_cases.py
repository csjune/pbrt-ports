"""Portable, synthetic pbrt inputs for exact image comparisons.

Each case is a complete scene and a set of CLI arguments. Keep the generator
independent of the implementation being measured. Seeds select particular
light, intersection and medium paths, including rare grazing shadow rays.
"""

from dataclasses import dataclass, replace
from functools import cache
from math import prod
from pathlib import Path
import struct
import zlib

from check_sppm import SCENE as PHOTON_ROOM
from parity_cases import LENS, THREE, room


@dataclass(frozen=True)
class Case:
    name: str
    text: str
    seeds: tuple = (0,)
    flags: tuple = ()
    size: tuple = (24, 16)
    replay: bool = False
    probabilities: tuple = ()
    mask: str = ''
    control: str = ''
    control_seed: int | None = None
    files: tuple = ()
    contrast: str = ''
    seed_key: tuple = ()


WAVE = ('--wavefront',)
FOG = ('MakeNamedMedium "fog" "string type" "homogeneous" '
       '"rgb sigma_s" [0.15 0.15 0.15] "rgb sigma_a" [0.10 0.10 0.10]')
GRID = ('"uniformgrid" "integer nx" 2 "integer ny" 2 "integer nz" 2 '
        '"float density" [1 0.2 0.5 0.3 0.2 0.7 1 0.9] '
        '"point3 p0" [-6 -1 -6] "point3 p1" [5 5 4]')
POINT = 'LightSource "point" "point3 from" [-0.5 4 0] "rgb I" [22 21 20]'
DISTANT = 'LightSource "distant" "point3 from" [-0.5 4 -1] "rgb L" [1 1.1 1.2]'
AREA = 'AreaLightSource "diffuse" "rgb L" [12 10 8] "bool twosided" true'
TRIANGLE = 'Shape "trianglemesh" "point3 P" [-2 4 -1  1 4 -1  1 4 1] "integer indices" [0 1 2]'
DISK = '''Translate 0 4 0
Rotate -90 1 0 0
Shape "disk" "float radius" 2'''
FLOOR = '''
AttributeBegin
    Material "diffuse" "rgb reflectance" [0.4 0.25 0.7]
    Shape "trianglemesh" "point3 P" [-9 0 -9  9 0 -9  9 0 9 -9 0 9]
        "integer indices" [0 2 1 0 3 2]
AttributeEnd
AttributeBegin
    Translate 0 1 0
    Material "diffuse" "rgb reflectance" [0.72 0.59 0.32]
    Shape "sphere" "float radius" 1
AttributeEnd
'''


def medium_scene(medium, light, *, boundary='"fog" "fog"', objects=FLOOR):
    return f'''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 0 1.6 -5  0 0.95 0.5  0 1 0
{medium}
MediumInterface "fog" "fog"
Camera "perspective" "float fov" 36
Sampler "sobol" "integer pixelsamples" 32
{{integrator}}
WorldBegin
MediumInterface {boundary}
{light}
{objects}'''


def slabs(kind):
    # The camera and light can lie in different media, even on a path
    # that has no scattering surface between them and the receiver.
    boundaries = {
        'vacuum': '',
        'fixed': '',
        'interface': '''AttributeBegin
Material "interface"
Shape "disk" "float height" 0.5 "float radius" 8
AttributeEnd''',
        'layers': '''AttributeBegin
Material "interface"
MediumInterface "" "fog"
Shape "disk" "float height" 1.5 "float radius" 8
MediumInterface "fog" ""
Shape "disk" "float height" 2.5 "float radius" 8
AttributeEnd''',
    }
    medium = {'vacuum': '"" ""', 'layers': '"" ""'}.get(kind, '"fog" ""')
    near_light = kind in ('fixed', 'vacuum')
    return f'''Film "rgb" "bool savefp16" false "integer xresolution" 19 "integer yresolution" 13
PixelFilter "box"
LookAt 0 0 0  0 0 1  0 1 0
MakeNamedMedium "fog" "string type" "homogeneous" "rgb sigma_s" [0 0 0] "rgb sigma_a" [0.25 0.25 0.25]
Camera "perspective" "float fov" 24
Sampler "independent" "integer pixelsamples" 32
{{integrator}}
WorldBegin
{boundaries[kind]}
LightSource "point" "point3 from" [0 0 {0 if near_light else 1}] "rgb I" [30 30 30]
MediumInterface {medium}
Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]
Shape "disk" "float height" {2 if near_light else 3} "float radius" 8
'''


def media():
    aniso = FOG + ' "float g" 0.68'
    grid = aniso.replace('"homogeneous"', GRID)
    spectral = ('MakeNamedMedium "fog" "string type" "homogeneous" "float g" 0.68 '
                '"rgb sigma_s" [0.35 0.15 0.3] "rgb sigma_a" [0.13 0.6 0.01]')
    finite = aniso.replace('"homogeneous"', '"uniformgrid" "integer nx" 1 "integer ny" 1 '
                           '"integer nz" 1 "float density" [1] '
                           '"point3 p0" [-6 -1 -6] "point3 p1" [5 5 4]')
    colored = ('MakeNamedMedium "fog" "string type" "homogeneous" '
               '"rgb sigma_s" [0.10 0.15 0.2] "rgb sigma_a" [0.15 0.10 0.05]')
    area = f'AttributeBegin\n{AREA}\n{TRIANGLE}\nAttributeEnd'
    scenes = {
        'scatter': medium_scene(FOG, POINT, objects=''),
        'anisotropic': medium_scene(aniso, POINT),
        'grid': medium_scene(grid, POINT),
        'spectral': medium_scene(spectral, POINT),
        'distant': medium_scene(aniso, DISTANT),
        'finite-distant': medium_scene(finite, DISTANT),
        'area-in': medium_scene(colored, area, boundary='"fog" ""'),
        'area-out': medium_scene(colored, area, boundary='"" "fog"'),
        'area-disk': medium_scene(colored, area.replace(TRIANGLE, DISK), boundary='"fog" ""'),
        'camera-only': medium_scene(FOG, POINT, boundary='"" ""', objects='').replace(
            '{integrator}', 'MediumInterface "" ""\n{integrator}'),
    }
    slab_names = ('fixed', 'vacuum', 'interface', 'layers')
    for name in slab_names:
        scenes[name] = slabs(name)
    for name, template in scenes.items():
        size = (19, 13) if name in slab_names else (24, 16)
        for mode in ('volpath', 'wavefront', 'bdpt', 'mlt'):
            wave = mode == 'wavefront'
            settings = '"volpath"' if wave else f'"{mode}"'
            if mode == 'mlt':
                settings += ' "integer bootstrapsamples" 1024 "integer chains" 16 "integer mutationsperpixel" 32'
            for depth in (1, 3):
                directive = f'Integrator {settings} "integer maxdepth" {depth}'
                text = template.format(integrator=directive)
                yield Case(f'media/{name}/{mode}/d{depth}', text, (11, 12, 13, 14),
                           WAVE if wave else (), size, wave and depth == 3)


    # After a phase event the camera's neighboring rays no longer follow the
    # sampled path. Texture filtering must use a fresh footprint estimate.
    checker = """AttributeBegin
    Scale 0.38 0.38 0.38
    Texture "cells" "spectrum" "checkerboard" "integer dimension" 3
        "rgb tex1" [0.04 0.2 0.68] "rgb tex2" [0.81 0.43 0.06]
AttributeEnd"""
    textured = FLOOR.replace('"rgb reflectance" [0.4 0.25 0.7]', '"texture reflectance" "cells"')
    for name, medium in (('homogeneous', aniso), ('grid', grid)):
        scene = medium_scene(medium, f'{checker}\n{POINT}', objects=textured)
        text = scene.format(integrator='Integrator "volpath" "integer maxdepth" 3')
        yield Case(f'media/phase-filter/{name}', text, (11, 13), replay=True)


def clouds():
    # Put the camera outside the box and give the environment a finite scene
    # bound without introducing a scattering surface for simplevolpath.
    for kind, parameters in (
            ('default', ''),
            ('smooth', '"float wispiness" 0 "rgb sigma_a" [0.1 0.25 0.4] "rgb sigma_s" [0.3 0.2 0.1]'),
            ('spectral', '"float density" 1.75 "float wispiness" 0.625 "float frequency" 3.25 '
                         '"float g" 0.25 "spectrum sigma_a" [440 0.25 640 0.75] '
                         '"spectrum sigma_s" [400 0.5 710 0.75]')):
        for mode in ('simplevolpath', 'volpath', 'wavefront', 'bdpt', 'mlt'):
            integrator = '"volpath"' if mode == 'wavefront' else f'"{mode}"'
            if mode == 'mlt':
                integrator += ' "integer bootstrapsamples" 1024 "integer chains" 16 "integer mutationsperpixel" 32'
            ordered = '"point3 p0" [0 0 0] "point3 p1" [1 1 1]'
            reversed_axes = '"point3 p0" [1 0 1] "point3 p1" [0 1 0]'
            text = f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 12
Translate -2 -1 -2
Scale 4 2 3
MakeNamedMedium "fog" "string type" "cloud" {parameters} {reversed_axes}
Identity
LookAt 0 0 -4  0 0 0  0 1 0
MediumInterface "fog" "fog"
Camera "perspective" "float fov" 30
Sampler "halton" "integer pixelsamples" 8
Integrator {integrator} "integer maxdepth" 3
WorldBegin
LightSource "infinite" "rgb L" [0.45 0.63 0.8]
Material "interface"
Translate 6 0 0
Shape "sphere" "float radius" 1
'''
            control = text.replace(reversed_axes, ordered)
            vacuum = text.replace('MediumInterface "fog" "fog"', 'MediumInterface "" ""')
            yield Case(f'cloud/{kind}/{mode}', text, (5,), WAVE if mode == 'wavefront' else (),
                       (16, 12), replay=mode != 'mlt', control=control, contrast=vacuum)


def custom_spectra():
    # Nonuniform knots, including half wavelengths. The tail goes beyond both
    # the six-pair inline shortcut and the end of the visible green band.
    wavelengths = (450, 465.5, 482, 500, 515, 534.5, 550, 570, 590, 612, 620, 635, 650)
    values = (.25, .375, .5, .25, .125, .25, .5, .75, .625, .375, .5, .625, .75)
    scatter = FOG.replace('"rgb sigma_s" [0.15 0.15 0.15]', '"spectrum sigma_s" {spd}')
    fog = medium_scene(scatter, POINT).replace('{integrator}', 'Integrator "volpath" "integer maxdepth" 3')
    templates = {
        'glass': room('Material "dielectric" "spectrum eta" {spd}'),
        'metal-eta': room('Material "conductor" "spectrum eta" {spd} "spectrum k" "metal-Ag-k"'),
        'metal-k': room('Material "conductor" "spectrum eta" "metal-Ag-eta" "spectrum k" {spd}'),
        'diffuse': room('Material "diffuse" "spectrum reflectance" {spd}'),
        'texture': room('Texture "patch" "spectrum" "constant" "spectrum value" {spd}\n'
                        '    Material "diffuse" "texture reflectance" "patch"'),
        'emitter': room(lights='LightSource "point" "point3 from" [1 3 -2] "spectrum I" {spd}'),
        'portal': room(lights='LightSource "infinite" "spectrum L" {spd} '
                              '"point3 portal" [-2 0 -3  2 0 -3  2 4 -3  -2 4 -3]'),
        'coating': room('Material "coateddiffuse" "float thickness" 0.5 "spectrum albedo" {spd}'),
        'hair': room('Material "hair" "spectrum sigma_a" {spd}'),
        'bilerp': room('Texture "patch" "spectrum" "bilerp" "spectrum v00" {spd}\n'
                       '    Material "diffuse" "texture reflectance" "patch"'),
        'medium': fog,
    }
    for name, template in templates.items():
        offset = 1 if name == 'glass' else 0
        table = [(w, v + offset) for w, v in zip(wavelengths, values, strict=True)]
        data = '\n'.join(f'{w} {v}' for w, v in table) + '\n'
        file_scene = template.format(spd='"samples.spd"')
        files = (('samples.spd', data.encode('ascii')),)

        def inline(pairs):
            return template.format(spd='[' + ' '.join(f'{w} {v}' for w, v in pairs) + ']')

        # Padding the table with constant endpoint values must change the
        # result, as must dropping the last seven pairs of the original.
        extended = [(360, table[0][1]), *table, (830, table[-1][1])]
        yield Case(f'spectrum/{name}/bounds', file_scene, (5,), files=files,
                   control=inline(table), contrast=inline(extended))
        yield Case(f'spectrum/{name}/tail', inline(table), (7,), files=files,
                   control=file_scene, contrast=inline(table[:6]))


def density_ramp(offset):
    """One 8^3 NanoVDB 32.3.3 leaf, voxel size 0.5, density 1 + index x."""
    magic, version = b'NanoVDB0', (32 << 21) | (3 << 10) | 3
    tree, root, upper = 672, 736, 832
    lower = upper + 270400
    leaf = lower + 33856
    size = leaf + 2144
    bounds = (offset, 0, 0, offset + 4, 4, 4)
    name_hash = 0
    for c in b'density':
        name_hash = 67 * name_hash + c

    # File header and metadata for one uncompressed float fog grid.
    header = bytearray(200)
    struct.pack_into('<8sIHH4QII6d6i3d5I', header, 0, magic, version, 1, 0,
                     size, size, name_hash, 512, 1, 2, *bounds, 0, 0, 0, 7, 7, 7,
                     .5, .5, .5, 8, 1, 1, 1, 1)
    struct.pack_into('<I8s', header, 188, version, b'density')
    # GridData flags specify bounding boxes, min/max and breadth-first order.
    data = bytearray(size)
    struct.pack_into('<8sq4IQ8s', data, 0, magic, -1, version, 38, 0, 1, size, b'density')
    for fmt, start in [('f', 296), ('d', 384)]:
        struct.pack_into('<22' + fmt, data, start, .5, 0, 0, 0, .5, 0, 0, 0, .5,
                         2, 0, 0, 0, 2, 0, 0, 0, 2, offset, 0, 0, 1)
    struct.pack_into('<9dII', data, 560, *bounds, .5, .5, .5, 2, 1)

    # Tree node offsets are relative to the tree. Each internal node stores
    # a relative pointer to its only child at slot zero.
    struct.pack_into('<4Q3I12xQ', data, tree, leaf - tree, lower - tree, upper - tree,
                     root - tree, 1, 1, 1, 512)
    struct.pack_into('<4I3f', data, root + 12, 7, 7, 7, 1, 0, 1, 8)
    struct.pack_into('<q', data, root + 72, upper - root)
    for node, child, mask_size in [(upper, lower, 4096), (lower, leaf, 512)]:
        struct.pack_into('<4I', data, node + 12, 7, 7, 7, 2)
        data[node + 32 + mask_size] = 1
        stats = node + 32 + 2 * mask_size
        struct.pack_into('<2f24xq', data, stats, 1, 8, child - node)
    struct.pack_into('<4B64s2f', data, leaf + 12, 7, 7, 7, 2, b'\xff' * 64, 1, 8)
    for x in range(8):
        struct.pack_into('<64f', data, leaf + 96 + 256 * x, *([1 + x] * 64))
    return bytes(header + data)


def nanovdb(fp64):
    # The inverse scene translation cancels the grid translation. The pixel
    # centers on the orthographic rays have exact binary x coordinates.
    # In FP64 the translation itself lies between adjacent binary32 numbers.
    offset = 100000004 if fp64 else 4
    files = (('offset.nvdb', density_ramp(offset)), ('origin.nvdb', density_ramp(0)))

    def scene(x, filename):
        return f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 8
PixelFilter "box"
Translate {-x} 0 0
MakeNamedMedium "fog" "string type" "nanovdb" "string filename" "{filename}"
    "rgb sigma_s" [0 0 0] "float scale" 0.075
Identity
MediumInterface "fog" "fog"
Camera "orthographic" "float screenwindow" [0 4 0 4]
Sampler "independent" "integer pixelsamples" 32
Integrator "volpath" "integer maxdepth" 1
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''

    text = scene(offset, 'offset.nvdb')
    vacuum = text.replace('MediumInterface "fog" "fog"', 'MediumInterface "" ""')
    for mode, flags in [('volpath', ()), ('wavefront', WAVE)]:
        yield Case(f'nanovdb/{mode}', text, (7,), (*flags, '--disable-pixel-jitter'),
                   (16, 8), replay=True, files=files, control=scene(0, 'origin.nvdb'),
                   contrast=vacuum)


# These six tilted emitters produce a different SAH split if cone unions
# above a bucket are accumulated from right to left. Each tuple gives the
# translation, angle and axis, RGB radiance, and disk radius.
EMITTERS = (
    ('-0.54878 2.25110 2.37222', '63.58197 -0.54968 -0.94181 -0.76670', '5.09842 16.48745 31.66482', 0.03291),
    ('1.16106 1.66234 -0.36971', '248.80234 -0.34776 -0.85289 0.68305', '3.67311 2.33513 3.11862', 0.23368),
    ('2.75354 0.68778 0.95190', '348.94734 -0.92999 -0.22824 -0.04544', '6.11612 8.34127 8.01007', 0.33257),
    ('-2.70477 2.72538 2.10023', '157.04778 -0.92433 0.42716 0.47409', '10.58403 26.59237 20.21481', 0.24564),
    ('0.53984 2.24591 -1.40043', '163.96054 0.58812 0.36751 -0.30819', '26.87738 1.49158 5.11689', 0.30047),
    ('-1.66112 0.35252 1.72073', '232.77986 0.08640 0.98933 -0.28664', '3.65746 10.95016 26.83400', 0.09569),
)


def image_lights():
    # Each fixture has one emitter. Without it the room must be black.
    lights = {
        'projector': '''Translate 0 1.9 -2
Rotate 21 1 0 0
LightSource "projection" "string filename" "odd.png" "float fov" 73''',
        'goniometric': '''Translate 0 3 -1
Rotate 37 0 1 0
LightSource "goniometric" "string filename" "map.pfm" "rgb I" [0.9 0.8 0.7]''',
        'goniometric-gray': '''Translate 0 3 -1
LightSource "goniometric" "string filename" "gray.png"''',
        'area': '''Translate 0 3 -1
AreaLightSource "diffuse" "string filename" "odd.png" "bool twosided" true
Shape "sphere" "float radius" .7''',
        'sky': 'LightSource "infinite" "string filename" "map.pfm"',
        'sky-srgb': 'LightSource "infinite" "string filename" "rgb.png"',
        'sky-linear': 'LightSource "infinite" "string filename" "linear.qoi"',
        'portal-blackbody': ('LightSource "infinite" "blackbody L" 6500 '
                             '"point3 portal" [-2 0 -3  2 0 -3  2 4 -3  -2 4 -3]'),
        'portal': ('LightSource "infinite" "string filename" "map.pfm" '
                   '"point3 portal" [-2 0 -3  2 0 -3  2 4 -3  -2 4 -3]'),
    }
    for name, light in lights.items():
        parameter = 'illuminance' if name.startswith(('sky', 'portal')) else 'power'
        for setting in ('scale', parameter):
            emitter, suffix, shape = light.partition('\nShape ')
            source = f'AttributeBegin\n{emitter} "float {setting}" 23{suffix}{shape}\nAttributeEnd'
            for mode in ('path', 'wavefront', 'bdpt', 'lightpath'):
                wave = mode == 'wavefront'
                scene = room(integrator='volpath' if wave else mode)
                text = scene.partition('WorldBegin')[0] + 'WorldBegin\n' + source + FLOOR
                yield Case(f'image-light/{name}/{setting}/{mode}', text, (8, 19),
                           WAVE if wave else (), replay=wave)


def lights():
    disks = '\n'.join(f'''AttributeBegin
    Translate {position}
    Rotate {rotation}
    AreaLightSource "diffuse" "rgb L" [{color}]
    Shape "disk" "float radius" {radius}
AttributeEnd''' for position, rotation, color, radius in EMITTERS)
    spots = '\n'.join(f'LightSource "spot" "point3 from" [{p}] "point3 to" [0 0 0] '
                      f'"rgb I" [{color}] "float coneangle" {20 + i * 7}'
                      for i, (p, _, color, _) in enumerate(EMITTERS))
    for name, sources in (('disk', disks), ('spot', spots), ('combined', disks + '\n' + THREE + '\n' + spots)):
        for sampler in ('bvh', 'power', 'exhaustive', 'uniform'):
            text = room(lights=sources, options=f'"string lightsampler" "{sampler}"')
            yield Case(f'light/{name}/{sampler}', text, (71, 83), replay=sampler == 'bvh')

    # With one bounded branch, the two normalizations of a distant light
    # begin to differ in FP32 at five lights. Image lights also exercise the
    # reverse PMF during MIS, including the FP64 path.
    for count in (1, 2, 5, 9, 13):
        distant = '\n'.join(f'LightSource "distant" "point3 from" [{i-3} 4 {i%3-1}] '
                            f'"rgb L" [0.27 0.46 {i+1}]' for i in range(count))
        env = '\n'.join(f'''AttributeBegin
    Rotate {i*23} 0 1 0
    LightSource "infinite" "string filename" "map.pfm" "float scale" {1+i*0.1:.6f}
AttributeEnd''' for i in range(count))
        yield Case(f'light/distant/{count}', room(lights=distant), (83,))
        for method in ('path', 'volpath', 'wavefront'):
            wave = method == 'wavefront'
            text = room(lights=env, integrator='volpath' if wave else method)
            yield Case(f'light/maps/{count}/{method}', text, (41,), WAVE if wave else ())
    for temp in (1800, 2300, 5000, 6000, 11400):
        emission = f'"blackbody L" [{temp}]'
        yield Case(f'light/blackbody/{temp}/area', room().replace('"rgb L" [12 10 8]', emission), (3,))
        yield Case(f'light/blackbody/{temp}/sky', room(lights='LightSource "infinite" ' + emission), (3,))


def png(w, h, channels, rows, *, bits=8, palette=None, transparency=None):
    """Encode PNG scanlines, including the filter byte at each row start."""
    def chunk(kind, data):
        crc = zlib.crc32(kind + data)
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', crc)

    color_type = 3 if palette else {1: 0, 2: 4, 3: 2, 4: 6}[channels]
    header = struct.pack('>IIBBBBB', w, h, bits, color_type, 0, 0, 0)
    data = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
    if palette:
        data += chunk(b'PLTE', palette)
    if transparency is not None:
        data += chunk(b'tRNS', transparency)
    data += chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')
    return data


@cache
def map_bytes():
    """Build immutable scene assets once per process, without image libraries."""
    maps = [('offset.ply', PLY.encode('ascii'))]
    values = [0.01 + ((5 + 53*x + 87*y + 49*k + 67*x*y + 13*x*k + 7*y*k) % 481) / 512
              for y in range(16) for x in range(16) for k in range(3)]
    maps.append(('map.pfm', b'PF\n16 16\n-1\n' + struct.pack('<768f', *values)))

    # QOI_OP_RGB gives exact byte codes without an encoder dependency.
    # The linear colorspace flag exercises division by 255 in Float.
    linear = bytearray(struct.pack('>4sIIBB', b'qoif', 8, 8, 3, 1))
    for i in range(64):
        linear.extend((0xfe, (17 + 7 * i) % 256, (98 + 3 * i) % 256, (143 + 11 * i) % 256))
    maps.append(('linear.qoi', bytes(linear) + b'\0' * 7 + b'\1'))

    # Repeated 4 by 4 blocks lie on a quantization boundary at mip level 2.
    alpha = (115, 232, 120, 37, 126, 178, 49, 133, 57, 115, 7, 201, 91, 236, 175, 72)
    for name, w, h, channels in (('rgb', 8, 8, 3), ('odd', 13, 7, 3),
                                 ('gray', 16, 16, 1), ('rgba', 16, 16, 4),
                                 ('alpha', 4, 4, 4), ('alpha-tiles', 32, 128, 4),
                                 ('alpha-half', 2, 2, 4), ('normal', 8, 8, 3),
                                 ('normal-odd', 13, 7, 3), ('normal-rgba', 8, 8, 4)):
        rows = bytearray()
        for y in range(h):
            rows.append(0)  # PNG filter type None
            for x in range(w):
                for k in range(channels):
                    if name == 'alpha-half' and k == 3:
                        # The final pack multiplies in Float. This gives 131 in FP64
                        # and 132 in FP32 after the required float mip accumulation.
                        rows.append(131 + y)
                    elif name.startswith('normal') and k < 3:
                        base = 186 if k == 2 else 93
                        rows.append(base + (37*x + 13*y + 59*k + 17*x*y) % 69)
                    elif k == 3 and name.startswith('alpha') and (x // 4 + y // 4) % 2 == 0:
                        rows.append(alpha[(y % 4) * 4 + x % 4])
                    else:
                        rows.append(10 + (13 + 53*x + 87*y + 43*k + 19*y*x + 17*y*k + 29*x*k) % 244)
        maps.append((f'{name}.png', png(w, h, channels, rows)))
    return tuple(maps)


def write_maps(root):
    for name, data in map_bytes():
        (root / name).write_bytes(data)


def textures(fp64=False):
    for image in ('rgb.png', 'gray.png', 'rgba.png', 'odd.png', 'map.pfm'):
        scalar = image == 'gray.png'
        kind = 'float' if scalar else 'spectrum'
        material = ('Material "dielectric" "texture roughness" "map"' if scalar else
                    'Material "diffuse" "texture reflectance" "map"')
        for wrap in ('repeat', 'clamp', 'black'):
            for filt in ('point', 'bilinear', 'trilinear', 'ewa'):
                lookup = f'''Texture "map" "{kind}" "imagemap" "string filename" "{image}"
    "string filter" "{filt}" "string wrap" "{wrap}" "float uscale" 1.8 "float vscale" 1.15
    "float udelta" -0.13 "float vdelta" 0.27'''
                text = room(material).replace('WorldBegin', 'WorldBegin\n' + lookup)
                if not scalar:
                    text = text.replace('"rgb reflectance" [0.6 0.65 0.7]', '"texture reflectance" "map"')
                yield Case(f'texture/{image}/{filt}/{wrap}', text, (3,))

    def encoded(image, filt, encoding):
        kind = 'float' if image == 'gray.png' else 'spectrum'
        lookup = f'''Texture "map" "{kind}" "imagemap" "string filename" "{image}"
    "string filter" "{filt}" "string encoding" "{encoding}"
    "float uscale" 0.85 "float vscale" 0.83 "float udelta" -0.09 "float vdelta" 0.064'''
        material = ('Material "diffuse" "texture displacement" "map"' if kind == 'float'
                    else 'Material "diffuse" "texture reflectance" "map"')
        return room(material).replace('WorldBegin', 'WorldBegin\n' + lookup)

    for encoding in ('linear', 'gamma 1.8', 'gamma 2.2'):
        for image in ('rgb.png', 'odd.png', 'gray.png'):
            for filt in ('point', 'bilinear', 'trilinear', 'ewa'):
                label = encoding.replace(' ', '-')
                yield Case(f'texture/encoding/{label}/{image}/{filt}', encoded(image, filt, encoding), (3,))

    # An unused texture must not change the transfer curve for a later lookup.
    # In FP32 each pair denotes one exponent, so use gamma 1 for the contrast.
    for order, first, target in (('lower-first', '2', '2.0000001'), ('upper-first', '3.0000001', '3')):
        control = encoded('rgb.png', 'point', 'gamma ' + target)
        other = ('Texture "other" "spectrum" "imagemap" "string filename" "rgb.png" '
                 f'"string filter" "point" "string encoding" "gamma {first}"')
        text = control.replace('WorldBegin', 'WorldBegin\n' + other)
        contrast = encoded('rgb.png', 'point', 'gamma ' + (first if fp64 else '1'))
        yield Case(f'texture/gamma-cache/{order}', text, (3,), replay=True,
                   control=control, contrast=contrast)

    # A single rounded byte normal can reseed the layered material's random walk.
    for image in ('normal.png', 'normal-odd.png', 'normal-rgba.png'):
        for material in ('diffuse', 'coateddiffuse', 'dielectric'):
            surface = f'Material "{material}" "string normalmap" "{image}"'
            if material != 'diffuse':
                surface += ' "float roughness" 0.13'
            for mode in ('path', 'volpath', 'wavefront'):
                wave = mode == 'wavefront'
                text = room(surface, integrator='volpath' if wave else mode)
                yield Case(f'texture/normal/{image}/{material}/{mode}', text, (3,), WAVE if wave else ())
    for image, scale in (('alpha.png', 14), ('alpha-tiles.png', 1), ('alpha-half.png', 44)):
        for filt in ('bilinear', 'trilinear', 'ewa'):
            lookup = f'''Texture "map" "float" "imagemap" "string filename" "{image}"
    "string filter" "{filt}" "float uscale" {scale} "float vscale" {scale}'''
            for usage in ('roughness', 'displacement'):
                material = ('Material "dielectric" "texture roughness" "map"' if usage == 'roughness'
                            else 'Material "diffuse" "texture displacement" "map"')
                text = room(material).replace('WorldBegin', 'WorldBegin\n' + lookup)
                yield Case(f'texture/{image}/{filt}/{usage}', text, (3,))
    for image in ('rgb.png', 'map.pfm'):
        file = f'"string filename" "{image}"'
        area = room().replace('"rgb L" [12 10 8]', file + ' "float scale" 9')
        yield Case(f'texture/{image}/area', area, (3,))
        projector = f'''AttributeBegin
LookAt 1 3 -1 0 0 0 0 1 0
LightSource "projection" {file} "float fov" 80
AttributeEnd'''
        yield Case(f'texture/{image}/projector', room(lights=projector), (3,))


def texels():
    """Isolate NPOT edge taps from unrelated differences in shading math."""
    # A constant 13 x 7 source resizes to 16 x 8. With black wrap the normalized
    # four-tap Lanczos weights inside the first and last columns sum to
    # 0.93165505, and to 0.95630655 in the first and last rows. Apply the
    # product before rounding once. Clamp and repeat preserve the source color.
    colors = {'inside': (255, 197, 113), 'x': (238, 184, 105), 'y': (244, 188, 108),
              'corner': (227, 176, 101), 'outside': (0, 0, 0)}
    source = png(13, 7, 3, (b'\0' + bytes(colors['inside']) * 13) * 7)
    samples = {
        'center': (8, 4, 'inside'), 'left': (0, 4, 'x'), 'right': (15, 4, 'x'),
        'top': (8, 0, 'y'), 'bottom': (8, 7, 'y'), 'tl': (0, 0, 'corner'),
        'tr': (15, 0, 'corner'), 'bl': (0, 7, 'corner'), 'br': (15, 7, 'corner'),
        'outside-x': (-1, 4, 'outside'), 'outside-y': (8, 8, 'outside'),
    }

    def scene(file, u=.5, v=.5, wrap='repeat', filt='point'):
        lookup = f'''Texture "tile" "spectrum" "imagemap" "string filename" "{file}.png"
    "string encoding" "linear" "string filter" "{filt}" "string wrap" "{wrap}"
    "float uscale" 0 "float vscale" 0 "float udelta" {u} "float vdelta" {1-v}'''
        text = room('Material "diffuse" "texture reflectance" "tile"')
        return text.replace('WorldBegin', 'WorldBegin\n' + lookup)

    def solid(label):
        return png(1, 1, 3, b'\0' + bytes(colors[label]))

    for wrap in ('black', 'clamp', 'repeat'):
        for name, (x, y, expected) in samples.items():
            if wrap != 'black':
                if name not in ('tl', 'outside-x'):
                    continue
                expected = 'inside'
            contrast = 'inside' if expected == 'outside' else 'outside'
            assets = (('source.png', source), ('expected.png', solid(expected)),
                      ('contrast.png', solid(contrast)))
            for filt in ('point', 'bilinear', 'trilinear', 'ewa'):
                text = scene('source', (x + .5) / 16, (y + .5) / 8, wrap, filt)
                yield Case(f'texel/{wrap}/{name}/{filt}', text, (3,), files=assets,
                           control=scene('expected'), contrast=scene('contrast'))


def patterns():
    # Exercise transformed mappings and both classes of the texture evaluator.
    # Move the mapping origin off the floor to avoid its coordinate singularity.
    rgb = '"rgb tex1" [0.13 0.43 0.77] "rgb tex2" [0.61 0.32 0.15]'
    scalar = '"float tex1" 0.07 "float tex2" 0.81'
    kinds = {
        'wrinkled': ('float', '"wrinkled" "integer octaves" 5 "float roughness" 0.65'),
        'windy': ('float', '"windy"'),
        'fbm': ('float', '"fbm" "integer octaves" 4 "float roughness" 0.42'),
        'marble': ('spectrum', '"marble" "float scale" 5 "float variation" 0.36'),
        'stack': ('spectrum', f'"mix" {rgb} "texture amount" "weight"'),
    }
    for category, pair in (('float', scalar), ('spectrum', rgb)):
        kinds['direction/' + category] = (category, f'"directionmix" {pair} "vector3 dir" [0.24 0.95 0.19]')
        kinds['checker3/' + category] = (category, f'"checkerboard" "integer dimension" 3 {pair}')
        for coords in ('uv', 'planar', 'spherical', 'cylindrical'):
            mapping = f'"string mapping" "{coords}"'
            if coords == 'uv':
                mapping += ' "float uscale" -4.5 "float vscale" 8.25 "float vdelta" -0.6'
            elif coords == 'planar':
                mapping += ' "vector3 v1" [0.94 0.77 -0.29] "vector3 v2" [0.1 0.28 0.85]'
            for kind, fields in (
                ('checkerboard', pair),
                ('dots', pair.replace('tex1', 'inside').replace('tex2', 'outside')),
                ('bilerp', pair.replace('tex1', 'v00').replace('tex2', 'v10')),
                ('imagemap', '"string filename" "odd.png" "string filter" "ewa" "float maxanisotropy" 1.5'),
            ):
                kinds[f'{kind}/{coords}/{category}'] = (category, f'"{kind}" {fields} {mapping}')
    for name, (category, spec) in kinds.items():
        weight = ('Texture "weight" "float" "bilerp" "float v01" 0.75 "float v11" 0.55'
                  if name == 'stack' else '')
        lookup = f'''AttributeBegin
Translate 0.26 0.13 0.42
Rotate 37 1 2 3
Scale 0.85 0.42 1.3
{weight}
Texture "map" "{category}" {spec}
AttributeEnd'''
        material = ('Material "diffuse" "texture displacement" "map"' if category == 'float'
                    else 'Material "diffuse" "texture reflectance" "map"')
        if category == 'float' and name.split('/')[0] in ('direction', 'dots', 'checkerboard', 'checker3'):
            # A direction or a checker interval can be constant over a bump stencil.
            material = 'Material "conductor" "texture roughness" "map"'
        for mode in ('path', 'wavefront'):
            wave = mode == 'wavefront'
            text = room(material, integrator='volpath' if wave else mode)
            text = text.replace('WorldBegin', 'WorldBegin\n' + lookup)
            yield Case(f'pattern/{name}/{mode}', text, (59,), WAVE if wave else ())

    # The facet points along -Z while its smooth shading frame is tilted.
    # DirectionMix should choose the second reflectance and first roughness.
    smooth = '''Texture "r" "spectrum" "directionmix" "vector3 dir" [0 1 0]
    "rgb tex1" [0.85 0.05 0.15] "rgb tex2" [0.05 0.8 0.25]
Texture "alpha" "float" "directionmix" "vector3 dir" [0 0 1]
    "float tex1" 0.25 "float tex2" 0.75
Material "coateddiffuse" "texture reflectance" "r" "texture roughness" "alpha"'''
    mesh = '''Shape "trianglemesh" "point3 P" [-1 -0.7 0   0 1.5 0   1 -0.7 0]
    "normal N" [0 0.6 -0.8   0 0.6 -0.8   0 0.6 -0.8] "integer indices" [0 1 2]'''
    text = room(smooth).replace('Shape "sphere" "float radius" 0.8', mesh)
    yield Case('pattern/direction/smooth', text, (59,))


def moving():
    # Exercise animated primitives directly and through a separately transformed instance.
    mesh = ('Shape "trianglemesh" "point3 P" [-1 -1 0  1 -1 0  1 1 0  -1 1 0] '
            '"integer indices" [0 1 2 0 2 3]')
    motion = '''ActiveTransform StartTime
Translate -0.3 0 0
Rotate 19 0 1 0
ActiveTransform EndTime
Translate 0.42 0.11 0.29
Rotate -27 0 1 0
Scale 1.1 0.83 0.93
ActiveTransform All'''
    for label, shape in (('mesh', mesh), ('sphere', 'Shape "sphere" "float radius" 0.8')):
        for kind in ('primitive', 'instance', 'both'):
            definition = ''
            geometry = motion + '\n' + shape
            if kind != 'primitive':
                body = geometry if kind == 'both' else shape
                definition = f'ObjectBegin "object"\nMaterial "diffuse" "rgb reflectance" [0.42 0.42 0.42]\n{body}\nObjectEnd\n'
                geometry = motion + '\nObjectInstance "object"'
            for mode in ('path', 'wavefront', 'bdpt'):
                wave = mode == 'wavefront'
                scene = room(integrator='volpath' if wave else mode)
                scene = scene.replace('Shape "sphere" "float radius" 0.8', geometry)
                scene = scene.replace('WorldBegin\n', 'WorldBegin\n' + definition)
                for coord in ('world', 'cameraworld', 'camera'):
                    text = f'Option "rendercoordsys" "{coord}"\n' + scene
                    yield Case(f'motion/{label}/{kind}/{mode}/{coord}', text, (23,), WAVE if wave else ())


def medium_boundary_motion():
    # The camera starts in fog. An interface exits into vacuum before
    # the ray reaches a sphere that has moved completely out of view.
    text = '''Option "rendercoordsys" "world"
Film "rgb" "bool savefp16" false "integer xresolution" 12 "integer yresolution" 12
PixelFilter "box"
TransformTimes 0 0.25
LookAt 0 0 -5  0 0 0  0 1 0
MakeNamedMedium "fog" "string type" "homogeneous" "rgb sigma_a" [0.01 0.01 0.01] "rgb sigma_s" [0 0 0]
MediumInterface "fog" "fog"
Camera "perspective" "float fov" 12 "float shutteropen" 0.5 "float shutterclose" 1
Sampler "sobol" "integer pixelsamples" 4
Integrator "volpath" "integer maxdepth" 2
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
AttributeBegin
MediumInterface "fog" ""
Material "interface"
Translate 0 0 -3
Shape "disk" "float radius" 3
AttributeEnd
AttributeBegin
Material "diffuse" "rgb reflectance" [0 0 0]
ActiveTransform StartTime
Translate 0 0 0
ActiveTransform EndTime
Translate 8 0 0
ActiveTransform All
Shape "sphere" "float radius" 1.5
AttributeEnd
'''
    # Clamping the motion interval to either side of the shutter
    # exercises both endpoints with the same animated shape.
    final = text.replace('TransformTimes 0 0.25', 'TransformTimes -0.25 0')
    initial = text.replace('TransformTimes 0 0.25', 'TransformTimes 1 1.25')
    for mode, flags in (('volpath', ()), ('wavefront', WAVE)):
        yield Case(f'boundary-time/{mode}', text, (1, 7), flags, (12, 12), replay=True,
                   control=final, contrast=initial)


def subsurface_motion():
    # All camera samples see the final pose. Resetting time to zero anywhere
    # along a subsurface path instead selects the initial pose.
    for kind in ('probe', 'shadow', 'indirect'):
        probe, indirect = kind == 'probe', kind == 'indirect'
        start, end = (8, 0) if probe else (20, 80)
        motion = f'''ActiveTransform StartTime
Translate {start} 0 0
ActiveTransform EndTime
Translate {end} 0 0
ActiveTransform All'''
        light = '30 0 -20' if indirect else '40 0 -40'
        eta = ' "float eta" 1' if indirect else ''
        text = f'''Option "rendercoordsys" "world"
Film "rgb" "bool savefp16" false "integer xresolution" 12 "integer yresolution" 12
PixelFilter "box"
TransformTimes 0 0.25
LookAt 0 0 -5  0 0 0  0 1 0
Camera "perspective" "float fov" 30 "float shutteropen" 0.5 "float shutterclose" 1
Sampler "sobol" "integer pixelsamples" 16
Integrator "volpath" "integer maxdepth" {2 if indirect else 1}
WorldBegin
LightSource "point" "point3 from" [{light}] "rgb I" [12000 10500 9000]
AttributeBegin
Material "subsurface" "string name" "Apple" "float scale" 3 "float roughness" 0{eta}
{motion if probe else ''}
Shape "sphere" "float radius" 1
AttributeEnd
'''
        if probe:
            # Keep the animated primitive in both controls. A static sphere
            # follows a different intersection path with different rounding.
            control = text.replace('TransformTimes 0 0.25', 'TransformTimes -0.25 0')
            contrast = text.replace('TransformTimes 0 0.25', 'TransformTimes 1 1.25')
        else:
            # The panel starts between sphere and light and ends behind both
            # the light and the optional white bounce wall.
            text += f'''AttributeBegin
Material "diffuse" "rgb reflectance" [0 0 0]
{motion}
Shape "trianglemesh" "point3 P" [0 -80 -80  0 -80 80  0 80 80  0 80 -80] "integer indices" [0 1 2  0 2 3]
AttributeEnd
'''
            if indirect:
                # Block direct light at x=29. Only a ray reaching the lit
                # wall at x=40 can illuminate the sphere at depth two.
                text += '''Material "diffuse" "rgb reflectance" [0 0 0]
Shape "trianglemesh" "point3 P" [29 -2 -22  29 -2 -17  29 2 -17  29 2 -22] "integer indices" [0 1 2  0 2 3]
Material "diffuse" "rgb reflectance" [0.9 0.9 0.9]
Shape "trianglemesh" "point3 P" [40 -80 -80  40 -80 80  40 80 80  40 80 -80] "integer indices" [0 1 2  0 2 3]
'''
            control = text.replace(motion, f'Translate {end} 0 0')
            contrast = (control.replace('"integer maxdepth" 2', '"integer maxdepth" 1')
                        if indirect else text.replace(motion, f'Translate {start} 0 0'))
        for mode, flags in (('volpath', ()), ('wavefront', WAVE)):
            yield Case(f'subsurface/{kind}/{mode}', text, (1, 7), flags, (12, 12), replay=True,
                       control=control, contrast=contrast)


def measured_table(phi, theta, wavelengths):
    """A small tensor file with positive, nonconstant BRDF and sampling data."""
    fields = []

    def add(name, shape, values, dtype=10):
        assert len(values) == prod(shape)
        data = bytes(values) if dtype == 1 else struct.pack(f'<{len(values)}f', *values)
        fields.append((name.encode('ascii'), shape, dtype, data))

    def grid(name, shape, base):
        add(name, shape, [base + (i * 37 % 53) / 100 for i in range(prod(shape))])

    add('description', (4,), b'test', 1)
    add('jacobian', (1,), [1], 1)
    for name, axis in (('phi_i', phi), ('theta_i', theta), ('wavelengths', wavelengths)):
        add(name, (len(axis),), axis)
    grid('ndf', (3, 4), .32)
    grid('sigma', (3, 5), .63)
    angles = (len(phi), len(theta))
    grid('vndf', (*angles, 3, 5), .17)
    grid('luminance', (*angles, 4, 4), .21)
    grid('spectra', (*angles, len(wavelengths), 4, 4), .08)

    # Offsets are absolute. Field shapes are ordered from outermost to
    # innermost, with the horizontal coordinate varying fastest.
    header = b'tensor_file\0\1\0' + struct.pack('<I', len(fields))
    offset = len(header) + sum(13 + len(key) + 8 * len(shape) for key, shape, _, _ in fields)
    for key, shape, dtype, data in fields:
        header += struct.pack('<H', len(key)) + key + struct.pack('<HBQ', len(shape), dtype, offset)
        header += struct.pack(f'<{len(shape)}Q', *shape)
        offset += len(data)
    return header + b''.join(data for _, _, _, data in fields)


def measured():
    for name, phi, theta, wavelengths in (
        ('single', (0,), (0,), (500,)),
        ('isotropic', (0,), (0, .2, .8, 1.57), (405, 525, 645, 765)),
        # Widely separated knots expose an intermediate float subtraction.
        ('wide', (0,), (0, .2, .8, 1.57), (362.7, 828.125)),
        # At least 17 wavelengths take the optimized interval search on AVX.
        ('dense', (0,), (0, .4, .8, 1.2, 1.57), tuple(range(360, 831, 10))),
        ('anisotropic', (-3.1415927, -1.38, 0, 1.38, 3.1415927),
         (0, .31, .62, .930001, 1.24, 1.55), (360, 395, 540, 690, 830)),
    ):
        files = (('sample.bsdf', measured_table(phi, theta, wavelengths)),)
        material = 'Material "measured" "string filename" "sample.bsdf"'
        for mode in ('path', 'volpath', 'wavefront', 'bdpt', 'lightpath'):
            wave = mode == 'wavefront'
            scene = room(material, integrator='volpath' if wave else mode)
            yield Case(f'measured/{name}/{mode}', scene, (0, 11), WAVE if wave else (),
                       replay=mode in ('path', 'volpath', 'wavefront'), files=files)


def photon_paths():
    # Keep camera samples fixed so changing the CLI seed must affect photons.
    def scene(photons, radius):
        text = PHOTON_ROOM.format(photons=photons, iterations=8, radius=radius)
        return text.replace('Sampler "sobol"', 'Sampler "sobol" "integer seed" 11')

    # Both sides of the block and batch boundaries.
    for count in (63, 64, 65, 8191, 8192, 8197):
        yield Case(f'integrator/sppm/photons-{count}', scene(count, 1), (7, 19), replay=True)

    # Use enough nearby visible points to exceed 4,096 deposits per block
    # in the dense cases. The final three photons still form a partial block.
    for material in ('conductor', 'dielectric', 'coateddiffuse'):
        for name, photons, radius, size in (('partial', 2051, 1, (24, 16)),
                                             ('dense', 259, 16, (60, 40))):
            text = scene(photons, radius).replace(
                'Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]',
                f'Material "{material}" "float roughness" 0.43')
            text = text.replace('xresolution" 24', f'xresolution" {size[0]}')
            text = text.replace('yresolution" 16', f'yresolution" {size[1]}')
            yield Case(f'integrator/sppm/forced-{material}-{name}', text, (7, 19),
                       ('--force-diffuse',), size, replay=True)


def photon_grids(fp64):
    def scene(radius, depth=6):
        text = PHOTON_ROOM.format(photons=129, iterations=2, radius=radius)
        return text.replace('"integer maxdepth" 6', f'"integer maxdepth" {depth}')

    # A pass with no diffuse receiver must still write its camera contribution.
    sky = scene(1).split('WorldBegin')[0] + 'WorldBegin\nLightSource "infinite" "rgb L" [0.9 0.8 0.7]\n'
    glossy = scene(1).replace('Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]',
                              'Material "dielectric" "float roughness" 0.43')
    yield Case('photon-grid/sky', sky, (0, 7), replay=True)
    yield Case('photon-grid/glossy', glossy, (0, 7), replay=True)

    # Depth one keeps the same camera samples and disables indirect deposits.
    # No photon is close enough in the small cases. At large radii the flux
    # divided by area is too small to affect any output channel.
    direct = scene(1, depth=1)
    for name, radius in (
        ('resolution', '1e-10'),
        ('square-underflow', '1e-180' if fp64 else '1e-26'),
        ('flux-product', '1e153' if fp64 else '1e18'),
        ('photon-area', '1e154' if fp64 else '1e19'),
        ('square-overflow', '1e190' if fp64 else '1e20'),
        ('diameter', '1.1e308' if fp64 else '2e38'),
    ):
        yield Case(f'photon-grid/{name}', scene(radius), (0, 7), replay=True, control=direct)

    # A single receiver keeps grid resolution small. A distant photon can
    # still have an unrepresentable cell index relative to this narrow box.
    def single(text):
        return text.replace('xresolution" 24', 'xresolution" 1').replace('yresolution" 16', 'yresolution" 1')

    yield Case('photon-grid/outside', single(scene('1e-11')), (0, 7), ('--disable-pixel-jitter',),
               size=(1, 1), replay=True, control=single(direct))

    # The camera sees a point at z=-1. A mirror sphere returns light to a
    # small patch at z=0, exactly on the upper face of the search grid.
    def face(z, radius, depth=2):
        return f'''Option "rendercoordsys" "world"
Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
LookAt 0 0 -0.5  0 0 -1  0 1 0
Camera "perspective" "float fov" 36
Sampler "sobol" "integer pixelsamples" 1
Integrator "sppm" "integer photonsperiteration" 1024 "integer maxdepth" {depth} "float radius" {radius}
WorldBegin
LightSource "point" "point3 from" [0 0 {z}] "rgb I" [3 3.5 3.8]
Material "conductor" "float roughness" 0 "rgb eta" [0.2 0.2 0.2] "rgb k" [3 3 3]
Shape "sphere" "float radius" 2
Material "diffuse" "rgb reflectance" [0.76 0.8 0.84]
Shape "trianglemesh" "point3 P" [-0.02 -0.02 -1  0.02 -0.02 -1  0 0.02 -1] "integer indices" [0 1 2]
Shape "trianglemesh" "point3 P" [-0.02 -0.02 {z}  0.02 -0.02 {z}  0 0.02 {z}] "integer indices" [0 1 2]
'''

    # A quarter-ULP displacement still rounds to distance one. A full ULP
    # must fail the distance test even if the grid includes the adjacent cell.
    ulp = 2. ** (-52 if fp64 else -23)
    for name, z in (('upper-face', 0), ('upper-rounded', ulp / 4)):
        yield Case(f'photon-grid/{name}', face(z, 1), (0, 7), ('--disable-pixel-jitter',),
                   size=(1, 1), replay=True, control=face(z, 2), contrast=face(z, 0.9999))
    yield Case('photon-grid/upper-outside', face(ulp, 1), (0, 7), ('--disable-pixel-jitter',),
               size=(1, 1), replay=True, control=face(ulp, 1, depth=1))


def photon_previews():
    # Require the final display update to match the PFM, including on crops
    # whose image origin is different from the renderer's film coordinates.
    room = PHOTON_ROOM.format(photons=413, iterations=3, radius=1)
    sky = room.split('WorldBegin')[0] + 'WorldBegin\nLightSource "infinite" "rgb L" [0.9 0.8 0.7]\n'
    for name, text, crop, size in (
        ('full', room, '', (24, 16)),
        ('center', room, '0.25 0.75 0.25 0.75', (12, 8)),
        ('corner', room, '0.5 1 0.25 1', (12, 12)),
        ('sky', sky, '0.25 0.75 0.25 0.75', (12, 8)),
    ):
        if crop:
            text = text.replace('Film "rgb"', f'Film "rgb" "float cropwindow" [{crop}]')
        yield Case(f'preview/sppm/{name}', text, size=size, replay=True)


def integrators():
    # Exercise each additional image-producing CPU integrator with illumination
    # it supports. Random walks cannot directly sample point lights.
    materials = {
        'diffuse': 'Material "diffuse" "rgb reflectance" [0.62 0.32 0.17]',
        'glass': 'Material "dielectric" "float eta" 1.5',
        'metal': 'Material "conductor" "float roughness" 0.16',
    }
    for name, material in materials.items():
        for mode in ('randomwalk', 'lightpath', 'sppm'):
            settings = '"integer photonsperiteration" 1024 "float radius" 0.35' if mode == 'sppm' else ''
            scene = room(material, integrator=mode, options=settings)
            yield Case(f'integrator/{mode}/{name}', scene, (4, 37),
                       replay=mode in ('randomwalk', 'sppm'))
    # RandomWalk terminates on a null BSDF. The center ray sees the disk,
    # and the two other rays escape into the environment.
    walk = """Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 1
Camera "perspective" "float fov" 90
Sampler "independent" "integer pixelsamples" 2
Integrator "randomwalk" "integer maxdepth" 34
WorldBegin
"""
    interface = walk + """LightSource "infinite" "rgb L" [1 1 1]
Material "interface"
Shape "disk" "float height" 1 "float radius" 0.25
"""
    yield Case('integrator/randomwalk/interface', interface, (4,), ('--disable-pixel-jitter',),
               (3, 1), replay=True, mask='101')

    # Each two-sided shell scatters in both hemispheres. A ray cannot leave
    # all shells before the depth limit, exercising long return paths.
    shells = walk + """Material "diffusetransmission" "rgb reflectance" [0.5 0.5 0.5]
    "rgb transmittance" [0.5 0.5 0.5]
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
"""
    shells += ''.join(f'Shape "sphere" "float radius" {r}\n' for r in range(1, 36))
    yield Case('integrator/randomwalk/shells', shells, (4,), size=(3, 1), replay=True,
               mask='111')
    yield from photon_paths()
    for cosine in ('true', 'false'):
        for distance in ('0.25', '8'):
            options = f'"bool cossample" {cosine} "float maxdistance" {distance}'
            scene = room(integrator='ambientocclusion').replace('"integer maxdepth" 6', options)
            yield Case(f'integrator/ao/{cosine}/{distance}', scene, (4, 37), replay=True)
            # v4 consumes the forced-diffuse rho samples before the AO draw.
            yield Case(f'integrator/ao/{cosine}/{distance}/diffuse', scene, (4, 37),
                       ('--force-diffuse',), replay=True)
            # ACES uses D60. Its normalization includes the rounding of the
            # sampled illuminant's photometric integral.
            aces = 'ColorSpace "aces2065-1"\n' + scene
            yield Case(f'integrator/ao/{cosine}/{distance}/aces', aces, (4,), replay=True)
    # A dispersive BSDF terminates secondary wavelengths even though AO
    # only uses the geometric normal. Check both direct and mixed materials.
    eta = '"spectrum eta" [400 1.6 700 1.4]'

    def ao(material):
        return room(material=material, integrator='ambientocclusion').replace('"integer maxdepth" 6', '')

    glass = ao('Material "dielectric" ' + eta)
    mixed = ao(f'''MakeNamedMaterial "glass" "string type" "dielectric" {eta}
MakeNamedMaterial "white" "string type" "diffuse"
Material "mix" "string materials" ["glass" "white"] "float amount" 0''')
    yield Case('integrator/ao/dispersion', glass, (4, 37), replay=True, control=mixed,
               contrast=glass.replace(eta, '"float eta" 1.5'))
    for light in ('true', 'false'):
        for bsdf in ('true', 'false'):
            settings = f'"bool samplelights" {light} "bool samplebsdf" {bsdf}'
            scene = room(materials['metal'], integrator='simplepath', options=settings)
            yield Case(f'integrator/simplepath/{light}/{bsdf}', scene, (4, 37), replay=True)

    # SimpleVolPath supports area and infinite lights and no surface scattering.
    sky = 'LightSource "infinite" "rgb L" [0.22 0.34 0.71]'
    for name, medium in (
        ('grid', FOG.replace('"homogeneous"', GRID)),
        ('anisotropic', FOG.replace('"homogeneous"', GRID) + ' "float g" 0.75'),
        ('emission', FOG + ' "rgb Le" [0.8 0.4 0.2]'),
    ):
        for depth in ((1, 4) if name == 'anisotropic' else (0, 4)):
            scene = medium_scene(medium, sky, objects='').format(
                integrator=f'Integrator "simplevolpath" "integer maxdepth" {depth}')
            yield Case(f'integrator/simplevolpath/{name}/d{depth}', scene, (4, 37), replay=True)


def long_chains():
    # A single flipped acceptance decision can change all remaining
    # proposals in that chain. Keep the image from each seed separate.
    mlt = ('Integrator "mlt" "integer mutationsperpixel" 128 "integer bootstrapsamples" 10000 '
           '"integer chains" 50 "integer maxdepth" 4')
    room_text = '\n'.join(mlt if line.startswith('Integrator ') else line.format(iterations=4)
                          for line in PHOTON_ROOM.splitlines()) + '\n'
    # Override the scene's shorter budget in both fixtures.
    yield Case('mlt-chain/room', room_text, (0, 1, 2, 3), ('--spp', '512'))

    # Two identical rows of red and green texels behind the aperture.
    environment = b'PF\n2 2\n-1.0\n' + struct.pack('<6f', 10, .5, .5, .5, 10, .5) * 2
    portal = f'''LookAt 0 0.5 3  0 0 0  0 1 0
Camera "perspective" "float fov" 50
Sampler "independent" "integer pixelsamples" 64
{mlt}
Film "rgb" "bool savefp16" false "integer xresolution" 10 "integer yresolution" 10
WorldBegin
LightSource "infinite" "string filename" "rg.pfm"
    "point3 portal" [-1 -0.5 -2  1 -0.5 -2  1 1.5 -2  -1 1.5 -2]
AttributeBegin
    Material "diffuse" "rgb reflectance" [0.7 0.7 0.7]
    Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
        "point3 P" [-2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2]
AttributeEnd
'''
    yield Case('mlt-chain/portal', portal, (0, 1, 2, 3), ('--spp', '2048'),
               (10, 10), files=(('rg.pfm', environment),))


def signed_filters():
    # The signed weights can almost cancel at 8 spp. Preserve the full
    # floating-point result and compare the higher sample budget separately.
    surface = (Path(__file__).parent / 'pgo' / 'surface.pbrt').read_text(encoding='utf-8')
    for width, height in ((48, 32), (192, 128)):
        film = (f'Film "rgb" "float whitebalance" 6500.04 "bool savefp16" false '
                f'"integer xresolution" {width} "integer yresolution" {height}')
        scene = ('PixelFilter "sinc" "float xradius" [3] "float yradius" [3]\n' +
                 '\n'.join(film if line.startswith('Film ') else line
                           for line in surface.splitlines()) + '\n')
        for spp in (8, 64):
            yield Case(f'lanczos/{width}x{height}/{spp}', scene, (0, 1, 2, 3),
                       ('--spp', str(spp)), (width, height))


def sampling():
    variants = {
        'independent': '"integer pixelsamples" 16',
        'stratified': '"integer xsamples" 3 "integer ysamples" 5',
        'pmj02bn': '"integer pixelsamples" 16',
    }
    for sampler in ('sobol', 'paddedsobol', 'zsobol', 'halton'):
        for scramble in ('none', 'permutedigits', 'owen', 'fastowen'):
            if sampler == 'halton' and scramble == 'fastowen':
                continue
            variants[f'{sampler}/{scramble}'] = (
                f'"integer pixelsamples" 16 "string randomization" "{scramble}"')
    for label, args in variants.items():
        sampler = label.split('/')[0]
        spec = f'"{sampler}" {args}'
        for mode in ('path', 'wavefront'):
            wave = mode == 'wavefront'
            text = room(sampler=spec, integrator='volpath' if wave else mode, lights=THREE)
            yield Case(f'sampler/{label}/{mode}', text, (7,), WAVE if wave else (), replay=True)
    # Honor an explicit zero, sampler-specific seed, or both, in the presence
    # of a nonzero --seed. The medium also uses the scene-wide seed.
    for option in (None, 0, 311):
        for local in (None, 0, 719):
            for mode in ('volpath', 'wavefront', 'bdpt', 'mlt'):
                wave = mode == 'wavefront'
                directive = 'Integrator "volpath"' if wave else f'Integrator "{mode}"'
                if mode == 'mlt':
                    directive += ' "integer bootstrapsamples" 512 "integer chains" 16 "integer mutationsperpixel" 16'
                text = medium_scene(FOG, POINT).format(integrator=directive + ' "integer maxdepth" 3')
                if option is not None:
                    text = f'Option "seed" {option}\n' + text
                if local is not None:
                    text = text.replace('"sobol"', f'"independent" "integer seed" {local}')
                else:
                    text = text.replace('"sobol"', '"independent"')
                # Move the global seed between CLI and scene while retaining
                # any sampler-specific seed. Include an explicit zero.
                if option is None:
                    control, seed = 'Option "seed" 91\n' + text, 0
                else:
                    control, seed = text.split('\n', 1)[1], option
                # For this fog fixture the CPU path and BDPT use the sampler
                # stream. MLT has its own primary samples. Wavefront also
                # takes the scene seed into account in its medium queues.
                global_seed = 91 if option is None else option
                sampler_seed = global_seed if local is None else local
                key = (sampler_seed,)
                if mode == 'mlt':
                    key = (global_seed,)
                elif wave:
                    key = (global_seed, sampler_seed)
                yield Case(f'seed/{mode}/scene-{option}/sampler-{local}', text, (91,), WAVE if wave else (),
                           control=control, control_seed=seed, seed_key=key)


def sensors():
    # No surfaces. Vary the film's sensor and white point independently
    # of path construction. The 3997/3998 and 6996/6997 K pairs straddle
    # the piecewise CCT conversion after scaling by 1.4388f / 1.4380f.
    for sensor, space, kelvin in (
        ('cie1931', 'srgb', 3200),
        ('cie1931', 'dci-p3', 3998),
        ('cie1931', 'rec2020', 6997),
        ('cie1931', 'aces2065-1', 6996),
        ('nikon_d850', 'srgb', 0),
        ('nikon_d850', 'aces2065-1', 3200),
        ('canon_eos_100d', 'rec2020', 8000),
        ('sony_ilce_9', 'dci-p3', 3997),
    ):
        wb = f' "float whitebalance" {kelvin}' if kelvin else ''
        scene = f'''ColorSpace "{space}"
Film "rgb" "string sensor" "{sensor}"{wb}
    "integer xresolution" 8 "integer yresolution" 6 "bool savefp16" false
Camera "perspective"
Sampler "independent" "integer pixelsamples" 4
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''
        control = '' if kelvin else scene.replace('"nikon_d850"', '"nikon_d850" "float whitebalance" 6500')
        yield Case(f'sensor/{sensor}/{space}/{kelvin or "default"}', scene,
                   (17,), size=(8, 6), replay=True, control=control)


def cameras():
    start = 'LookAt 0 1.6 -5  0 0.95 0.5  0 1 0'
    move = f'''TransformTimes 1 3
ActiveTransform StartTime
{start}
ActiveTransform EndTime
LookAt -1 2.1 -4.3  0.1 0.95 0.6  0 1 0
ActiveTransform All'''
    controls = {
        'perspective': '"perspective" "float fov" 36',
        'lens': '"perspective" "float fov" 36 "float lensradius" 0.2 "float focaldistance" 5.1',
        'orthographic': '"orthographic"',
        'spherical': '"spherical"',
    }
    for name, model in controls.items():
        for mode in ('path', 'wavefront', 'bdpt'):
            wave = mode == 'wavefront'
            text = room(integrator='volpath' if wave else mode)
            text = text.replace(start, move).replace(controls['perspective'], model +
                                ' "float shutteropen" 1.2 "float shutterclose" 2.75')
            for flag, args in (('full', ()), ('center', ('--disable-pixel-jitter',)),
                               ('fixed', ('--disable-wavelength-jitter',))):
                yield Case(f'camera/{name}/{mode}/{flag}', text, (19,), (WAVE if wave else ()) + args)
    for name in ('box', 'triangle', 'gaussian', 'mitchell', 'sinc'):
        for mode in ('path', 'wavefront', 'bdpt'):
            wave = mode == 'wavefront'
            spec = f'PixelFilter "{name}" "float xradius" 1.3 "float yradius" 2.7'
            text = room(integrator='volpath' if wave else mode).replace(start, spec + '\n' + start)
            yield Case(f'filter/{name}/{mode}', text, (13,), WAVE if wave else ())


def surfaces():
    materials = {
        'conductor': '"conductor" "float uroughness" 0.05 "float vroughness" 0.3',
        'glass': '"dielectric" "float eta" 1.47 "float roughness" 0.07',
        'thin': '"thindielectric" "float eta" 1.35',
        'transmission': '"diffusetransmission" "rgb transmittance" [0.09 0.21 0.67]',
        'diffuse': '"diffuse" "rgb reflectance" [0.5 0.6 0.7]',
        'coated': '"coateddiffuse" "rgb reflectance" [0.39 0.63 0.11] "float roughness" 0.15',
        'subsurface': '"subsurface" "string name" "Apple" "float scale" 0.3',
        'hair': '"hair" "float eumelanin" 0.78 "float beta_m" 0.13',
    }
    for name, model in materials.items():
        for mode in ('volpath', 'wavefront', 'diffuse'):
            text = room('Material ' + model, integrator='volpath')
            flags = {'wavefront': WAVE, 'diffuse': ('--force-diffuse',), 'volpath': ()}
            yield Case(f'surface/{name}/{mode}', text, (5,), flags[mode])
    for geometry in (
            'Shape "disk" "float radius" 1.05 "float innerradius" 0.125 "float phimax" 291',
            'Shape "cylinder" "float radius" 0.42 "float zmin" -1 "float zmax" 1',
            'Shape "sphere" "float radius" 0.8 "float zmin" -0.45 "float phimax" 269',
            'Shape "bilinearmesh" "point3 P" [-1 -1 0  1 -1 0.7  -1 1 0.15  1 1 -0.5] "integer indices" [0 1 2 3]',
            'Shape "curve" "point3 P" [-1 -1 0 1 0 0 -1 0.5 0 1 1 0] "float width" 0.2',
    ):
        name = geometry.split('"')[1]
        for mode in ('path', 'wavefront'):
            wave = mode == 'wavefront'
            text = room(integrator='volpath' if wave else mode)
            for transformed in (False, True):
                shape = ('Rotate 21 0 1 0\nScale -1.1 0.96 0.93\n' if transformed else '') + geometry
                source = text.replace('Shape "sphere" "float radius" 0.8', shape)
                kind = 'reversed' if transformed else 'plain'
                yield Case(f'geometry/{name}/{kind}/{mode}', source, (5,), WAVE if wave else ())


def mix_scene(choice, names=('ab', 'c', 'third'), *, reorder=False):
    a, b, c = names
    definitions = [f'MakeNamedMaterial "{name}" "string type" "diffuse" '
                   f'"rgb reflectance" [{v} {v} {v}]' for name, v in zip(names, (0.1, 0.5, 0.9))]
    if reorder:
        definitions.reverse()
    materials = '\n'.join(definitions)
    return f'''Film "rgb" "bool savefp16" false "integer xresolution" 96 "integer yresolution" 64
PixelFilter "box"
LookAt 0 0 -2  0 0 0  0 1 0
Camera "perspective" "float fov" 36
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "distant" "point3 from" [0 0 -1] "point3 to" [0 0 0] "rgb L" [1 1 1]
{materials}
MakeNamedMaterial "pair" "string type" "mix" "string materials" ["{a}" "{b}"] "float amount" 0.5
{choice}
Shape "disk" "float radius" 7
'''


def mixtures():
    # Two levels sharing (p, wo) must draw from distinct name pairs. With a
    # reused draw one of the two children would never be selected.
    for mode in ('path', 'wavefront'):
        flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
        if mode == 'wavefront':
            flags += WAVE
        for label, names in (('base', ('ab', 'c', 'third')), ('boundary', ('a', 'bc', 'third')),
                             ('utf8', ('café', 'silver', 'third'))):
            a, b, c = names
            variants = {
                'pair': ('NamedMaterial "pair"', (0.5, 0.5, 0)),
                'nested': (f'Material "mix" "string materials" ["pair" "{c}"] "float amount" 0.5',
                           (0.25, 0.25, 0.5)),
                'reversed': (f'Material "mix" "string materials" ["{b}" "{a}"] "float amount" 0.375',
                             (0.375, 0.625, 0)),
            }
            for name, (choice, probabilities) in variants.items():
                text = mix_scene(choice, names, reorder=name == 'reversed')
                yield Case(f'mix/{label}/{mode}/{name}', text, (0,), flags, (96, 64), True, probabilities)
        # Also exercise an amount texture and the fully opaque endpoints.
        for label, amount in (('zero', 0), ('half', 0.5), ('one', 1)):
            choice = f'''Texture "density" "float" "constant" "float value" {amount}
Material "mix" "string materials" ["ab" "c"] "texture amount" "density"'''
            yield Case(f'mix/amount/{mode}/{label}', mix_scene(choice), (0,), flags, (96, 64),
                       True, (1 - amount, amount, 0))

    # The mask covers many repeats per pixel. Its coarsest mip texel
    # rounds to byte 128. A zero footprint instead sees individual checks.
    rows = b''.join(b'\0' + bytes(255 * ((x + y) & 1) for x in range(8)) for y in range(8))
    files = (('mask.png', png(8, 8, 1, rows)), ('solid.png', png(1, 1, 1, b'\0\x80')))
    for mode in ('path', 'volpath', 'simplepath', 'randomwalk', 'wavefront', 'wavefront-medium',
                 'nested-wavefront', 'nested-wavefront-medium', 'orthographic-wavefront'):
        wave = 'wavefront' in mode
        medium = mode.endswith('-medium')
        integrator = ('volpath' if medium else 'path') if wave else mode

        def masked(spec):
            pair = '"string materials" ["ab" "c"] "texture amount" "mask"'
            choice = f'Material "mix" {pair}'
            if mode.startswith('nested-'):
                choice = (f'MakeNamedMaterial "filtered" "string type" "mix" {pair}\n'
                          'Material "mix" "string materials" ["third" "filtered"] "float amount" 1')
            text = mix_scene(f'Texture "mask" "float" {spec}\n{choice}')
            if medium:
                text = text.replace('Camera "perspective"',
                                    FOG + '\nMediumInterface "fog" "fog"\nCamera "perspective"')
            if mode.startswith('orthographic-'):
                text = text.replace('Camera "perspective" "float fov" 36', 'Camera "orthographic"')
            # A random walk cannot hit the zero-width distant source.
            if mode == 'randomwalk':
                text = text.replace('"distant" "point3 from" [0 0 -1] "point3 to" [0 0 0]',
                                    '"infinite"')
            return text.replace('Integrator "path"', f'Integrator "{integrator}"')

        mask = ('"imagemap" "string filename" "mask.png" "string encoding" "linear" '
                '"string filter" "trilinear" "float uscale" 4096 "float vscale" 4096')
        yield Case(f'mix/filtered/{mode}', masked(mask),
                   flags=('--disable-pixel-jitter', '--disable-wavelength-jitter') + (WAVE if wave else ()),
                   size=(96, 64), replay=True, files=files,
                   control=masked(mask.replace('mask.png', 'solid.png')),
                   contrast=masked(mask.replace('4096', '1')))


def texture_filtering():
    # A minified UV checker reads another checker in render space. The front
    # disk is visible to the camera and the back disk returns indirect light,
    # so photon and light paths also need the zero-footprint fallback.
    for mode in ('path', 'volpath', 'wavefront', 'bdpt', 'mlt', 'lightpath', 'sppm'):
        wave = mode == 'wavefront'
        integrator = '"path"' if wave else f'"{mode}"'
        if mode == 'mlt':
            integrator += ' "integer bootstrapsamples" 512 "integer chains" 16 "integer mutationsperpixel" 16'
        elif mode == 'sppm':
            integrator += ' "integer photonsperiteration" 512 "float radius" 0.35'
        text = f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 12
PixelFilter "box"
Camera "perspective" "float fov" 42
Sampler "independent" "integer pixelsamples" 8
Integrator {integrator} "integer maxdepth" 2
WorldBegin
LightSource "point" "point3 from" [0.25 -0.125 0.5] "rgb I" [12 12 12]
AttributeBegin
    Translate 0.03125 0.03125 0.03125
    Scale 0.0625 0.0625 0.0625
    Texture "volume" "spectrum" "checkerboard" "integer dimension" 3
        "rgb tex1" [0.125 0.25 0.375] "rgb tex2" [0.875 0.75 0.625]
AttributeEnd
Texture "surface" "spectrum" "checkerboard" "float uscale" 31 "float vscale" 37
    "texture tex1" "volume" "rgb tex2" [0.25 0.375 0.5]
Material "diffuse" "texture reflectance" "surface"
Shape "disk" "float height" 3 "float radius" 2.25
Shape "disk" "float height" -1 "float radius" 2.25
'''
        flags = ('--disable-texture-filtering',) + (WAVE if wave else ())
        yield Case(f'filtering/{mode}', text, (7,), flags, (16, 12), replay=mode != 'mlt',
                   control='Option "disabletexturefiltering" true\n' + text,
                   contrast='Option "disabletexturefiltering" false\n' + text)


def terminal_glass():
    """Evaluate a visible emitter at the depth limit without a scattering event."""
    for integrator in ('path', 'volpath'):
        for material in ('dielectric', 'thindielectric'):
            source = f'''Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 6
PixelFilter "box"
LookAt 0 0 -2  0 0 0  0 1 0
Camera "perspective" "float fov" 36
Sampler "independent" "integer pixelsamples" 1
Integrator "{integrator}" "integer maxdepth" 0
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 0.75 0.5] "bool twosided" true
Material "{material}" "spectrum eta" "glass-BK7"
Shape "disk" "float radius" 7
'''
            # Both glasses select the hero wavelength before the depth test.
            # A scalar index leaves all four wavelengths active.
            yield Case(f'terminal/{integrator}/{material}', source, size=(8, 6), replay=True,
                       control=source.replace('glass-BK7', 'glass-F11'),
                       contrast=source.replace('"spectrum eta" "glass-BK7"', '"float eta" 1.5'))


def material_inputs():
    """Exercise literal and texture paths with independent controls."""
    for wave in (False, True):
        flags = WAVE if wave else ()
        mode = 'wavefront' if wave else 'path'
        for name, metal, color in (
                ('copper', 'conductor', '0.9 0.45 0.12'),
                ('white', 'conductor', '1 1 1'),
                ('dark', 'coatedconductor', '0.04 0.04 0.04'),
                ('tint', 'coatedconductor', '0.2 0.75 0.4')):
            rough = ('"float roughness" 0.25' if metal == 'conductor' else
                     '"float interface.roughness" 0.125 "float conductor.roughness" 0.25')
            base = f'Material "{metal}" {rough}'
            constant = f'Texture "r" "spectrum" "constant" "rgb value" [{color}]'
            yield Case(f'conductor/{name}/{mode}', room(f'{base} "rgb reflectance" [{color}]'),
                       flags=flags, replay=True,
                       control=room(f'{constant}\n{base} "texture reflectance" "r"'),
                       contrast=room(f'{base} "rgb reflectance" [0.2 0.1 0.7]'))

        for name, kind, pixel, scale, expected in (
                ('roughness', 'float', b'\xff', '0.75', '"constant" "float value" 0.25'),
                ('gray', 'spectrum', b'\xff', '0.75', '"constant" "rgb value" [0.25 0.25 0.25]'),
                ('tint', 'spectrum', b'\xff\0\xff', '0.75', '"constant" "rgb value" [0.25 1 0.25]'),
                ('clamped', 'spectrum', b'\xff\0\xff', '2', '"constant" "rgb value" [0 1 0]')):
            def mapped(spec):
                material = ('Material "conductor" "texture roughness" "r"' if kind == 'float' else
                            'Material "diffuse" "texture reflectance" "r"')
                return room(f'Texture "r" "{kind}" {spec}\n{material}')

            image = ('"imagemap" "string filename" "input.png" "string encoding" "linear" '
                     f'"string filter" "point" "float scale" {scale}')
            files = (('input.png', png(1, 1, len(pixel), b'\0' + pixel)),)
            yield Case(f'invert/{name}/{mode}', mapped(image + ' "bool invert" true'),
                       flags=flags, replay=True, files=files, control=mapped(expected),
                       contrast=mapped(image + ' "bool invert" false'))

        # An outer scale acts on the evaluated texture. A varying multiplier with
        # identical endpoints bypasses the constant-folding path in the parser.
        for name, kind, pixel, factor, invert in (
                ('roughness', 'float', b'\xff', '0.5', True),
                ('swapped', 'float', b'\xff', '0.5', True),
                ('zero', 'float', b'\xff', '0', True),
                ('tint', 'spectrum', b'\xff\0\xff', '0.5', True),
                ('color', 'spectrum', b'\xff\x40\x80', '0.5', False)):
            def scaled(value, varying=False):
                lines = [f'Texture "base" "{kind}" "imagemap" "string filename" "input.png" '
                         '"string encoding" "linear" "string filter" "point" "float scale" 0.75'
                         + (' "bool invert" true' if invert else '')]
                if varying:
                    lines.append(f'Texture "gain" "float" "mix" "float tex1" {value} '
                                 f'"float tex2" {value} "float amount" 0.25')
                    args = '"texture tex" "base" "texture scale" "gain"'
                elif name == 'swapped':
                    args = f'"float tex" {value} "texture scale" "base"'
                else:
                    args = f'"texture tex" "base" "float scale" {value}'
                lines.append(f'Texture "r" "{kind}" "scale" {args}')
                lines.append('Material "conductor" "texture roughness" "r"' if kind == 'float'
                             else 'Material "diffuse" "texture reflectance" "r"')
                return room('\n'.join(lines))

            files = (('input.png', png(1, 1, len(pixel), b'\0' + pixel)),)
            yield Case(f'outer-scale/{name}/{mode}', scaled(factor), flags=flags, replay=True,
                       files=files, control=scaled(factor, varying=True), contrast=scaled('1'))


def scalar_textures(fp64):
    """Check the channel with single-channel controls rendered by each program."""
    def tile(*values, bits=8, **options):
        sample = struct.pack('>' + ('H' if bits == 16 else 'B') * len(values), *values)
        return png(8, 8, len(values), (b'\0' + sample * 8) * 8, bits=bits, **options)

    def scene(name, filt, scale, encoding='linear', spectrum=False):
        kind = 'spectrum' if spectrum else 'float'
        lookup = f'''Texture "t" "{kind}" "imagemap" "string filename" "{name}.png"
    "string encoding" "{encoding}" "string filter" "{filt}"
    "float uscale" {scale} "float vscale" {scale} "float udelta" 0.4375 "float vdelta" 0.4375'''
        material = ('Material "diffuse" "texture reflectance" "t"' if spectrum else
                    'Material "conductor" "texture roughness" "t"')
        return room(material).replace('WorldBegin', 'WorldBegin\n' + lookup)

    # The mean of these RGB channels is code 85 in either precision. In the
    # interior of a filter, average after bilinear interpolation can round
    # differently from interpolating a precomputed mean. Use texel centers
    # and the last mip for that check. Nonzero EWA footprints exercise taps.
    rgb = (0, 85, 170)
    gray, mean, alpha = tile(26), tile(85), tile(204)
    keyed = struct.pack('>HHH', *rgb)
    one_bit = png(8, 8, 1, b'\0\xff' * 8, bits=1, transparency=b'\0\1')
    for label, image, expected, wrong, encoding in (
        ('rgb', tile(*rgb), mean, tile(0), 'linear'),
        ('opaque', tile(*rgb, 255), mean, tile(255), 'linear'),
        ('rgba', tile(*rgb, 204), alpha, mean, 'linear'),
        ('rgba-srgb', tile(*rgb, 204), alpha, tile(154), 'sRGB'),
        ('ya', tile(26, 204), alpha, gray, 'sRGB'),
        ('ya-opaque', tile(26, 255), gray, tile(255), 'linear'),
        ('ya16', tile(6425, 50153, bits=16), tile(50153, bits=16), gray, 'linear'),
        ('ya16-near', tile(6425, 65534, bits=16), tile(65534, bits=16), gray, 'linear'),
        ('rgba16-near', tile(0, 21845, 43690, 65534, bits=16), tile(65534, bits=16), mean, 'linear'),
        ('key-gray16', tile(63599, bits=16, transparency=struct.pack('>H', 63599)), tile(0), gray, 'linear'),
        ('palette', tile(0, palette=bytes(rgb), transparency=b'\xcc'), alpha, mean, 'linear'),
        ('palette-opaque', tile(0, palette=bytes(rgb), transparency=b'\xff'), mean, tile(255), 'linear'),
        ('key-rgb', tile(*rgb, transparency=keyed), tile(0), mean, 'linear'),
        ('unused-key', tile(*rgb, transparency=bytes(6)), mean, tile(255), 'linear'),
        ('key-gray', tile(26, transparency=b'\0\x1a'), tile(0), gray, 'linear'),
        ('key-1bit', one_bit, tile(0), tile(255), 'linear'),
    ):
        files = (('source.png', image), ('expected.png', expected), ('contrast.png', wrong))
        for filt in ('point', 'bilinear', 'trilinear', 'ewa'):
            for footprint, scale in (('center', 0), ('last', 10000), ('weighted', 0.6)):
                if footprint == 'weighted' and filt != 'ewa':
                    continue
                yield Case(f'scalar/{label}/{filt}/{footprint}', scene('source', filt, scale, encoding),
                           (3,), files=files, control=scene('expected', filt, scale),
                           contrast=scene('contrast', filt, scale))

    # A single barely transparent texel can round to opaque in the lowest
    # mip. The original image still has meaningful alpha everywhere.
    for label, base in (('sparse-rgba', rgb), ('sparse-ya', (26,))):
        texels = [bytes((*base, 254 if i == 63 else 255)) for i in range(64)]
        data = b''.join(b'\0' + b''.join(texels[i:i+8]) for i in range(0, 64, 8))
        image = png(8, 8, len(base) + 1, data)
        wrong = mean if len(base) == 3 else gray
        files = (('source.png', image), ('expected.png', tile(255)), ('contrast.png', wrong))
        for filt, scale in (('point', 0), ('bilinear', 0), ('trilinear', 10000), ('ewa', 10000)):
            yield Case(f'scalar/{label}/{filt}', scene('source', filt, scale),
                       (3,), files=files, control=scene('expected', filt, scale),
                       contrast=scene('contrast', filt, scale))

    # Spectrum reads ignore alpha.
    for label, image, color, wrong in (
        ('rgba', tile(*rgb, 204), tile(*rgb), alpha),
        ('ya', tile(26, 204), gray, alpha),
        ('key-gray', one_bit, tile(255), tile(0)),
        ('palette', tile(0, palette=bytes(rgb), transparency=b'\xcc'), tile(*rgb), alpha),
    ):
        files = (('source.png', image), ('expected.png', color), ('contrast.png', wrong))
        for filt, scale in (('point', 0), ('ewa', 0.6), ('trilinear', 10000)):
            yield Case(f'color/{label}/{filt}', scene('source', filt, scale, spectrum=True),
                       (3,), files=files, control=scene('expected', filt, scale, spectrum=True),
                       contrast=scene('contrast', filt, scale, spectrum=True))

    for source, code in (('alpha', 121), ('alpha-half', 131 if fp64 else 132)):
        files = (('expected.png', tile(code)), ('contrast.png', tile(code + 1)))
        yield Case(f'scalar/{source}/quantization', scene(source, 'trilinear', 10000),
                   (3,), files=files, control=scene('expected', 'trilinear', 10000),
                   contrast=scene('contrast', 'trilinear', 10000))


def varying_alpha():
    """Use the same irregular alpha field as a linear single-channel texture."""
    w, h = 13, 7
    pixels = [(17 + (43 * x + y) % 207, (29 * x + 11 * y) % 256, 201,
               12 + (31 * x + 7 * y + 9 * x * y) % 156)
              for y in range(h) for x in range(w)]

    def rows(channels):
        return b''.join(b'\0' + bytes(v for p in pixels[i:i+w] for v in channels(p))
                        for i in range(0, len(pixels), w))

    expected = png(w, h, 1, rows(lambda p: p[-1:]))
    contrast = png(w, h, 1, rows(lambda p: (231,)))
    rgba = png(w, h, 4, rows(lambda p: p))
    ya = png(w, h, 2, rows(lambda p: p[::3]))
    # TGA has a top-left image origin here. QOI uses literal RGBA opcodes.
    def tga(gray):
        hdr = struct.pack('<BBB9xHHBB', 0, 0, 3 if gray else 2, w, h, 16 if gray else 32, 0x28)
        return hdr + b''.join(bytes((r, a) if gray else (b, g, r, a)) for r, g, b, a in pixels)

    qoi = (struct.pack('>4sIIBB', b'qoif', w, h, 4, 0) +
           b''.join(bytes((255, *p)) for p in pixels) + b'\0' * 7 + b'\1')

    def scene(filename, filt, wrap, role):
        encoding = 'sRGB' if filename.startswith('input.') else 'linear'
        spec = f'''Texture "t" "float" "imagemap" "string filename" "{filename}"
    "string filter" "{filt}" "string wrap" "{wrap}" "string encoding" "{encoding}"
    "float uscale" 1.125 "float vscale" 0.75 "float udelta" -0.125'''
        if role == 'bump':
            text = room('Material "diffuse" "texture displacement" "t"')
        elif role == 'mask':
            text = room().replace('"float radius" 0.8', '"float radius" 0.8 "texture alpha" "t"')
        else:
            text = room('Material "conductor" "texture roughness" "t"')
        return text.replace('WorldBegin', 'WorldBegin\n' + spec)

    for label, filename, data in (('rgba', 'input.png', rgba), ('ya', 'input.png', ya),
                                  ('tga-rgba', 'input.tga', tga(False)),
                                  ('tga-ya', 'input.tga', tga(True)),
                                  ('qoi', 'input.qoi', qoi)):
        files = ((filename, data), ('expected.png', expected), ('contrast.png', contrast))
        for filt in ('point', 'bilinear', 'trilinear', 'ewa'):
            for wrap in ('black', 'clamp', 'repeat'):
                if filename != 'input.png' and wrap != 'repeat':
                    continue
                for role in ('roughness', 'bump', 'mask', 'disabled'):
                    if role == 'disabled' and (filt != 'ewa' or wrap != 'repeat'):
                        continue
                    flags = ('--disable-image-textures',) if role == 'disabled' else ()
                    name = f'alpha/{label}/{filt}/{wrap}/{role}'
                    yield Case(name, scene(filename, filt, wrap, role), (3,), flags, files=files,
                               control=scene('expected.png', filt, wrap, role),
                               contrast=scene('contrast.png', filt, wrap, role))


def decoding():
    """Convert a known byte into a visible decision on each camera sample."""
    # A scale makes a change of even one dark byte visible. The controls use
    # constant amounts so an accidental sRGB conversion cannot cancel out.
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')

    def scene(spec):
        return mix_scene(f'''Texture "amount" "float" {spec}
Material "mix" "string materials" ["ab" "c"] "texture amount" "amount"''')

    def solid(value):
        return scene(f'"constant" "float value" {value}')

    for encoding, exponent in (('linear', 1), ('gamma 1.8', 1.8), ('gamma 2.2', 2.2)):
        for code in (1, 5, 11, 137):
            gain = 0.375 / (code / 255) ** exponent
            for size, nc in ((1, 1), (8, 3)):
                data = png(size, size, nc, (b'\0' + bytes([code]) * (size * nc)) * size)
                spec = f'''"imagemap" "string filename" "dark.png" "string filter" "point"
    "string encoding" "{encoding}" "float uscale" 0 "float vscale" 0 "float scale" {gain}'''
                name = f'decode/{encoding.replace(" ", "-")}/{code}/{nc}'
                yield Case(name, scene(spec), flags=flags, size=(96, 64),
                           files=(('dark.png', data),), control=solid(.375), contrast=solid(.25))


def edges():
    # The center column is exactly on the closed face of a triangle bound.
    for side, left, right, row in (('min', 0, 2, '011'), ('max', -2, 0, '110'), ('both', -2, 2, '111')):
        text = f'''Film "rgb" "integer xresolution" 3 "integer yresolution" 3 "bool savefp16" false
PixelFilter "box"
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
    "point3 P" [{left} -2 2  {right} -2 2  {right} 2 2  {left} 2 2]
'''
        for accel in ('bvh', 'kdtree'):
            scene = text.replace('WorldBegin', f'Accelerator "{accel}"\nWorldBegin')
            for mode in ('path', 'wavefront'):
                flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
                if mode == 'wavefront':
                    flags += WAVE
                yield Case(f'edge/{side}/{accel}/{mode}', scene, (0,), flags, (3, 3), mask=row * 3)


# Unequal edge lengths make siblings finish subdivision at different depths.
# The displacement changes the directions of adjacent face normals.
PLY = '''ply
format ascii 1.0
element vertex 4
property float x
property float y
property float z
property float u
property float v
element face 2
property list uchar int vertex_indices
end_header
-3 -2 0 0 0
2.6 -2 0.3 1 0
1.5 1.7 0.12 1 1
-2.3 2 0 0 1
3 0 1 2
3 0 2 3
'''


def displacements(fp64):
    for length in ('0.11', '0.075', '0.05'):
        text = f'''Film "rgb" "integer xresolution" 24 "integer yresolution" 16 "bool savefp16" false
LookAt 0 0 -4 0 0 0 0 1 0
Camera "perspective" "float fov" 38
Sampler "sobol" "integer pixelsamples" 4
Integrator "volpath" "integer maxdepth" 3
WorldBegin
LightSource "point" "point3 from" [-0.5 1.8 -3] "rgb I" [18 12 29]
Texture "height" "float" "imagemap" "string filename" "gray.png" "string filter" "bilinear"
Material "diffuse" "rgb reflectance" [0.2 0.4 0.8]
Shape "plymesh" "string filename" "offset.ply" "texture displacement" "height" "float edgelength" {length}
'''
        yield Case(f'displacement/{length}', text, (0, 7), replay=True)

    # Only the new diagonal midpoint moves. The inverse instance transform
    # keeps the three camera rays fixed relative to the displaced triangle.
    triangle = '''ply
format ascii 1.0
element vertex 3
property float x
property float y
property float z
property float nx
property float ny
property float nz
property float u
property float v
element face 1
property list uchar int vertex_indices
end_header
-0.5 -0.75 0 0 1 0 0 0
0.5 -0.75 0 0 1 0 1 0
-0.5 0.25 0 0 1 0 0 1
3 0 1 2
'''

    def scene(scale, limit):
        return f'''Film "rgb" "integer xresolution" 3 "integer yresolution" 1 "bool savefp16" false
PixelFilter "box"
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
Texture "bump" "float" "bilerp" "float v00" 0 "float v10" 0 "float v01" 0 "float v11" 2
ObjectBegin "patch"
    Scale {scale} {scale} 1
    Shape "plymesh" "string filename" "patch.ply" "texture displacement" "bump" "float edgelength" {limit}
ObjectEnd
AttributeBegin
    Translate 0 0 2
    Scale {1 / scale} {1 / scale} 1
    ObjectInstance "patch"
AttributeEnd
AreaLightSource "diffuse" "bool twosided" true "rgb L" [1 1 1]
Shape "trianglemesh" "point3 P" [-4 -2 4 4 -2 4 4 2 4 -4 2 4] "integer indices" [0 1 2 0 2 3]
'''

    power = 560 if fp64 else 80
    for label, exponent in (('underflow', -power), ('overflow', power)):
        scale = 2.0 ** exponent
        yield Case(f'displacement/{label}', scene(scale, scale),
                   flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'),
                   size=(3, 1), mask='101', control=scene(1, 1), contrast=scene(1, 2),
                   files=(('patch.ply', triangle),))


def slab_rays(fp64):
    # A nonzero direction can have an infinite reciprocal. The center ray
    # still crosses the plane at t = 1, then reaches the emitter at t = 2.
    delta = 2.0 ** (-1026 if fp64 else -130)
    controls = {
        'parallel': (0, 0, True),
        'outside': (-1, 0, False),
        'enter': (-1, 1, True),
        'exit': (1, -1, False),
        'within': (3, -1, True),
        'front': (0, 1, True),
        'back': (0, -1, False),
    }
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    for axis, label in enumerate('xyz'):
        def xyz(x, y, z):
            v = (x, y, z)
            return ' '.join(str(k) for k in v[-axis:] + v[:-axis])

        def emitter(width, y, level):
            points = [xyz(0, y, -1), xyz(width, y, 0), xyz(0, y, 1)]
            return f'''AttributeBegin
    AreaLightSource "diffuse" "bool twosided" true "rgb L" [{level} {level} {level}]
    Shape "trianglemesh" "point3 P" [{' '.join(points)}] "integer indices" [0 1 2]
AttributeEnd
'''

        def camera(x, dx, accelerator):
            return f'''Option "rendercoordsys" "world"
Film "rgb" "integer xresolution" 3 "integer yresolution" 3 "bool savefp16" false
PixelFilter "box"
LookAt {xyz(x, 0, 0)} {xyz(x + dx, 1, 0)} {xyz(0, 0, 1)}
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
Accelerator "{accelerator}"
WorldBegin
'''

        for accelerator, wave in (('bvh', False), ('bvh', True), ('kdtree', False)):
            mode = 'wavefront' if wave else accelerator
            for name, (offset, direction, hits) in controls.items():
                text = camera(offset * delta, direction * delta, accelerator) + emitter(1, 2, 1)
                args = flags + (WAVE if wave else ())
                mask = '010110010' if hits else '000100000'
                yield Case(f'slab/{label}/{mode}/{name}', text, (0,), args, (3, 3), mask=mask)
        # Moving through the first subtree can leave a more distant node
        # ahead of a closer coplanar sibling on the traversal stack.
        triangles = ''.join(emitter(w, y, power) for w, y, power in
                            ((1, 2, 1), (-8, 3, 0.25), (-8, 5, 0.125), (-8, 7, 0.0625)))
        for x in (0, -0.125, 0.125):
            text = camera(x, 0, 'kdtree') + triangles
            control = camera(x, 0, 'bvh') + triangles
            yield Case(f'slab/siblings/{label}/{x}', text, (0,), flags, (3, 3), control=control)


def scaled_instances(fp64):
    # The target stays two units in front of the camera. Only object-space
    # coordinates change, crossing both limits of squared direction length.
    limit = 538 if fp64 else 75
    extreme = 560 if fp64 else 80
    for axis, label in enumerate('yzx'):
        def xyz(x, y, z):
            v = (x, y, z)
            return ' '.join(str(k) for k in v[-axis:] + v[:-axis])

        def scene(power, accel, geometry='triangle'):
            h = 2.0 ** (1 - power)
            target = ' '.join(xyz(x, h, z) for x, z in ((-.25, -.25), (.25, -.25), (0, .25)))
            shape = f'Shape "trianglemesh" "point3 P" [{target}] "integer indices" [0 1 2]'
            if geometry != 'triangle':
                line = ' '.join(xyz(x, h, 0) for x in (-.3, -.1, .1, .3))
                shape = f'Shape "curve" "string type" "{geometry}" "float width" .1 "point3 P" [{line}]'
                if geometry == 'ribbon':
                    n = xyz(0, -1, 0)
                    shape += f' "normal N" [{n} {n}]'
            light = ' '.join(xyz(x, 4, z) for x, z in ((-2, -2), (2, -2), (2, 2), (-2, 2)))
            return f'''Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 3
PixelFilter "box"
LookAt 0 0 0 {xyz(0, 1, 0)} {xyz(0, 0, 1)}
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
Accelerator "{accel}"
WorldBegin
ObjectBegin "target"
    {shape}
ObjectEnd
AttributeBegin
    Scale {xyz(1, 2.0 ** power, 1)}
    ObjectInstance "target"
AttributeEnd
AreaLightSource "diffuse" "bool twosided" true "rgb L" [1 1 1]
Shape "trianglemesh" "point3 P" [{light}] "integer indices" [0 1 2 0 2 3]
'''
        for mode in ('bvh', 'kdtree', 'wavefront'):
            accel = 'kdtree' if mode == 'kdtree' else 'bvh'
            flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
            if mode == 'wavefront':
                flags += WAVE
            for kind, power in (('subnormal', limit - 1), ('underflow', limit),
                                ('large', extreme), ('small', -extreme)):
                for shape in ('triangle', 'flat', 'cylinder', 'ribbon'):
                    family = 'instance' if shape == 'triangle' else f'curve/{shape}'
                    yield Case(f'{family}/{label}/{mode}/{kind}', scene(power, accel, shape),
                               flags=flags, size=(3, 3), mask='111101111',
                               control=scene(0, 'bvh', shape))


def instance_depth(fp64):
    # Advancing the object-space origin shortens the local ray. The center
    # emitter is at t=4, in front of the instance at t=5 (local t=2).
    # Its neighbors see the dark instance. The outer rays miss it entirely.
    # Offset the screen's bounding-box center along y to make the BVH visit
    # the instance first. A near-first traversal can hide an invalid hit t.
    z = 1 << (52 if fp64 else 23)
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    for name, transform in (
            ('static', f'Translate 0 0 -{z}'),
            ('moving', f'''ActiveTransform StartTime
    Translate -0.125 0 -{z}
    ActiveTransform EndTime
    Translate 0.125 0 -{z}
    ActiveTransform All''')):
        text = f'''Option "rendercoordsys" "world"
LookAt 0 0 5 0 0 0 0 1 0
Camera "perspective" "float fov" 18
Film "rgb" "bool savefp16" false "integer xresolution" 5 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 1
PixelFilter "box"
Integrator "path" "integer maxdepth" 0
WorldBegin
LightSource "infinite" "rgb L" [1 0 0]
ObjectBegin "screen"
    Shape "trianglemesh" "integer indices" [0 1 2]
        "point3 P" [-9.5 -6 {z} 9.5 -6 {z} 0 2 {z}]
ObjectEnd
AttributeBegin
    {transform}
    ObjectInstance "screen"
AttributeEnd
AttributeBegin
    AreaLightSource "diffuse" "rgb L" [0 1 0] "bool twosided" true
    Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [-1 -1 1 1 -1 1 0 1 1]
AttributeEnd
'''
        yield Case(f'instance-depth/{name}', text, flags=flags, size=(5, 1), mask='10101')


def closest_hits():
    # Both surfaces cover the center. Their material is the only visible
    # evidence of which primitive won the equal-distance comparison.
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    for shape in ('bilinear', 'triangle', 'curve'):
        for sign, view in ((-1, 'left'), (0, 'center'), (1, 'right')):
            x = sign * (1 if shape == 'curve' else 2)
            hdr = f'''Option "rendercoordsys" "world"
LookAt {x} 0 -2 0 0 0 0 1 0
Camera "perspective" "float fov" 45
Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 1
PixelFilter "box"
Integrator "path" "integer maxdepth" {int(shape == 'curve')}
WorldBegin
'''
            if shape == 'curve':
                hdr += 'LightSource "point" "point3 from" [1 0 -2] "rgb I" [10 10 10]\n'
            parts = []
            for side, color in ((-1, '1 0 0'), (1, '0 1 0')):
                if shape == 'curve':
                    cx, cz = side / 16, side / 32
                    points = ' '.join(f'{cx} {i} {cz}' for i in (-1.5, -.5, .5, 1.5))
                    surface = f'''Material "diffuse" "rgb reflectance" [{color}]
Shape "curve" "string type" "flat" "float width" .5 "integer splitdepth" 0 "point3 P" [{points}]'''
                else:
                    left, right = side / 2 - 1, side / 2 + 1
                    kind = ('"bilinearmesh"' if shape == 'bilinear' else
                            '"trianglemesh" "integer indices" [0 1 2 2 1 3]')
                    surface = f'''AreaLightSource "diffuse" "rgb L" [{color}] "bool twosided" true
Shape {kind} "point3 P" [{left} -1 0 {right} -1 0 {left} 1 0 {right} 1 0]'''
                parts.append(f'AttributeBegin\n{surface}\nAttributeEnd\n')
            for order, pair in (('forward', parts), ('reverse', parts[::-1])):
                yield Case(f'tie/{shape}/{view}/{order}', hdr + ''.join(pair),
                           flags=flags, size=(1, 1), replay=True)

    hdr = '''LookAt 0 0 0 0 0 2 0 1 0
Camera "perspective" "float fov" 45
Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 1
PixelFilter "box"
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "point" "point3 from" [0 0 0] "rgb I" [10 10 10]
MakeNamedMaterial "left" "string type" "diffuse" "rgb reflectance" [1 0 0]
MakeNamedMaterial "right" "string type" "diffuse" "rgb reflectance" [0 1 0]
'''
    tri = '''AttributeBegin
NamedMaterial "left"
Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [-1 -1 2 1 -1 2 0 1 2]
AttributeEnd
'''
    fiber = ('Shape "curve" "string type" "flat" "float width" .5 "integer splitdepth" 0 '
             '"point3 P" [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\n')
    cur = 'AttributeBegin\nNamedMaterial "right"\n' + fiber + 'AttributeEnd\n'
    for label, scene in (('triangle-first', tri + cur), ('curve-first', cur + tri)):
        yield Case(f'tie/mixed/{label}', hdr + scene, flags=flags, size=(1, 1), replay=True)

    # Reusing a direct-curve cache across definitions can retain an index
    # into the previous object, even when both graphics states are identical.
    defs = ''.join(f'ObjectBegin "fiber{i}"\n{fiber}ObjectEnd\n' for i in range(4))
    # Keep one instance transform in the control as well. Even an identity
    # transform propagates point error into the spawned shadow ray.
    control = (hdr + 'NamedMaterial "right"\nObjectBegin "fiber"\n' + fiber +
               'ObjectEnd\nObjectInstance "fiber"\n')
    for target in (0, 3):
        text = hdr + 'NamedMaterial "right"\n' + defs + f'ObjectInstance "fiber{target}"\n'
        yield Case(f'assembly/curves/{target}', text, flags=flags, size=(1, 1),
                   replay=True, control=control)


def packet_ties():
    """Exercise original leaf boundaries, packet boundaries and mixed shape dispatch."""
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    owners = (('red', '1 0 0'), ('green', '0 1 0'))
    header = '''Option "rendercoordsys" "world"
LookAt 0 0 -2 0 0 0 0 1 0
Camera "perspective" "float fov" 45
Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 1
PixelFilter "box"
Integrator "path" "integer maxdepth" 1
Accelerator "bvh"
WorldBegin
LightSource "point" "point3 from" [0 0 -2] "rgb I" [8 8 8]
Texture "opaque" "float" "constant" "float value" 1
'''
    for owner, color in owners:
        header += f'MakeNamedMaterial "{owner}" "string type" "diffuse" "rgb reflectance" [{color}]\n'

    def part(owner, shape):
        return f'AttributeBegin\nNamedMaterial "{owner}"\n{shape}\nAttributeEnd\n'

    def triangle(face, offset=0, alpha=False):
        opaque = ' "texture alpha" "opaque"' if alpha else ''
        return (f'Shape "trianglemesh" "integer indices" [0 1 2] "integer faceIndices" [{face}] '
                f'"point3 P" [{offset-1} -1 0 {offset+1} -1 0 {offset} 1 0]{opaque}')

    for count in (2, 8, 9, 17):
        for layout in ('same', 'shift', 'masked'):
            parts = []
            for i in range(count):
                offset = 0 if layout == 'same' else (2*i - count + 1) / 64
                owner = owners[int(i == count - 1)][0]
                parts.append(part(owner, triangle(100 + i, offset, layout == 'masked')))
            for view, eye in (('forward', 0), ('left', -1), ('right', 1)):
                base = header.replace('LookAt 0', f'LookAt {eye}')
                for order, seq in (('ab', parts), ('ba', parts[::-1])):
                    name = f'tie/packet/{count}/{layout}/{view}/{order}'
                    yield Case(name, base + ''.join(seq), flags=flags, size=(1, 1), replay=True)

    # The 65,536th primitive triggers parallel partitioning. The front/back
    # swap moves the first face to the end of a large identical-centroid leaf.
    # Both targets must keep the same winner in the four-thread replay.
    def copies(center, count):
        return ('Shape "trianglemesh" "integer indices" [' + '0 1 2 ' * count +
                f'] "point3 P" [{center-1} -1 0 {center+1} -1 0 {center} 2 0]')

    batch = (part('red', copies(10, 1)) + part('red', copies(0, 1)) +
             part('green', copies(10, 65533)) + part('green', copies(0, 1)))
    for label, x in (('pair', 0), ('large', 10)):
        base = header.replace('LookAt 0 0 -2 0', f'LookAt {x} 0 -2 {x}')
        base = base.replace('"point3 from" [0', f'"point3 from" [{x}')
        yield Case(f'tie/parallel/{label}', base + batch, flags=flags, size=(1, 1), replay=True)

    # A single unsplittable leaf must remain a leaf across the 16-bit boundary.
    # The last primitive is the only green one, so a truncated count is visible.
    for count in (65535, 65536, 65537):
        batch = part('red', copies(0, count - 1)) + part('green', copies(0, 1))
        yield Case(f'tie/leaf/{count}', header + batch, flags=flags, size=(1, 1), replay=True)

    plane = part('red', triangle(1))
    patch = 'Shape "bilinearmesh" "point3 P" [-1 -1 0 1 -1 0 -1 1 0 1 1 0]'
    shapes = (
        ('patch', patch),
        ('disk', 'Shape "disk" "float radius" 1'),
        ('sphere', 'Translate 0 0 1\nShape "sphere" "float radius" 1'),
        ('masked', triangle(2, alpha=True)),
        ('instance', 'ObjectInstance "overlap"'),
    )
    for shape, text in shapes:
        base = header
        if shape == 'instance':
            base += 'ObjectBegin "overlap"\n' + part('green', triangle(2)) + 'ObjectEnd\n'
        other = part('green', text)
        for order, pair in (('ab', plane + other), ('ba', other + plane)):
            for path, opts in (('cpu', flags), ('wavefront', flags + WAVE)):
                yield Case(f'tie/shapes/{shape}/{path}/{order}', base + pair,
                           flags=opts, size=(1, 1), replay=True)


def shared_edge_ties():
    """Equal keys in the partition and edge sort can change the visible face."""
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    base = '''Camera "perspective" "float fov" 10
Film "rgb" "bool savefp16" false "integer xresolution" 1 "integer yresolution" 1
Sampler "independent" "integer pixelsamples" 1
PixelFilter "box"
Integrator "path" "integer maxdepth" 0
'''

    def emitter(color, vertices, x=0):
        return (f'AttributeBegin\nTranslate {x} 0 0\n'
                f'AreaLightSource "diffuse" "rgb L" [{color}] "bool twosided" true\n'
                f'Shape "trianglemesh" "point3 P" [{vertices}]\nAttributeEnd\n')

    # The primary ray intersects only the diagonal shared by these two faces.
    # Off-axis faces force a median selection (4 primitives) or a partition
    # of 18 kd-tree edges without touching the ray.
    a = emitter('1 0 0', '-1 -1 4 1 -1 4 1 1 4')
    b = emitter('0 1 0', '-1 -1 4 1 1 4 -1 1 4')
    for label, accelerator, count in (
            ('equal', '"bvh" "string splitmethod" "equal" "integer maxnodeprims" 1', 4),
            ('kdtree', '"kdtree" "integer maxprims" 1', 9)):
        header = base + f'Accelerator {accelerator}\nWorldBegin\n'
        off_axis = ''.join(emitter('1 0 0', '-1 -1 4 1 -1 4 0 1 4', i + 2)
                           for i in range(2, count))
        for order, pair in (('ab', a + b), ('ba', b + a)):
            for path, opts in (('cpu', flags), ('wavefront', flags + WAVE)):
                yield Case(f'tie/edge/{label}/{path}/{order}', header + pair + off_axis,
                           flags=opts, size=(1, 1), replay=True)

    # The off-axis face pushes both overlapping centroids into the same
    # 10-bit cell. The final hit in that stable Morton run depends on order.
    h = base + 'Accelerator "bvh" "string splitmethod" "hlbvh" "integer maxnodeprims" 1\nWorldBegin\n'
    red = emitter('1 0 0', '-1 -1 4 1 -1 4 0 1 4')
    green = emitter('0 1 0', '-0.75 -1 4 1.25 -1 4 0.25 1 4')
    distant = emitter('1 0 0', '-1 -1 4 1 -1 4 0 1 4', 2048)
    for order, pair in (('ab', red + green), ('ba', green + red)):
        for path, opts in (('cpu', flags), ('wavefront', flags + WAVE)):
            yield Case(f'tie/hlbvh/cell/{path}/{order}', h + pair + distant,
                       flags=opts, size=(1, 1), replay=True)

    # Two different treelets tie. The upper SAH split is on x, whereas
    # continuing the Morton descent would visit the lower y centroid first.
    red = emitter('1 0 0', '-2 -1 4 1 -1 4 -0.5 1.5 4')
    green = emitter('0 1 0', '-1 -1.5 4 2 -1.5 4 0.5 1 4')
    for limit in (1, 255):
        header = h.replace('"integer maxnodeprims" 1', f'"integer maxnodeprims" {limit}')
        for path, opts in (('cpu', flags), ('wavefront', flags + WAVE)):
            yield Case(f'tie/hlbvh/upper/{path}/{limit}', header + red + green,
                       flags=opts, size=(1, 1), replay=True)


def imported_instances():
    # Import inside an object uses the active instance's geometry list.
    # The nested import and its two siblings cover different pixels.
    header = '''Film "rgb" "bool savefp16" false "integer xresolution" 5 "integer yresolution" 3
PixelFilter "box"
Camera "orthographic"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
ObjectBegin "group"
'''
    tail = '''ObjectEnd
ObjectInstance "group"
AreaLightSource "diffuse" "bool twosided" true "rgb L" [1 1 1]
Shape "trianglemesh" "point3 P" [-4 -4 4 4 -4 4 4 4 4 -4 4 4] "integer indices" [0 1 2 0 2 3]
'''
    for kind in ('triangles', 'curves'):
        def item(x):
            if kind == 'curves':
                line = ' '.join(f'{x} {y} 2' for y in (-.25, -.1, .1, .25))
                return f'Shape "curve" "string type" "flat" "float width" .2 "point3 P" [{line}]\n'
            return (f'Shape "trianglemesh" "point3 P" [{x - .25} -.25 2 {x + .25} -.25 2 {x} .25 2] '
                    '"integer indices" [0 1 2]\n')

        left, center, right = (item(x) for x in (-2 / 3, 0, 2 / 3))
        files = (('layer.pbrt', left + 'Import "nested.pbrt"\n'), ('nested.pbrt', center),
                 ('right.pbrt', right))
        for name, body in (('nested', 'Import "layer.pbrt"\n' + right),
                           ('siblings', 'Import "layer.pbrt"\nImport "right.pbrt"\n')):
            yield Case(f'assembly/import/{kind}/{name}', header + body + tail,
                       flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'),
                       size=(5, 3), replay=True, mask='111111000111111',
                       control=header + left + center + right + tail, files=files)


def emitter_scales(fp64):
    """Area and reciprocal area must stay finite at both projection scales."""
    power = 280 if fp64 else 40
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')

    def scene(exponent, accel, reverse):
        s = 2.0 ** exponent
        indices = '2 1 0' if reverse else '0 1 2'
        return f'''Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 1
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-3 3 -1 1]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
Accelerator "{accel}"
WorldBegin
AreaLightSource "diffuse" "bool twosided" true "rgb L" [1 1 1]
Shape "trianglemesh" "integer indices" [{indices}]
    "point3 P" [{-s} {-s} 2 {s} {-s} 2 0 {s} 2]
'''

    for mode in ('bvh', 'kdtree', 'wavefront'):
        accel = 'kdtree' if mode == 'kdtree' else 'bvh'
        args = flags + WAVE if mode == 'wavefront' else flags
        for label, scale, ordinary, mask in (('small', -power, 0, '010'), ('large', power, 3, '111')):
            for order in ('front', 'back'):
                reverse = order == 'back'
                yield Case(f'emitter/{mode}/{label}/{order}', scene(scale, accel, reverse),
                           flags=args, size=(3, 1), mask=mask, control=scene(ordinary, 'bvh', reverse))


def oblique_shadows(fp64):
    """Keep a visible lit pixel on each side of an instanced blocker."""
    lights = {
        'point': 'LightSource "point" "point3 from" [0 2 0] "rgb I" [10 10 10]',
        'distant': 'LightSource "distant" "point3 from" [0 1 -2] "point3 to" [0 0 0] '
                   '"rgb L" [1 1 1]',
    }
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')

    def scene(kind, light, uniform, power, accel):
        z = 2.0 ** power
        s = z if uniform else 1.0
        if kind == 'triangle':
            points = ' '.join(f'{x/s} {y/s} {2/z}' for x, y in
                              ((-.25, .75), (.25, .75), (0, 1.25)))
            shape = f'Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [{points}]'
        else:
            points = ' '.join(f'{x/s} {1/s} {2/z}' for x in (-.3, -.1, .1, .3))
            shape = (f'Shape "curve" "string type" "{kind}" "float width" {.15/s} '
                     f'"point3 P" [{points}]')
            if kind == 'ribbon':
                shape += ' "normal N" [0 0 -1 0 0 -1]'
        return f'''Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 1
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-3 3 -1 1]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
Accelerator "{accel}"
WorldBegin
{lights[light]}
ObjectBegin "blocker"
    {shape}
ObjectEnd
AttributeBegin
    Scale {s} {s} {z}
    ObjectInstance "blocker"
AttributeEnd
Material "diffuse" "rgb reflectance" [.5 .5 .5]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-3 -3 4 3 -3 4 3 3 4 -3 3 4]
'''

    exponent = 560 if fp64 else 80
    for light in lights:
        for kind in ('triangle', 'flat', 'cylinder', 'ribbon'):
            control = scene(kind, light, True, 0, 'bvh')
            for scale in ('axis', 'uniform'):
                for mode in ('bvh', 'kdtree', 'wavefront'):
                    accel = 'kdtree' if mode == 'kdtree' else 'bvh'
                    args = flags + WAVE if mode == 'wavefront' else flags
                    powers = [('small', -exponent), ('large', exponent)]
                    if kind == 'triangle' and scale == 'uniform':
                        # Below the exponent rescaling threshold the projected
                        # edges can still be smaller than the axial error bound.
                        mid = (49, 55, 80) if fp64 else (20, 24, 28)
                        powers.extend((f'narrow{i}', e) for i, e in enumerate(mid))
                    for label, power in powers:
                        text = scene(kind, light, scale == 'uniform', power, accel)
                        yield Case(f'oblique/{kind}/{light}/{scale}/{mode}/{label}', text,
                                   flags=args, size=(3, 1), mask='101', control=control)


def quad_shadows(fp64):
    # The center shadow ray always crosses (1, 0, 3). Increase the length of
    # its direction while preserving the incident radiance. The outer pixels
    # remain lit and two triangles independently verify the occlusion.
    near, far = (1 << 23, 1 << 26) if fp64 else (512, 1024)
    points = '"point3 P" [.5 -.5 3 1.5 -.5 3 .5 .5 3 1.5 .5 3]'
    flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
    for mode in ('path', 'wavefront'):
        args = flags + WAVE if mode == 'wavefront' else flags
        for accel in ('bvh', 'kdtree'):
            for label, d in (('near', near), ('far', far)):
                intensity = 2 * d * d
                scene = f'''Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 1
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-3 3 -1 1]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
Accelerator "{accel}"
WorldBegin
LightSource "point" "point3 from" [{d} 0 {4-d}] "rgb I" [{intensity} {intensity} {intensity}]
Material "diffuse" "rgb reflectance" [.5 .5 .5]
Shape "trianglemesh" "point3 P" [-6 -3 4 0 3 4 6 -3 4]
'''
                quad = scene + f'Shape "bilinearmesh" {points}\n'
                triangles = scene + f'Shape "trianglemesh" {points} "integer indices" [0 1 2 1 3 2]\n'
                yield Case(f'shadow/quad/{mode}/{accel}/{label}', quad, flags=args,
                           size=(3, 1), mask='101', control=triangles)


def shadow_limits(fp64):
    # The reference promotes 0.0001f before subtraction in a double build.
    # Place the blocker on the center shadow ray, including t == tMax. The
    # other eight pixels stay lit, so a black frame cannot pass as a hit.
    limits = ((.99989, .999899999999, .999900000001, .9999000000025262, .999900000004, .99991)
              if fp64 else (.99989, .9998998, .99989993, .9998999834060669, .99990006, .99991))
    labels = ('near', 'below', 'inside', 'endpoint', 'outside', 'far')
    for mode in ('path', 'volpath', 'wavefront', 'bdpt'):
        flags = ('--disable-pixel-jitter', '--disable-wavelength-jitter')
        integrator = mode
        if mode == 'wavefront':
            flags += WAVE
            integrator = 'volpath'
        for label, t in zip(labels, limits, strict=True):
            x, w = 2 * t, .000021
            text = f'''Option "rendercoordsys" "world"
Film "rgb" "bool savefp16" false "integer xresolution" 3 "integer yresolution" 3
PixelFilter "box"
LookAt 0 0 -2 0 0 0 0 1 0
Camera "perspective" "float fov" 44
Sampler "independent" "integer pixelsamples" 1
Integrator "{integrator}" "integer maxdepth" 1
Accelerator "bvh"
WorldBegin
LightSource "point" "point3 from" [2 0 -2] "rgb I" [16 16 16]
Material "diffuse" "rgb reflectance" [.5 .5 .5]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-2 -2 0 -2 2 0 2 2 0 2 -2 0]
Shape "trianglemesh" "integer indices" [0 1 2] "point3 P" [{x-w} {-w} {-x} {x+w} {-w} {-x} {x} {w} {-x}]
'''
            mask = '111111111' if label in ('outside', 'far') else '111101111'
            for accel in ('bvh', 'kdtree'):
                yield Case(f'shadow/{mode}/{accel}/{label}', text.replace('"bvh"', f'"{accel}"'),
                           flags=flags, size=(3, 3), mask=mask,
                           control=text if accel == 'kdtree' else '')


def baseline_cases(fp64=False):
    yield from emitter_scales(fp64)
    yield from oblique_shadows(fp64)
    yield from shadow_limits(fp64)
    yield from quad_shadows(fp64)
    yield from imported_instances()
    yield from instance_depth(fp64)
    yield from closest_hits()
    yield from packet_ties()
    yield from shared_edge_ties()
    yield from scaled_instances(fp64)
    yield from slab_rays(fp64)
    yield from edges()
    yield from displacements(fp64)
    yield from mixtures()
    yield from texture_filtering()
    yield from material_inputs()
    yield from terminal_glass()
    yield from media()
    yield from clouds()
    yield from custom_spectra()
    yield from nanovdb(fp64)
    yield from integrators()
    yield from long_chains()
    yield from signed_filters()
    yield from photon_grids(fp64)
    yield from photon_previews()
    yield from measured()
    yield from lights()
    yield from image_lights()
    yield from textures(fp64)
    yield from texels()
    yield from decoding()
    yield from scalar_textures(fp64)
    yield from varying_alpha()
    yield from patterns()
    yield from moving()
    yield from medium_boundary_motion()
    yield from subsurface_motion()
    yield from sampling()
    yield from cameras()
    yield from sensors()
    yield from surfaces()


def loop_subdivision():
    # An open square fan with one valence-four interior vertex. The first
    # level moves each boundary corner to 3/4 of its original position.
    # Limit projection (1/5 per adjacent boundary vertex) yields corners at
    # (+/-0.65, +/-0.65) and side midpoints at (+/-0.9, 0) or (0, +/-0.9).
    header = '''Film "rgb" "bool savefp16" false "integer xresolution" 19 "integer yresolution" 19
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-1.2 1.2 -1.2 1.2]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
Material "diffuse"
'''
    fan = '''"point3 P" [-1 -1 2  1 -1 2  1 1 2  -1 1 2  0 0 2]
    "integer indices" [0 4 1  1 4 2  2 4 3  3 4 0]
'''
    polygon = '''Shape "trianglemesh"
    "point3 P" [-.65 -.65 2  0 -.9 2  .65 -.65 2  .9 0 2  .65 .65 2
                 0 .9 2  -.65 .65 2  -.9 0 2  0 0 2]
    "integer indices" [0 8 1  1 8 2  2 8 3  3 8 4  4 8 5  5 8 6  6 8 7  7 8 0]
'''
    # Film samples lie at multiples of 2.4/19. Sky is visible outside the
    # octagon 13 max(|x|,|y|) + 5 min(|x|,|y|) <= 13 * .9.
    mask = ''.join('1' if 13 * max(abs(x), abs(y)) + 5 * min(abs(x), abs(y)) > 13 * .9 * 19 / 2.4 else '0'
                   for y in range(-9, 10) for x in range(-9, 10))
    yield Case('geometry/loopsubdiv/limit', header + 'Shape "loopsubdiv" "integer levels" 1 ' + fan,
               flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'), size=(19, 19),
               mask=mask, control=header + polygon, contrast=header + 'Shape "trianglemesh" ' + fan)


def realistic_pupil(fp64=False):
    # Reuse the singlet from check_camera_cli. A single independent lens
    # sample per pixel makes the aperture's vignette visible. Keep pixel
    # jitter enabled because disabling it also centers the lens sample.
    # The explicit 16 mm aperture must give the same image with either
    # physical stop. A circular aperture transmits 37/48 or 38/48 rays.
    mask = ('101010000001011000001011110100010000111010000000' if fp64 else
            '100011110011000100010000001010100010000100000101')
    text = '''Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 6
PixelFilter "box"
Camera "realistic" "string lensfile" "lens.dat" "float aperturediameter" 16
    "float focusdistance" 2 "string aperture" "star"
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 0
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''
    yield Case('camera/realistic/pupil', text, (37,),
               flags=('--disable-wavelength-jitter',), size=(8, 6), mask=mask,
               files=(('lens.dat', LENS), ('wide.dat', LENS.replace('0 45 0 16', '0 45 0 20'))),
               control=text.replace('lens.dat', 'wide.dat'),
               contrast=text.replace(' "string aperture" "star"', ''))


def observatory():
    """Keep the authored world intact while varying incompatible render settings."""
    base = Path(__file__).resolve().parents[1] / 'scenes/observatory'
    original = (base / 'observatory.pbrt').read_text(encoding='utf-8')
    world = (base / 'world.pbrt').read_text(encoding='utf-8')
    assets = tuple((name, (base / name).read_bytes()) for name in
                   ('atlas.png', 'winter.png', 'luna.png', 'corona.png', 'prism.ply'))
    files = assets + (('world.pbrt', world),)

    def setup(size, *, camera=None, sampler='"zsobol" "integer pixelsamples" 4',
              integrator=None, pixel_filter=None):
        width, height = size
        options = {
            'Film': f'"rgb" "integer xresolution" {width} "integer yresolution" {height} "bool savefp16" false',
            'Camera': camera, 'Sampler': sampler, 'Integrator': integrator, 'PixelFilter': pixel_filter,
        }
        lines = []
        for line in original.splitlines():
            name = line.partition(' ')[0]
            lines.append(f'{name} {options[name]}' if options.get(name) else line)
        return '\n'.join(lines) + '\n'

    # An explicit unit scale must match the implicit one. Removing only
    # the print or the fog must have a visible effect, leaving all other
    # geometry and lighting, including the lamp's emission, unchanged.
    size = (128, 80)
    text = setup(size)
    for name, flags, directive in (
        ('chart', (), 'Texture "print" "spectrum" "imagemap"'),
        ('mist', WAVE, 'MakeNamedMedium "mist" "string type" "homogeneous"'),
    ):
        if world.count(directive) != 1:
            raise ValueError(f'Expected one {directive} in the observatory')
        variants = tuple((f'scale{i}.pbrt', world.replace(directive, f'{directive} "float scale" {i}'))
                         for i in (0, 1))
        yield Case(f'observatory/{name}', text, flags=flags, size=size, files=files + variants,
                   control=text.replace('world.pbrt', 'scale1.pbrt'),
                   contrast=text.replace('world.pbrt', 'scale0.pbrt'))

    size = (64, 40)
    yield Case('observatory/orthographic', setup(size, camera='"orthographic" "float screenwindow" [-8 8 -5 5]',
               sampler='"stratified" "integer xsamples" 2 "integer ysamples" 2',
               integrator='"bdpt" "integer maxdepth" 3', pixel_filter='"box"'), size=size, files=files)
    yield Case('observatory/realistic', setup(size, camera='"realistic" "string lensfile" "lens.dat" '
               '"float aperturediameter" 16 "float focusdistance" 11.45',
               sampler='"paddedsobol" "integer pixelsamples" 4'),
               size=size, files=files + (('lens.dat', LENS),))
    size = (64, 32)
    yield Case('observatory/panorama', setup(size, camera='"spherical" "string mapping" "equalarea"',
               sampler='"halton" "integer pixelsamples" 4', pixel_filter='"triangle"'),
               size=size, files=files)

    # A display connection routes CPU wavefront renderers with a tiled
    # fast path through their queue implementation. Keep this a single tile.
    size = (24, 15)
    yield Case('preview/observatory/wavefront', setup(size), flags=WAVE, size=size, files=files, replay=True)


def ptex_quads(colors):
    # One level of 2x2 RGB floats per quad, with no adjacent faces. Keep
    # channel planes zipped even for flat colors so each face has a payload.
    n = len(colors)
    info = zlib.compress(struct.pack('<bbBB4i', 1, 1, 0, 0, -1, -1, -1, -1) * n)
    means = zlib.compress(b''.join(struct.pack('<3f', *rgb) for rgb in colors))
    blocks = [zlib.compress(b''.join(struct.pack('<f', value) * 4 for value in rgb))
              for rgb in colors]
    offsets = zlib.compress(b''.join(struct.pack('<I', (1 << 30) | len(b)) for b in blocks))
    data = offsets + b''.join(blocks)
    header = struct.pack('<4sIIIiHH6IQII', b'Ptex', 1, 1, 3, -1, 3, 1, n, 40, len(info),
                         len(means), 16, 0, len(data), 0, 0)
    return header + bytes(40) + info + means + struct.pack('<QII', len(data), len(offsets), n) + data


def ptex_ply(faces, *, foreground=False):
    """Two visible patches, with optional foreground vertices for a pentagon."""
    vertices = [
        '-2 -1 2 0 0', '0 -1 2 1 0', '0 1 2 1 1', '-2 1 2 0 1',
        '0 -1 2 0 0', '2 -1 2 1 0', '1 1 2 0.5 1',
    ]
    if foreground:
        vertices.extend(['-2 -1 1 0 0', '2 -1 1 1 0', '2 1 1 1 1',
                         '0 2 1 0.5 1', '-2 1 1 0 1'])
    header = f'''ply
format ascii 1.0
element vertex {len(vertices)}
property float x
property float y
property float z
property float u
property float v
element face {len(faces)}
property list uchar int vertex_indices
property int face_indices
end_header
'''
    return header + ''.join(row + '\n' for row in [*vertices, *faces])


def ptex_faces():
    header = '''Film "rgb" "bool savefp16" false "integer xresolution" 2 "integer yresolution" 1
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-2 2 -1 1]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "point" "point3 from" [0 0 0] "rgb I" [12 12 12]
'''
    left = '-2 -1 2  0 -1 2  -2 1 2  0 1 2'
    right = '0 -1 2  2 -1 2  0 1 2  2 1 2'
    faces = f'''Texture "paint" "spectrum" "ptex" "string filename" "faces.ptx" "string encoding" "linear"
Material "diffuse" "texture reflectance" "paint"
Shape "bilinearmesh" "point3 P" [{left}  {right}]
    "integer indices" [0 1 2 3  4 5 6 7] "integer faceIndices" [1 0]
'''
    control = f'''Material "diffuse" "rgb reflectance" [0 1 0]
Shape "bilinearmesh" "point3 P" [{left}]
Material "diffuse" "rgb reflectance" [1 0 0]
Shape "bilinearmesh" "point3 P" [{right}]
'''
    yield Case('ptex/quad/faces', header + faces,
               flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'), size=(2, 1),
               mask='11', files=(('faces.ptx', ptex_quads([(1, 0, 0), (0, 1, 0)])),),
               control=header + control, contrast=header + faces.replace('[1 0]', '[0 1]'))
    field = ' "integer faceIndices" [1 0]'
    # Missing or incomplete face maps must default to face zero for every patch.
    for name, mapping in (('default', ''), ('short', ' "integer faceIndices" [1]'),
                          ('long', ' "integer faceIndices" [1 0 1]')):
        yield Case(f'ptex/quad/{name}', header + faces.replace(field, mapping),
                   flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'), size=(2, 1),
                   mask='11', files=(('faces.ptx', ptex_quads([(1, 0, 0), (0, 1, 0)])),),
                   control=header + faces.replace('[1 0]', '[0 0]'), contrast=header + faces)

    # Mixed PLY readers store triangles and quads separately. Each list
    # must retain its own face IDs even after reordering. Swap both the
    # palette and IDs in the control, only the IDs in the contrast.
    ply = ptex_ply(['4 0 1 2 3 {}', '3 4 5 6 {}'])
    shape = 'Shape "plymesh" "string filename" "mixed.ply"'
    for name, mesh in (
        ('mixed', shape),
        ('displaced', 'Texture "bump" "float" "constant" "float value" 0\n' +
         shape + ' "texture displacement" "bump" "float edgelength" [1]'),
    ):
        scene = header + faces.split('Shape "bilinearmesh"')[0] + mesh + '\n'
        reversed_ids = scene.replace('mixed.ply', 'swapped.ply')
        yield Case(f'ptex/ply/{name}', scene,
                   flags=('--disable-pixel-jitter', '--disable-wavelength-jitter'), size=(2, 1),
                   mask='11', files=(('faces.ptx', ptex_quads([(1, 0, 0), (0, 1, 0)])),
                                     ('swapped.ptx', ptex_quads([(0, 1, 0), (1, 0, 0)])),
                                     ('mixed.ply', ply.format(1, 0)), ('swapped.ply', ply.format(0, 1))),
                   control=reversed_ids.replace('faces.ptx', 'swapped.ptx'), contrast=reversed_ids)


def decoder_case(name, w, h, source, control):
    """Compare all texels with independent encodings at their centers."""
    def scene(filename):
        return f'''Film "rgb" "bool savefp16" false "integer xresolution" {w} "integer yresolution" {h}
PixelFilter "box"
Camera "orthographic" "float screenwindow" [-1 1 -1 1]
Sampler "independent" "integer pixelsamples" 1
Integrator "path" "integer maxdepth" 1
WorldBegin
LightSource "point" "point3 from" [0 0 0] "rgb I" [12 12 12]
Texture "paint" "spectrum" "imagemap" "string filename" "{filename}"
    "string encoding" "linear" "string filter" "point"
Material "diffuse" "texture reflectance" "paint"
Shape "bilinearmesh" "point3 P" [-1 -1 2  1 -1 2  -1 1 2  1 1 2]
'''
    white = ('white.png', png(1, 1, 3, b'\0\xff\xff\xff'))
    return Case(name, scene(source[0]),
                flags=('--disable-pixel-jitter', '--disable-wavelength-jitter', '--disable-texture-filtering'),
                size=(w, h), files=(source, control, white), control=scene(control[0]),
                contrast=scene(white[0]))


def png_predictors():
    """Exercise all five PNG row filters, including Paeth ties and wraparound."""
    w, h = 8, 8
    plain = bytearray()
    encoded = bytearray()
    prev = bytes(3 * w)
    for y, kind in enumerate((0, 1, 2, 3, 4, 4, 4, 4)):
        row = bytes((41 + 68 * x + 96 * y + 28 * x * y + 33 * k) & 255
                    for x in range(w) for k in range(3))
        plain.extend(b'\0' + row)
        encoded.append(kind)
        for i, value in enumerate(row):
            left = row[i - 3] if i >= 3 else 0
            up = prev[i]
            corner = prev[i - 3] if i >= 3 else 0
            estimate = left + up - corner
            paeth = min((left, up, corner), key=lambda v: abs(estimate - v))
            predict = (0, left, up, (left + up) // 2, paeth)[kind]
            encoded.append((value - predict) & 255)
        prev = row
    yield decoder_case('image/png/predictors', w, h, ('filtered.png', png(w, h, 3, encoded)),
                       ('plain.png', png(w, h, 3, plain)))


def hdr_rgbe():
    """Decode both RGBE storage modes and compare with bottom-up Float32 PFM."""
    for w, label in ((4, 'flat'), (8, 'rle')):
        h = 2
        header = f'#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {h} +X {w}\n'.encode('ascii')
        data = bytearray(header)
        rows = []
        for y in range(h):
            row = [(128 + x * 8, 176 - 32 * y, 30 + x + y, 128 - y) for x in range(w)]
            row[0] = (0, 0, 0, 0)
            if w < 8:
                data.extend(v for p in row for v in p)
            else:
                data.extend((2, 2, 0, w))
                for channel in zip(*row):
                    if len(set(channel[1:])) == 1:
                        data.extend((1, channel[0], 128 + w - 1, channel[1]))
                    else:
                        data.extend((w, *channel))
            values = [v * 2.0 ** (e - 136) if e else 0.0
                      for r, g, b, e in row for v in (r, g, b)]
            rows.append(struct.pack(f'<{len(values)}f', *values))
        pfm = f'PF\n{w} {h}\n-1\n'.encode('ascii') + b''.join(reversed(rows))
        yield decoder_case(f'image/rgbe/{label}', w, h, ('input.hdr', bytes(data)), ('expected.pfm', pfm))


def wavefront_previews():
    # Use new seeds with a display connection to exercise the untiled
    # subsurface and volumetric queues, checking against the tiled image.
    for group, source in ((subsurface_motion(), 'subsurface/indirect/wavefront'),
                          (media(), 'media/grid/wavefront/d3')):
        case = next(c for c in group if c.name == source)
        yield Case(f'preview/{source}', case.text, (19,), case.flags, case.size, replay=True)


def additional_cases(fp64=False):
    yield from loop_subdivision()
    yield from realistic_pupil(fp64)
    yield from observatory()
    yield from wavefront_previews()
    for case in (*ptex_faces(), *png_predictors(), *hdr_rgbe()):
        yield case
        yield replace(case, name=case.name + '/wavefront', flags=case.flags + WAVE)


def transport_cases(fp64=False):
    """Focused follow-ups to the first coverage pass, kept independently selectable."""
    # The light image controls emitted radiance. The mesh image controls
    # sampling, independently, even for a spatially constant emitter.
    distribution = ' "string emissionfilename" "map.pfm"'
    patch = ('Shape "bilinearmesh" "point3 P" [-2 4 -1  1 4 -1  -2 4 1  1 4 1] '
             '"integer indices" [0 1 2 3]')
    image = 'AreaLightSource "diffuse" "string filename" "odd.png" "bool twosided" true "float scale" 12'
    # Let the BVH compare the textured emitter's power bound with a second light.
    other = 'LightSource "point" "point3 from" [-1 3 0] "rgb I" [1 1 1]'
    maps = (('copy.pfm', dict(map_bytes())['map.pfm']),)
    for mode in ('path', 'wavefront', 'bdpt', 'lightpath'):
        wave = mode == 'wavefront'
        header = room(integrator='path' if wave else mode).partition('WorldBegin')[0]
        for label, light in (('radiance', image), ('sampling', AREA), ('both', image)):
            source = f'{header}WorldBegin\n{other}\nAttributeBegin\n{light}\n{patch}'
            end = '\nAttributeEnd' + FLOOR
            if label == 'radiance':
                text, control = source + end, source + ' "string emissionfilename" ""' + end
                contrast = source + distribution + end
            else:
                text = source + distribution + end
                control = text.replace('map.pfm', 'copy.pfm')
                contrast = text.replace('map.pfm', 'rgb.png')
            yield Case(f'patch-map/{label}/{mode}', text, (5,), WAVE if wave else (),
                       files=maps if label != 'radiance' else (), control=control, contrast=contrast)

    # The camera hits an emissive dielectric exactly at the depth limit.
    # No refracted direction is evaluated. Only the active wavelengths
    # and their PDFs can affect the film or the MLT normalization.
    for surface in terminal_glass():
        if not surface.name.startswith('terminal/path/'):
            continue
        for mode in ('bdpt', 'mlt'):
            params = f'Integrator "{mode}"'
            if mode == 'mlt':
                params += ' "integer bootstrapsamples" 256 "integer chains" 4 "integer mutationsperpixel" 16'
            text = surface.text.replace('Integrator "path"', params)
            yield Case('wavelength-walk/' + mode + '/' + surface.name.split('/')[-1], text,
                       size=surface.size, control=text.replace('glass-BK7', 'glass-F11'),
                       contrast=text.replace('"spectrum eta" "glass-BK7"', '"float eta" 1.5'))

    # The camera views a black diffuse emitter. Its BSDF cannot scatter.
    # Only a light subpath can reach the glass behind the camera.
    light_walk = '''Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 6
PixelFilter "box"
Camera "perspective" "float fov" 36
Sampler "independent" "integer pixelsamples" 4
Integrator "bdpt" "integer maxdepth" 1
WorldBegin
AttributeBegin
    Material "diffuse" "rgb reflectance" [0 0 0]
    AreaLightSource "diffuse" "rgb L" [1 0.75 0.5] "bool twosided" true
    Shape "disk" "float radius" 2 "float height" 2
AttributeEnd
Material "dielectric" "spectrum eta" "glass-BK7"
Shape "disk" "float radius" 32 "float height" -1
'''
    yield Case('wavelength-walk/bdpt/light', light_walk, size=(8, 6),
               control=light_walk.replace('glass-BK7', 'glass-F11'),
               contrast=light_walk.replace('"spectrum eta" "glass-BK7"', '"float eta" 1.5'))


def cases(fp64=False):
    yield from baseline_cases(fp64)
    yield from additional_cases(fp64)
    yield from transport_cases(fp64)
