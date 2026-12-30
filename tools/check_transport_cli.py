#!/usr/bin/env python3
"""Check v4 scene-option contrasts on decoded CPU images, not EXR metadata."""

import argparse
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

from check_sppm import command, render


SCENE = '''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 0 1.6 -5  0 0.95 0.5  0 1 0
Camera "perspective" "float fov" 36
Sampler {sampler}
Integrator "{integrator}" "integer maxdepth" 6 {options}
WorldBegin
LightSource "infinite" "rgb L" [0.14 0.18 0.24]
AttributeBegin
    AreaLightSource "diffuse" "rgb L" [12 10 8] "bool twosided" true
    Shape "trianglemesh" "point3 P" [-2 4 -1  1 4 -1  1 4 1  -2 4 1] "integer indices" [0 1 2  0 2 3]
AttributeEnd
Material "diffuse" "rgb reflectance" [0.6 0.65 0.7]
Shape "trianglemesh" "point3 P" [-7 0 -4  7 0 -4  7 0 4  -7 0 4  -7 6 4  7 6 4]
    "integer indices" [0 2 1  0 3 2  3 4 5  3 5 2]
{material}
Translate 0.5 0.8 0.3
Shape "sphere" "float radius" 0.8
'''


ALPHA_TEXTURES = '''Texture "zero" "float" "constant" "float value" -0
Texture "negative" "float" "constant" "float value" -0.25
Texture "one" "float" "constant" "float value" 1
Texture "right" "float" "scale" "texture tex" "zero" "float scale" 1
Texture "left" "float" "scale" "texture tex" "one" "texture scale" "right"
Texture "product" "float" "scale" "float tex" 0 "float scale" 2
'''
HIDDEN = ('"float alpha" 0', '"texture alpha" "zero"', '"texture alpha" "right"',
          '"texture alpha" "left"')
MASKED = ('"float alpha" -0.25', '"texture alpha" "negative"', '"texture alpha" "product"')


def check_alpha_emitters(exe, root):
    # Only a constant zero makes the light invisible while preserving emission.
    # A scale with a unit operand inherits its other operand's texture type.
    scene = '''Film "rgb" "integer xresolution" 4 "integer yresolution" 4
PixelFilter "box"
Camera "orthographic"
Sampler "sobol" "integer pixelsamples" 64
Integrator "{mode}" "integer maxdepth" 1 {options}
WorldBegin
''' + ALPHA_TEXTURES + '''Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]
Shape "trianglemesh" "point3 P" [-1 -1 2  1 -1 2  1 1 2  -1 1 2] "integer indices" [0 2 1 0 3 2]
AreaLightSource "diffuse" "bool twosided" true "rgb L" [1 1 1]
Shape "disk" "float height" 1.75 "float radius" 1.5 {alpha}
'''
    mlt = '"integer chains" 4 "integer bootstrapsamples" 1024 "integer mutationsperpixel" 64'

    def image(mode, alpha, *, allow_black=False):
        text = scene.format(mode=mode, alpha=alpha, options=mlt if mode == 'mlt' else '')
        (root / 'scene.pbrt').write_text(text, encoding='ascii')
        return render(exe, root, 1, 4, 4, allow_black=allow_black)

    for mode in ('path', 'bdpt', 'lightpath', 'mlt'):
        reference = image(mode, HIDDEN[0])
        if mode == 'path':
            assert image(mode, '"texture alpha" "one"') != reference
        for alpha in HIDDEN[1:]:
            assert image(mode, alpha) == reference, (mode, alpha)
    for alpha in MASKED:
        data = image('path', alpha, allow_black=True)
        assert not any(struct.unpack('<48f', data)), alpha


def check_simplevolpath(exe, root):
    header = '''Film "rgb" "integer xresolution" 4 "integer yresolution" 4
Camera "perspective" "float fov" 24
Sampler "independent" "integer pixelsamples" 4
Integrator "simplevolpath" "integer maxdepth" 0
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
'''
    src, dst = root / 'scene.pbrt', root / 'out.pfm'
    sphere = 'Translate 0 0 3\nShape "sphere" "float radius" 2\n'
    black = 'Material "diffuse" "rgb reflectance" [0 0 0]\n'
    white = 'Material "diffuse" "rgb reflectance" [1 1 1]\n'
    mix = '''MakeNamedMaterial "black" "string type" "diffuse" "rgb reflectance" [0 0 0]
MakeNamedMaterial "white" "string type" "diffuse" "rgb reflectance" [1 1 1]
Material "mix" "string materials" ["black" "white"] "float amount" '''
    light_error = b'only supports area and infinite light sources'
    surface_error = b"doesn't support surface scattering"
    lamp = ALPHA_TEXTURES + 'Translate 9 0 0\nAreaLightSource "diffuse"\nShape "disk" '
    for name, body, message in (
        ('point', 'LightSource "point"\n', light_error),
        ('distant', 'LightSource "distant"\n', light_error),
        *((alpha, lamp + alpha, light_error) for alpha in HIDDEN),
        ('diffuse', white + sphere, surface_error),
        ('mix', mix + '1\n' + sphere, surface_error),
        ('glass', 'Material "dielectric"\n' + sphere, surface_error),
    ):
        src.write_text(header + body, encoding='ascii')
        for threads, prior in ((1, None), (2, b'previous image')):
            dst.unlink(missing_ok=True)
            if prior is not None:
                dst.write_bytes(prior)
            result = subprocess.run([*command(exe), '--nthreads', str(threads), '--outfile', dst, src],
                                    cwd=root, capture_output=True, timeout=30)
            assert result.returncode > 0, (name, result.returncode, result.stderr)
            assert message in b' '.join(result.stderr.split()), (name, result.stderr)
            if prior is None:
                assert not dst.exists(), (name, 'created an image after SimpleVolPath failed')
            else:
                assert dst.read_bytes() == prior, (name, 'overwrote an image after SimpleVolPath failed')

    def image(body, *, allow_black=False):
        src.write_text(header + body, encoding='ascii')
        return render(exe, root, 2, width=4, height=4, allow_black=allow_black)

    # Reject scattering only when a real BSDF sample is obtained. A missed
    # scatterer and a transparent boundary leave the environment visible.
    empty = image('')
    for alpha in MASKED:
        assert image(lamp + alpha) == empty, alpha
    assert image(white + 'Translate 9 0 0\n' + sphere) == empty
    assert image('Material "interface"\n' + sphere) == empty
    for mat in (black, mix + '0\n'):
        data = image(mat + sphere, allow_black=True)
        assert all(x == 0 for x in struct.unpack('<48f', data)), 'black BSDF leaked environment light'
    image('AreaLightSource "diffuse" "rgb L" [2 2 2] "bool twosided" true\n' + black + sphere)


def check_texture_coordinates(exe, root, fp64=False):
    # Independent of the camera translation: moving the 3D texture by one
    # cell swaps its colors. The transform belongs to Texture, not Shape.
    def image(x, z=.5, integrator="path", offset=0):
        scene = f'''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 0 0 {offset} 0 0 {offset + 1} 0 1 0
Camera "perspective" "float fov" 36
Sampler "sobol" "integer pixelsamples" 8
Integrator "{integrator}" "integer maxdepth" 6
WorldBegin
Translate 0 0 {offset}
LightSource "infinite" "rgb L" [0.3 0.5 0.8]
LightSource "point" "point3 from" [1 2 2] "rgb I" [5 7 4]
AttributeBegin
    Translate {x} 0.25 {z}
    Scale 0.5 0.5 0.5
    Texture "board" "spectrum" "checkerboard" "integer dimension" 3
        "rgb tex1" [0.8 0.1 0.2] "rgb tex2" [0.3 0.2 0.7]
AttributeEnd
Material "diffuse" "texture reflectance" "board"
Shape "trianglemesh" "point3 P" [-5 -5 6 5 -5 6 5 5 6 -5 5 6] "integer indices" [0 2 1 0 3 2]
'''
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        return struct.unpack('<1152f', render(exe, root, 1))

    if fp64:
        # At z=0.5 the wall sits on an exact integer checker seam where
        # 1-ULP FP64 intersection rounding flips floor(p.z); check inside-cell
        # z=0.375 for cross-port FP64 CameraWorld invariance and RGB parity.
        a, b = image(.375, .375), image(.875, .375)
        assert image(.375, .375, offset=65536) == a, 'CameraWorld checker translation'
        delta = sum(abs(x - y) for x, y in zip(a, b)) / len(a)
        assert abs(delta - .09239037) < 1e-4, ('3D checker shift (FP64)', delta)
        checks = [
            (a, 334, (.1643827, .0944600, .5257832)),
            (image(.375, .375, 'bdpt'), 278, (.4004650, .1066553, .4227328)),
        ]
    else:
        a, b = image(.375), image(.875)
        # CameraWorld must cancel this common translation *before* triangle
        # interpolation. The wall is exactly on a checker boundary in Z.
        assert image(.375, offset=65536) == a, 'CameraWorld checker translation'
        delta = sum(abs(x - y) for x, y in zip(a, b)) / len(a)
        # A single ulp in the ray direction can change floor(p.z) at
        # the seam. Check both the v4 seam and interior cells.
        shift = .06432469
        first = (.23121287, .06240569, .46245888)
        second = (.17238423, .08172949, .40250301)
        assert abs(delta - shift) < 1e-4, ('3D checker shift', delta, shift)
        checks = [
            (a, 32, first),
            (b, 32, second),
            (image(.375, .375), 334, (.16438323, .09446042, .52578425)),
            (image(.375, .375, 'bdpt'), 278, (.53509903, .14775755, .47564664)),
        ]
    for rgb, pixel, expected in checks:
        actual = rgb[3 * pixel:3 * pixel + 3]
        assert max(abs(x - y) for x, y in zip(actual, expected)) < 1e-4, (
            '3D checker RGB', pixel, actual, expected)


def check_cloud_options(exe, root):
    header = '''Film "rgb" "integer xresolution" 2 "integer yresolution" 2
Camera "perspective"
Sampler "independent" "integer pixelsamples" 1
Integrator "volpath" "integer maxdepth" 1
WorldBegin
LightSource "infinite"
MakeNamedMedium "sky" "string type" "cloud"
    "float frequency" 2
'''
    src, dst = root / 'scene.pbrt', root / 'out.pfm'
    # ReportUnused visits the most recent declaration first. A matching
    # name alone cannot shadow a parameter of a different type.
    for key, params in (
        ('scale', '"float scale" 2'),
        ('Le', '"rgb Le" [1 2 3]'),
        ('Lescale', '"float Lescale" 2'),
        ('unknown', '"float unknown" 1'),
        ('density', '"integer density" 1\n    "float density" 0.5'),
        ('p1', '"vector3 p1" [1 1 1]'),
        ('sigma_a', '"float sigma_a" 0.5'),
        ('sigma_s', '"texture sigma_s" "paint"'),
        ('sigma_s', '"rgb sigma_s" [1 1 1]\n    "spectrum sigma_s" [400 1 700 2]'),
        ('Le', '"float scale" 2\n    "rgb Le" [1 1 1]'),
    ):
        scene = header + '    ' + params + '\n'
        src.write_text(scene, encoding='ascii')
        dst.unlink(missing_ok=True)
        result = subprocess.run([*command(exe), '--nthreads', '1', '--outfile', dst, src],
                                cwd=root, capture_output=True, timeout=30)
        assert result.returncode > 0, (params, result.returncode, result.stderr)
        assert not dst.exists(), (params, 'created output for an invalid cloud')
        # Column numbering differs across ports, but the file and line must
        # point at the offending key, not the MakeNamedMedium directive.
        line = scene[:scene.index(f' {key}"')].count('\n') + 1
        diagnostic = rf'(?<![\w.-])scene\.pbrt:{line}:[0-9]+:[ \t]*"{key}": unused parameter\.'
        assert re.search(diagnostic.encode('ascii'), result.stderr), (params, result.stderr)

    # Repeating the same name and type is a valid override.
    src.write_text(header + '    "float frequency" 5\n', encoding='ascii')
    render(exe, root, 1, width=2, height=2)


def check_medium_space(exe, root):
    # Before Camera, RenderFromWorld is still identity in v4. Moving
    # LookAt across the declaration must change only the grid transform.
    grid = ('MakeNamedMedium "fog" "string type" "uniformgrid" '
            '"rgb sigma_s" [0.10 0.15 0.2] "rgb sigma_a" [0.15 0.10 0.05] '
            '"integer nx" 2 "integer ny" 2 "integer nz" 2 '
            '"float density" [1 0.2 0.5 0.3 0.2 0.7 1 0.9] '
            '"point3 p0" [-5 -1 -6] "point3 p1" [5 5 3]\n')
    interface = 'MediumInterface "fog" "fog"\n'
    scene = SCENE.format(sampler='"sobol" "integer pixelsamples" 64',
                         integrator='volpath', options='', material='Material "diffuse"')
    scene = scene.replace('Camera ', interface + 'Camera ').replace('WorldBegin\n', 'WorldBegin\n' + interface)
    for where, reference in [('LookAt', 0.36192), ('MediumInterface', 0.26721)]:
        source = scene.replace(where, grid + where, 1)
        (root / 'scene.pbrt').write_text(source, encoding='ascii')
        raw = render(exe, root, 1, width=24, height=16, seed=0)
        value = sum(struct.unpack('<1152f', raw)) / 1152
        assert abs(value - reference) < .015, ('grid before ' + where, value, reference)


def check_mlt_bootstrap(exe, root):
    # At depth zero the camera can see the sky, but cannot hit a point light.
    header = """Film "rgb" "integer xresolution" 4 "integer yresolution" 4
Camera "perspective" "float fov" 45
Sampler "independent" "integer pixelsamples" 4
Integrator "mlt" "integer maxdepth" 0 "integer chains" 2
    "integer bootstrapsamples" 32 "integer mutationsperpixel" 4
WorldBegin
"""
    src = root / 'scene.pbrt'
    dst = root / 'mlt-bootstrap.pfm'
    for name, light in (('empty', ''), ('point', 'LightSource "point" "point3 from" [0 0 -1]\n')):
        src.write_text(header + light, encoding='ascii')
        dst.unlink(missing_ok=True)
        for prior in (None, b'previous image'):
            if prior is not None:
                dst.write_bytes(prior)
            result = subprocess.run([*command(exe), '--nthreads', '1', '--outfile', dst, src],
                                    cwd=root, capture_output=True, timeout=30)
            assert result.returncode > 0, (name, result.returncode, result.stderr)
            assert b'No light carrying paths found during bootstrap sampling' in result.stderr, (
                name, result.stderr)
            if prior is None:
                assert not dst.exists(), (name, 'created output after failed bootstrap')
            else:
                assert dst.read_bytes() == prior, (name, 'replaced output after failed bootstrap')
    src.write_text(header + 'LightSource "infinite"\n', encoding='ascii')
    render(exe, root, 1, width=4, height=4)


def check_deep_paths(exe, root, fp64=False):
    # Only the camera strategy survives 66 index-matched delta interfaces.
    # It needs 68 vertices including the camera and the escaped endpoint.
    def layers(count, r):
        return ''.join(f'Shape "trianglemesh" "point3 P" [-{r} -{r} {z}  {r} -{r} {z}  '
                       f'{r} {r} {z}  -{r} {r} {z}] "integer indices" [0 1 2 0 2 3]\n'
                       for z in range(1, count + 1))

    def mean(name, depth, *, empty=0):
        mlt = ('"integer chains" 8 "integer bootstrapsamples" 32 "integer mutationsperpixel" 64'
               if name == 'mlt' else '')
        material = '"interface"' if empty else '"dielectric" "float eta" 1'
        scene = f'''Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "bool savefp16" false
PixelFilter "box"
Sampler "independent" "integer pixelsamples" 2
Camera "perspective" "float fov" 10
Integrator "{name}" "integer maxdepth" {depth} {mlt}
WorldBegin
LightSource "infinite"
Material {material}
{layers(empty, 100) if empty else layers(66, 50)}'''
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        raw = render(exe, root, 1, width=4, height=4, seed=1, allow_black=True)
        return sum(struct.unpack('<48f', raw)) / 48

    # v4 CPU, one fixed stream (not a statistical estimate of the mean).
    bdpt_ref = 0.9633848 if fp64 else 0.96338457
    mlt_ref = 2.2690299 if fp64 else 1.7837563
    assert mean('bdpt', 65) == 0
    for depth in (66, 128):
        value = mean('bdpt', depth)
        assert abs(value - bdpt_ref) < 1e-4, ('BDPT depth', depth, value, bdpt_ref)
    value = mean('mlt', 66)
    assert abs(value - mlt_ref) < 1e-4, ('MLT depth', value, mlt_ref)

    # An unrepresentable table is an error, not permission to silently
    # render with fewer bootstrap trials. Neither port may allocate it.
    src = root / 'scene.pbrt'
    src.write_text(src.read_text().replace('"integer bootstrapsamples" 32',
                                           '"integer bootstrapsamples" 50000000'), encoding='ascii')
    dst = root / 'overflow.pfm'
    result = subprocess.run([exe, '--nthreads', '1', '--outfile', dst, src], cwd=root,
                            capture_output=True, timeout=10)
    assert result.returncode > 0 and b'MLT table' in result.stderr and not dst.exists()

    # Null interfaces are not scattering vertices. The control must
    # produce the same RGB even beyond the old 64- and 1024-step limits.
    for kind in ('bdpt', 'path', 'volpath'):
        first = mean(kind, 3, empty=1)
        deep = mean(kind, 3, empty=1027)
        assert first > 0 and deep == first, ('empty interfaces', kind, first, deep)


def check_interface_connections(exe, root):
    # A null surface on the connection to the lens blocks LightPath's
    # visibility query. BDPT and MLT evaluate transmittance across it.
    scene = '''LookAt 0 0 3 0 0 0 0 1 0
Camera "perspective" "float fov" 45
Sampler "independent" "integer pixelsamples" 64
Integrator "{name}" "integer maxdepth" 4 {options}
Film "rgb" "bool savefp16" false "integer xresolution" 8 "integer yresolution" 8
WorldBegin
LightSource "point" "point3 from" [0 0 1.8] "rgb I" [6 6 6]
{boundary}
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
    "point3 P" [-4 -4 -0.5 4 -4 -0.5 4 4 -0.5 -4 4 -0.5]
'''
    interface = '''AttributeBegin
Material "interface"
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
    "point3 P" [-3 -3 0.8 3 -3 0.8 3 3 0.8 -3 3 0.8]
AttributeEnd'''
    for name in ('lightpath', 'bdpt', 'mlt'):
        options = ('"integer bootstrapsamples" 1024 "integer chains" 16 '
                   '"integer mutationsperpixel" 64') if name == 'mlt' else ''
        for boundary in ('', interface):
            src = scene.format(name=name, options=options, boundary=boundary)
            (root / 'scene.pbrt').write_text(src, encoding='ascii')
            blocked = name == 'lightpath' and bool(boundary)
            pixels = render(exe, root, 1, 8, 8, allow_black=blocked)
            if blocked:
                assert not any(struct.unpack('<192f', pixels)), 'LightPath skipped an interface'


def check_subpath_filtering(exe, root):
    # At this UV scale the entire visible surface selects the 1x1 mip.
    # Point/bilinear samples from level zero can have the right mean but
    # change individual connection weights (and MLT acceptance decisions).
    scene = '''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 12
Sampler "sobol" "integer pixelsamples" 16
Integrator "{kind}" "integer maxdepth" 1 {options}
Camera "perspective" "float fov" 50
WorldBegin
LightSource "infinite" "rgb L" [1 1 1]
Texture "board" "spectrum" "imagemap" "string filename" "board.pfm"
Material "diffuse" "texture reflectance" "board"
Shape "trianglemesh" "point3 P" [-2 -2 2  -2 2 2  2 2 2  2 -2 2]
    "point2 uv" [0 0  0 256  256 256  256 0] "integer indices" [0 1 2  0 2 3]
'''
    for kind in ('bdpt', 'mlt', 'simplepath'):
        options = ('"integer bootstrapsamples" 128 "integer chains" 8 "integer mutationsperpixel" 64'
                   if kind == 'mlt' else '')
        source = scene.format(kind=kind, options=options)
        (root / 'scene.pbrt').write_text(source, encoding='ascii')
        images = []
        for pattern in (False, True):
            pixels = bytearray(b'PF\n64 64\n-1.0\n')
            for y in range(64):
                for x in range(64):
                    gray = (x + y) % 2 if pattern else .5
                    pixels.extend(struct.pack('<3f', gray, gray, gray))
            (root / 'board.pfm').write_bytes(pixels)
            images.append(render(exe, root, 1, width=16, height=12))
        assert images[0] == images[1], (kind, 'unfiltered subpath texture')


def check_camera_dimensions(exe, root):
    # Only the primary hit contributes at depth zero. The same sampler must
    # pick the same lens point, even when wavelength jitter is disabled.
    scene = '''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
Sampler "sobol" "integer pixelsamples" 8
Integrator "{kind}" "integer maxdepth" 0
Camera "perspective" "float fov" 50 "float lensradius" .35 "float focaldistance" 4
WorldBegin
AttributeBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "trianglemesh" "point3 P" [-.5 -.45 1.5  -.2 .6 1.5  .7 -.4 1.5] "integer indices" [0 1 2]
AttributeEnd
'''
    for option in ('', 'disablewavelengthjitter', 'disablepixeljitter'):
        prefix = f'Option "{option}" true\n' if option else ''
        samples = []
        for kind in ('path', 'bdpt'):
            (root / 'scene.pbrt').write_text(prefix + scene.format(kind=kind), encoding='ascii')
            samples.append(struct.unpack('<1152f', render(exe, root, 1, width=24, height=16)))
        # Separate RGB accumulation and transform code can differ by a few ulps.
        delta = max(abs(a - b) for a, b in zip(*samples))
        assert delta < 2e-6, (option, 'camera dimensions', delta)


def check_blackbody_lights(exe, root):
    # Reference v4 means at 2500 K. A warm diffuse reflector exposes the
    # difference between the emitter spectrum and an RGB metamer with the
    # same photometric brightness. The negative output blue is intentional.
    area = ('AttributeBegin\nAreaLightSource "diffuse" "blackbody L" 2500 "float scale" 100\n'
            'Shape "trianglemesh" "point3 P" [-2 -1 -1 -2 1 -1 2 1 -1 2 -1 -1] '
            '"integer indices" [0 2 1 0 3 2]\nAttributeEnd')
    point = '"blackbody I" 2500 "float scale" 100 "point3 from" [0 0 0]'
    fixed = '"blackbody L" 2500 "float scale" 100'
    cases = [
        ('path', area, (9.89165817, 0.93716038, -0.12805905)),
        ('bdpt', area, (9.90524411, 0.93735865, -0.12827576)),
        ('path', f'LightSource "point" {point}', (3.37850780, 0.32003924, -0.04374252)),
        ('path', f'LightSource "spot" {point} "point3 to" [0 0 1] "float coneangle" 60',
         (3.37850780, 0.32003924, -0.04374252)),
        ('path', f'LightSource "distant" {fixed} "point3 from" [0 0 0] "point3 to" [0 0 1]',
         (15.94309304, 1.51031721, -0.20643004)),
        ('path', f'LightSource "infinite" {fixed}', (50.08670596, 4.74480156, -0.64851914)),
    ]
    for integrator, light, expected in cases:
        scene = f'''Film "rgb" "bool savefp16" false "integer xresolution" 16 "integer yresolution" 12
Sampler "halton" "integer pixelsamples" 64
Integrator "{integrator}" "integer maxdepth" 1
Camera "perspective" "float fov" 40
WorldBegin
{light}
Material "diffuse" "rgb reflectance" [.26 .073 .022]
Shape "trianglemesh" "point3 P" [-2 -2 2  -2 2 2  2 2 2  2 -2 2] "integer indices" [0 1 2  0 2 3]
'''
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        rgb = struct.unpack('<576f', render(exe, root, 1, width=16, height=12))
        means = tuple(sum(rgb[i::3]) / 192 for i in range(3))
        for value, ref in zip(means, expected):
            assert abs(value - ref) < 5e-4 * abs(ref), (integrator, light, means, expected)


def check(exe, root, fp64=False):
    check_alpha_emitters(exe, root)
    check_simplevolpath(exe, root)
    check_blackbody_lights(exe, root)
    check_camera_dimensions(exe, root)
    check_subpath_filtering(exe, root)
    check_interface_connections(exe, root)
    check_texture_coordinates(exe, root, fp64=fp64)
    check_cloud_options(exe, root)
    check_medium_space(exe, root)
    check_mlt_bootstrap(exe, root)
    check_deep_paths(exe, root, fp64=fp64)

    def image(integrator='path', material='Material "diffuse"', *, options='',
              sampler='"sobol" "integer pixelsamples" 8', seed=0, prefix=''):
        scene = SCENE.format(integrator=integrator, options=options, sampler=sampler,
                             material=material)
        (root / 'scene.pbrt').write_text(prefix + scene, encoding='ascii')
        return render(exe, root, 1, seed=seed)

    assert image(sampler='"independent"') == image(sampler='"independent" "integer pixelsamples" 4')
    grid = '"stratified" "integer xsamples" 2 "integer ysamples" 4'
    assert image(sampler=grid) != image(sampler=grid + ' "bool jitter" false')
    assert image(sampler=grid) != image(sampler='"stratified" "integer xsamples" 4 "integer ysamples" 2')
    for name in ('halton', 'sobol', 'zsobol', 'paddedsobol'):
        sampler = f'"{name}" "integer pixelsamples" 8'
        default = 'permutedigits' if name == 'halton' else 'fastowen'
        assert image(sampler=sampler) == image(sampler=sampler + f' "string randomization" "{default}"')
        assert image(sampler=sampler) != image(sampler=sampler + ' "string randomization" "none"')

    for integrator in ('path', 'volpath', 'bdpt'):
        base = image(integrator)
        for option in ('disablepixeljitter', 'disablewavelengthjitter'):
            prefix = f'Option "{option}" true\n'
            assert image(integrator, prefix=prefix) != base, (integrator, option)
            assert image(integrator, prefix=prefix + f'Option "{option}" false\n') == base

    for integrator in ('bdpt', 'mlt'):
        settings = ('"integer chains" 8 "integer mutationsperpixel" 48 "integer bootstrapsamples" 512 '
                    if integrator == 'mlt' else '')
        metal = 'Material "conductor" "float roughness" 0.004'
        base = image(integrator, metal, options=settings)
        assert base == image(integrator, metal, options=settings + '"bool regularize" false')
        assert base != image(integrator, metal, options=settings + '"bool regularize" true')

    for integrator in ('path', 'volpath'):
        # One infinite light and two emissive triangles: Uniform selects
        # each of the three lights with probability 1/3. The BVH splits
        # first between infinite and bounded lights. A mesh treated as a
        # single emitter would collapse both choices to the same 1/2 split.
        bvh = image(integrator, options='"string lightsampler" "bvh"')
        uniform = image(integrator, options='"string lightsampler" "uniform"')
        assert bvh != uniform, integrator + ' grouped the two triangle lights'

        # Multiple bounded lights are needed to distinguish the two choices.
        lights = ('LightSource "point" "point3 from" [0 3 0] "rgb I" [1 2 1]\n'
                  'LightSource "point" "point3 from" [1 3 -2] "rgb I" [5 4 3]\n'
                  'Material "diffuse"')
        bvh = image(integrator, lights, options='"string lightsampler" "bvh"')
        ex = image(integrator, lights, options='"string lightsampler" "exhaustive"')
        assert bvh != ex, integrator + ' ignored exhaustive light sampling'

    # A zero point light must have no support in Power, even if every
    # nonzero source is dimmer than the old per-light weight floor.
    dim = 'LightSource "point" "point3 from" [1 3 -2] "rgb I" [1e-6 1e-6 1e-6]\n'
    black = 'LightSource "point" "point3 from" [-1 3 1] "rgb I" [0 0 0]\n'
    def power(lights, seed, *, allow_black=False):
        template = SCENE[:SCENE.index('LightSource')] + lights + SCENE[SCENE.index('Material'):]
        scene = template.format(integrator='path', options='"string lightsampler" "power"',
                                sampler='"sobol" "integer pixelsamples" 16', material='Material "diffuse"')
        (root / 'scene.pbrt').write_text(scene, encoding='ascii')
        return render(exe, root, 1, seed=seed, allow_black=allow_black)

    for seed in range(1, 5):
        a = power(dim, seed)
        assert any(a) and a == power(black + dim, seed), ('Power PMF', seed)
    assert not any(power(black + black, 1, allow_black=True))

    # Fix the camera sequence: only the layered BxDF consumes the global seed.
    fixed = '"sobol" "integer pixelsamples" 8 "integer seed" 11'
    assert image(sampler=fixed) == image(sampler=fixed, seed=7)
    for coating in ('"coateddiffuse" "float roughness" 0.16',
                    '"coatedconductor" "float interface.roughness" 0.16 "float conductor.roughness" 0.24'):
        def coat(controls, integrator='path', seed=0, textures=''):
            material = (textures + f'Material {coating} "rgb albedo" [0.82 0.8 0.7] ' + controls)
            return image(integrator, material, sampler=fixed, seed=seed)

        thick = '"float thickness" 0.6'
        base = coat(thick)
        assert base != coat(thick, seed=7), 'global seed'
        assert base == coat(thick + ' "integer nsamples" 1 "integer maxdepth" 10 "float g" 0')
        for setting in ('"float g" 0.8', '"integer nsamples" 4', '"integer maxdepth" 1', '"integer maxdepth" 0'):
            assert base != coat(thick + ' ' + setting), setting
        for integrator in ('path', 'volpath', 'bdpt'):
            textures = ('Texture "v" "float" "constant" "float value" 0.6\n'
                        'Texture "h" "float" "constant" "float value" 0.8\n')
            literal = coat(thick + ' "float g" 0.8', integrator)
            assert literal == coat('"texture thickness" "v" "texture g" "h"', integrator,
                                   textures=textures), (integrator, coating)

    # Appending identity nodes cannot change a valid acyclic material/texture.
    def nested(depth):
        definitions = ['Texture "t0" "spectrum" "constant" "rgb value" [0.42 0.42 0.42]']
        for i in range(1, depth + 1):
            definitions.append(f'Texture "t{i}" "spectrum" "scale" "texture tex" "t{i-1}" "float scale" 1')
        texture = '\n'.join(definitions + [f'Material "diffuse" "texture reflectance" "t{depth}"'])
        materials = ['MakeNamedMaterial "m0" "string type" "diffuse" "rgb reflectance" [0.42 0.42 0.42]',
                     'MakeNamedMaterial "other" "string type" "diffuse" "rgb reflectance" [0.02 0.02 0.02]']
        for i in range(1, depth + 1):
            materials.append(f'MakeNamedMaterial "m{i}" "string type" "mix" '
                             f'"string materials" ["m{i-1}" "other"] "float amount" 0')
        material = '\n'.join(materials + [f'NamedMaterial "m{depth}"'])
        return image(material=material), image(material=texture)

    shallow, texture = nested(1)
    deep, nested_texture = nested(64)
    assert shallow == deep, 'nested mix material'
    assert texture == nested_texture, 'nested spectrum texture'

    # v4's Path uses the dielectric BSDF but never samples the BSSRDF.
    for integrator in ('path', 'volpath'):
        a, b = [image(integrator, f'Material "subsurface" "string name" "Skin1" "float scale" {s}')
                for s in (1, 15)]
        assert (a == b) == (integrator == 'path'), integrator


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--fp64', action='store_true', help='Use v4 FP64 (PBRT_FLOAT_AS_DOUBLE) reference baselines')
    ap.add_argument('renderers', nargs='+', metavar='RENDERER')
    args = ap.parse_args()
    mode = 'FP64' if args.fp64 else 'FP32'
    for renderer in args.renderers:
        with tempfile.TemporaryDirectory() as directory:
            check(Path(renderer).resolve(), Path(directory), fp64=args.fp64)
        print(f'{renderer}: transport contrasts ({mode}) OK')
