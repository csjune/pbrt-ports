"""Self-tests for the live comparison runner, including negative controls."""

from collections import Counter
from pathlib import Path
import select as io_select
import socket
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from check_cli_flags import run_tev_preview
from check_film_cli import check_output_failures
from check_mesh_cli import (check_deep_traversal, check_disk_emission, check_displacement_normals,
                            check_emitter_hits, check_filtered_faces, check_mesh_indices,
                            check_mlt_emitter_hits, check_patch_images, check_ply_inputs)
from check_render_parity import (check_feature_response, check_mask, compare, difference,
                                 material_choices, preview_pixels, seed_groups, select)
from check_sppm import decode_pfm, render
from render_cases import Case, additional_cases, baseline_cases, cases, transport_cases, write_maps


def pixel(value):
    return struct.pack('<fff', value, value, value)


class CaseTests(unittest.TestCase):
    def test_inventory(self):
        for fp64 in (False, True):
            bank = list(cases(fp64))
            keys = {c.name for c in bank}
            self.assertEqual(len(keys), len(bank))
            self.assertEqual(len({(c.text, c.files, c.flags, c.seeds) for c in bank}), len(bank))
            self.assertEqual(Counter(c.name.split('/')[0] for c in bank), {
                'media': 114, 'nanovdb': 2, 'cloud': 15, 'integrator': 46, 'photon-grid': 12, 'preview': 7,
                'measured': 25, 'mlt-chain': 2, 'lanczos': 4, 'light': 42, 'image-light': 72,
                'texture': 147, 'filtering': 7, 'spectrum': 22, 'invert': 8, 'conductor': 8, 'terminal': 4,
                'outer-scale': 10,
                'sampler': 36, 'seed': 36, 'sensor': 8,
                'motion': 54, 'subsurface': 6, 'boundary-time': 2, 'pattern': 83, 'texel': 60, 'decode': 24, 'camera': 37, 'filter': 15,
                'scalar': 154, 'color': 12, 'alpha': 113, 'surface': 24, 'geometry': 21, 'mix': 33,
                'observatory': 5, 'ptex': 12, 'image': 6,
                'patch-map': 12, 'wavelength-walk': 5,
                'edge': 12, 'slab': 72, 'instance': 36, 'instance-depth': 2, 'curve': 108, 'displacement': 5,
                'tie': 133, 'assembly': 6, 'shadow': 56, 'oblique': 114, 'emitter': 12})
            for c in bank:
                self.assertTrue(c.seeds and all(c.size), c.name)
                self.assertEqual(c.text.count('WorldBegin'), 1, c.name)
                self.assertNotIn('{integrator}', c.text, c.name)
                if c.mask:
                    self.assertEqual(len(c.mask), c.size[0] * c.size[1], c.name)
                if c.control_seed is not None:
                    self.assertTrue(c.name.startswith('seed/'))
                    self.assertTrue(c.seed_key)
                    self.assertNotEqual(c.control_seed, c.seeds[0])
                    self.assertEqual(c.text.split('Film ', 1)[-1], c.control.split('Film ', 1)[-1])
                elif c.name.startswith('instance-depth/'):
                    self.assertEqual(c.mask, '10101')
                    self.assertEqual(c.text.count('ObjectInstance "screen"'), 1)
                    self.assertIn(f'0 -{1 << (52 if fp64 else 23)}\n', c.text)
                    self.assertEqual('ActiveTransform' in c.text, c.name.endswith('/moving'))
                    self.assertIn('--disable-pixel-jitter', c.flags)
                elif c.name.startswith('spectrum/'):
                    table = dict(c.files)['samples.spd'].decode('ascii').split()
                    self.assertEqual(len(table), 26)
                    self.assertEqual([table[0], table[-2]], ['450', '650'])
                    self.assertIn('465.5', table)
                    if c.name.startswith('spectrum/metal-'):
                        self.assertIn('"spectrum eta"', c.text)
                        self.assertIn('"spectrum k"', c.text)
                    if c.name.endswith('/bounds'):
                        file_scene, inline = c.text, c.control
                        other = ['360', table[1], *table, '830', table[-1]]
                    else:
                        file_scene, inline = c.control, c.text
                        other = table[:12]
                    self.assertEqual(file_scene.count('"samples.spd"'), 1)
                    self.assertEqual(file_scene.replace('"samples.spd"', '[' + ' '.join(table) + ']'), inline)
                    self.assertEqual(file_scene.replace('"samples.spd"', '[' + ' '.join(other) + ']'), c.contrast)
                elif c.name.startswith('preview/sppm/'):
                    self.assertTrue(c.replay)
                    self.assertIn('Integrator "sppm"', c.text)
                    self.assertEqual('"float cropwindow"' in c.text, c.size != (24, 16))
                elif c.name.startswith('photon-grid/'):
                    self.assertTrue(c.replay)
                    self.assertEqual(c.seeds, (0, 7))
                    if c.name.split('/')[-1] in ('sky', 'glossy'):
                        self.assertFalse(c.control)
                    elif c.name.startswith('photon-grid/upper-'):
                        self.assertEqual(c.size, (1, 1))
                        self.assertIn('--disable-pixel-jitter', c.flags)
                        self.assertIn('"integer maxdepth" 2 "float radius" 1\n', c.text)
                        if c.name.endswith('outside'):
                            self.assertEqual(c.control, c.text.replace('maxdepth" 2', 'maxdepth" 1'))
                            self.assertFalse(c.contrast)
                        else:
                            self.assertEqual(c.control, c.text.replace('radius" 1\n', 'radius" 2\n'))
                            self.assertEqual(c.contrast, c.text.replace('radius" 1\n', 'radius" 0.9999\n'))
                    else:
                        self.assertIn('"integer maxdepth" 1 "float radius" 1', c.control)
                        self.assertIn('"integer maxdepth" 6', c.text)
                        if c.name.endswith('/outside'):
                            self.assertEqual(c.size, (1, 1))
                            self.assertIn('--disable-pixel-jitter', c.flags)
                        self.assertEqual(c.text.split('WorldBegin')[1], c.control.split('WorldBegin')[1])
                elif c.name.startswith(('subsurface/', 'boundary-time/')):
                    self.assertTrue(c.replay and c.control and c.contrast)
                    self.assertEqual(c.seeds, (1, 7))
                    self.assertEqual(c.flags, ('--wavefront',) if c.name.endswith('/wavefront') else ())
                    self.assertIn('TransformTimes 0 0.25', c.text)
                    self.assertIn('"float shutteropen" 0.5 "float shutterclose" 1', c.text)
                    if c.name.startswith('boundary-time/'):
                        self.assertIn('Material "interface"', c.text)
                        self.assertIn('MediumInterface "fog" ""', c.text)
                    else:
                        self.assertIn('Material "subsurface"', c.text)
                    self.assertIn('Integrator "volpath"', c.text)
                    self.assertEqual(c.text.count('ActiveTransform StartTime'), 1)
                    if c.name.startswith(('subsurface/probe/', 'boundary-time/')):
                        self.assertEqual(c.control, c.text.replace('TransformTimes 0 0.25', 'TransformTimes -0.25 0'))
                        self.assertEqual(c.contrast, c.text.replace('TransformTimes 0 0.25', 'TransformTimes 1 1.25'))
                    else:
                        self.assertNotIn('ActiveTransform', c.control)
                        self.assertIn('Translate 80 0 0', c.control)
                        if c.name.startswith('subsurface/shadow/'):
                            self.assertEqual(c.contrast, c.control.replace('Translate 80 0 0', 'Translate 20 0 0'))
                        else:
                            self.assertIn('"float eta" 1', c.control)
                            self.assertEqual(c.contrast, c.control.replace('"integer maxdepth" 2', '"integer maxdepth" 1'))
                elif c.name.startswith('cloud/'):
                    kind, mode = c.name.split('/')[1:]
                    self.assertEqual('--wavefront' in c.flags, mode == 'wavefront')
                    self.assertEqual(c.replay, mode != 'mlt')
                    self.assertEqual('"spectrum sigma_a"' in c.text, kind == 'spectral')
                    self.assertEqual('"float wispiness" 0 ' in c.text, kind == 'smooth')
                    self.assertEqual(c.control.replace('"point3 p0" [0 0 0] "point3 p1" [1 1 1]',
                                                       '"point3 p0" [1 0 1] "point3 p1" [0 1 0]'),
                                     c.text)
                    self.assertEqual(c.text.replace('MediumInterface "fog" "fog"',
                                                    'MediumInterface "" ""'), c.contrast)
                elif c.name.startswith('nanovdb/'):
                    self.assertTrue(c.replay)
                    self.assertEqual('--wavefront' in c.flags, c.name.endswith('/wavefront'))
                    self.assertIn('--disable-pixel-jitter', c.flags)
                    offset = 100000004 if fp64 else 4
                    grids = dict(c.files)
                    origin, shifted = grids['origin.nvdb'], grids['offset.nvdb']
                    self.assertEqual(struct.unpack_from('<f', shifted, 200 + 368),
                                     (100000000 if fp64 else 4,))
                    self.assertEqual(struct.unpack_from('<d', origin, 200 + 528), (0,))
                    self.assertEqual(struct.unpack_from('<d', shifted, 200 + 528), (offset,))
                    self.assertEqual(origin[200 + 672:], shifted[200 + 672:])
                    local = c.text.replace(f'Translate -{offset}', 'Translate 0')
                    self.assertEqual(c.control, local.replace('offset.nvdb', 'origin.nvdb'))
                    self.assertEqual(c.contrast, c.text.replace('MediumInterface "fog" "fog"',
                                                               'MediumInterface "" ""'))
                elif c.name.startswith('decode/'):
                    self.assertTrue(c.contrast and c.control)
                    self.assertIn('"float value" 0.375', c.control)
                    self.assertEqual(c.size, (96, 64))
                    self.assertEqual(set(dict(c.files)), {'dark.png'})
                elif c.name.startswith('alpha/'):
                    self.assertTrue(c.control and c.contrast)
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    images = dict(c.files)
                    self.assertEqual(len(images), 3)
                    for file in ('expected.png', 'contrast.png'):
                        self.assertEqual(struct.unpack_from('>II', images[file], 16), (13, 7))
                    self.assertNotEqual(images['expected.png'], images['contrast.png'])
                    self.assertEqual('--disable-image-textures' in c.flags, c.name.endswith('/disabled'))
                elif c.name.startswith(('scalar/', 'color/')):
                    self.assertTrue(c.control and c.contrast)
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    images = dict(c.files)
                    self.assertNotEqual(images['expected.png'], images['contrast.png'])
                    if 'quantization' not in c.name:
                        self.assertIn('source.png', images)
                    for raw in images.values():
                        self.assertEqual(struct.unpack_from('>II', raw, 16), (8, 8))
                elif c.name.startswith('texture/gamma-cache/'):
                    self.assertTrue(c.replay)
                    self.assertIn('Texture "other"', c.text)
                    self.assertNotIn('Texture "other"', c.control)
                    self.assertEqual(c.text.split('Texture "map"')[1], c.control.split('Texture "map"')[1])
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                elif c.name.startswith('displacement/') and c.control:
                    self.assertEqual(c.mask, '101')
                    self.assertEqual(c.size, (3, 1))
                    self.assertEqual(set(dict(c.files)), {'patch.ply'})
                    power = 560 if fp64 else 80
                    scale = 2.0 ** (-power if c.name.endswith('underflow') else power)
                    self.assertIn(f'Scale {scale} {scale} 1', c.text)
                    self.assertIn(f'"float edgelength" {scale}', c.text)
                    self.assertEqual(c.contrast, c.control.replace('"float edgelength" 1', '"float edgelength" 2'))
                elif c.name == 'integrator/ao/dispersion':
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    self.assertIn('"spectrum eta" [400 1.6 700 1.4]', c.control)
                    self.assertNotIn('"spectrum eta"', c.contrast)
                elif c.name.startswith('terminal/'):
                    self.assertIn('"integer maxdepth" 0', c.text)
                    self.assertIn('AreaLightSource "diffuse"', c.text)
                    self.assertEqual(c.control, c.text.replace('glass-BK7', 'glass-F11'))
                    self.assertIn('"float eta" 1.5', c.contrast)
                    self.assertNotIn('"spectrum eta"', c.contrast)
                elif c.name.startswith(('conductor/', 'invert/')):
                    self.assertTrue(c.replay)
                    self.assertEqual('--wavefront' in c.flags, c.name.endswith('/wavefront'))
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    self.assertIn('"constant"', c.control)
                    if c.name.startswith('conductor/'):
                        self.assertIn('"rgb reflectance"', c.text)
                        self.assertIn('"texture reflectance" "r"', c.control)
                    else:
                        self.assertEqual(set(dict(c.files)), {'input.png'})
                        self.assertIn('"bool invert" true', c.text)
                        self.assertEqual(c.text.replace('"bool invert" true', '"bool invert" false'),
                                         c.contrast)
                elif c.name.startswith('outer-scale/'):
                    self.assertTrue(c.replay)
                    self.assertEqual('--wavefront' in c.flags, c.name.endswith('/wavefront'))
                    self.assertEqual(set(dict(c.files)), {'input.png'})
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    kind = c.name.split('/')[1]
                    factor = '0' if kind == 'zero' else '0.5'
                    param = 'tex' if kind == 'swapped' else 'scale'
                    self.assertEqual('"bool invert" true' in c.text, kind != 'color')
                    self.assertIn(f'"float tex1" {factor} "float tex2" {factor}', c.control)
                    self.assertIn('"texture scale" "gain"', c.control)
                    head, args = c.text.split('Texture "r"', 1)
                    changed = args.replace(f'"float {param}" {factor}', f'"float {param}" 1')
                    self.assertEqual(head + 'Texture "r"' + changed, c.contrast)
                elif c.name.startswith('filtering/'):
                    mode = c.name.split('/')[1]
                    self.assertEqual(c.replay, mode != 'mlt')
                    flags = ('--disable-texture-filtering',)
                    self.assertEqual(c.flags, flags + (('--wavefront',) if mode == 'wavefront' else ()))
                    active = 'path' if mode == 'wavefront' else mode
                    self.assertIn(f'Integrator "{active}"', c.text)
                    self.assertEqual(c.control, 'Option "disabletexturefiltering" true\n' + c.text)
                    self.assertEqual(c.contrast, 'Option "disabletexturefiltering" false\n' + c.text)
                    self.assertEqual(c.text.count('"checkerboard"'), 2)
                    self.assertIn('"texture tex1" "volume"', c.text)
                    self.assertIn('"texture reflectance" "surface"', c.text)
                    self.assertEqual(c.text.count('Shape "disk"'), 2)
                elif c.name.startswith('mix/filtered/'):
                    self.assertEqual(set(dict(c.files)), {'mask.png', 'solid.png'})
                    mode = c.name.split('/')[-1]
                    self.assertEqual('--wavefront' in c.flags, 'wavefront' in mode)
                    self.assertEqual('MediumInterface "fog" "fog"' in c.text, mode.endswith('-medium'))
                    self.assertEqual('["third" "filtered"]' in c.text, mode.startswith('nested-'))
                    self.assertEqual('Camera "orthographic"' in c.text, mode.startswith('orthographic-'))
                    expected = mode
                    if 'wavefront' in mode:
                        expected = 'volpath' if mode.endswith('-medium') else 'path'
                    self.assertIn(f'Integrator "{expected}"', c.text)
                    self.assertEqual(c.text.replace('mask.png', 'solid.png'), c.control)
                    self.assertEqual(c.text.replace('4096', '1'), c.contrast)
                elif c.name.startswith(('geometry/loopsubdiv/', 'camera/realistic/', 'observatory/',
                                        'ptex/', 'image/', 'patch-map/', 'wavelength-walk/')):
                    if c.control:
                        self.assertTrue(c.contrast)
                        self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                elif c.contrast:
                    self.assertTrue(c.name.startswith('texel/'))
                    self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                    images = dict(c.files)
                    for fname, dims in (('source.png', (13, 7)), ('expected.png', (1, 1)),
                                        ('contrast.png', (1, 1))):
                        self.assertEqual(struct.unpack_from('>II', images[fname], 16), dims)
                    self.assertNotEqual(images['expected.png'], images['contrast.png'])
                elif c.name.startswith('shadow/quad/'):
                    self.assertEqual(c.mask, '101')
                    self.assertIn('Shape "bilinearmesh"', c.text)
                    self.assertNotIn('Shape "bilinearmesh"', c.control)
                    self.assertIn('"integer indices" [0 1 2 1 3 2]', c.control)
                    self.assertEqual(c.text.rsplit('Shape ', 1)[0], c.control.rsplit('Shape ', 1)[0])
                    self.assertEqual('--wavefront' in c.flags, '/wavefront/' in c.name)
                elif c.name.startswith('sensor/'):
                    _, sensor, space, temperature = c.name.split('/')
                    self.assertTrue(c.replay)
                    self.assertEqual(c.size, (8, 6))
                    self.assertIn(f'ColorSpace "{space}"', c.text)
                    self.assertIn(f'"string sensor" "{sensor}"', c.text)
                    if temperature == 'default':
                        self.assertEqual(sensor, 'nikon_d850')
                        self.assertNotIn('whitebalance', c.text)
                        self.assertEqual(c.text, c.control.replace(' "float whitebalance" 6500', ''))
                    else:
                        self.assertIn(f'"float whitebalance" {temperature}', c.text)
                elif c.control and c.name.startswith('assembly/'):
                    self.assertTrue(c.replay)
                    self.assertNotIn('Import "', c.control)
                    self.assertNotEqual(c.text, c.control)
                    if c.files:
                        self.assertEqual(len(dict(c.files)), len(c.files))
                        self.assertIn('nested.pbrt', dict(c.files))
                elif c.control and c.name.startswith(('instance/', 'curve/', 'oblique/', 'emitter/')):
                    self.assertIn('Accelerator "bvh"', c.control)
                    self.assertNotEqual(c.text, c.control)
                elif c.control:
                    self.assertEqual(c.text.replace('"kdtree"', '"bvh"'), c.control)
                if c.name.startswith('image-light/'):
                    self.assertEqual(c.text.count('LightSource "'), 1)
                    self.assertIn('"float ' + c.name.split('/')[2] + '" 23', c.text)
                if c.name.startswith('tie/'):
                    self.assertTrue(c.replay)
                    self.assertEqual(c.size, (1, 1))
                    self.assertIn('[1 0 0]', c.text)
                    self.assertIn('[0 1 0]', c.text)
                if c.probabilities:
                    self.assertEqual(sum(c.probabilities), 1)
                    self.assertTrue(c.replay)

    def test_patch_maps_and_wavelength_walks(self):
        for fp64 in (False, True):
            examples = {case.name: case for case in transport_cases(fp64)}
            self.assertEqual(len(examples), 17)
            for name, c in examples.items():
                self.assertEqual(len({c.text, c.control, c.contrast}), 3)
                family, setting, mode = name.split('/')
                if family == 'patch-map':
                    self.assertIn('LightSource "point"', c.text)
                    self.assertEqual('--wavefront' in c.flags, mode == 'wavefront')
                    self.assertEqual('"odd.png"' in c.text, setting != 'sampling')
                    self.assertEqual('"string emissionfilename"' in c.text, setting != 'radiance')
                    self.assertEqual(c.text.split('Shape "bilinearmesh"')[0],
                                     c.contrast.split('Shape "bilinearmesh"')[0])
                    if setting == 'radiance':
                        self.assertEqual(c.text, c.control.replace(' "string emissionfilename" ""', ''))
                    else:
                        self.assertEqual(c.text, c.control.replace('copy.pfm', 'map.pfm'))
                        self.assertEqual(c.text, c.contrast.replace('rgb.png', 'map.pfm'))
                else:
                    self.assertEqual(family, 'wavelength-walk')
                    self.assertIn(f'Integrator "{setting}"', c.text)
                    self.assertEqual('"integer maxdepth" 1' in c.text, mode == 'light')
                    self.assertEqual(c.control, c.text.replace('glass-BK7', 'glass-F11'))
                    self.assertEqual(c.contrast, c.text.replace('"spectrum eta" "glass-BK7"', '"float eta" 1.5'))

    def test_coverage_workloads(self):
        for fp64 in (False, True):
            baseline = list(baseline_cases(fp64))
            self.assertEqual((len(baseline), sum(len(c.seeds) for c in baseline)), (1816, 2344))
            extra = {case.name: case for case in additional_cases(fp64)}
            self.assertEqual(len(extra), 28)
            self.assertEqual(sum(len(c.seeds) for c in extra.values()), 28)
            for name, case in extra.items():
                if name.startswith(('ptex/', 'image/')) and not name.endswith('/wavefront'):
                    wave = extra[name + '/wavefront']
                    self.assertEqual((wave.text, wave.files), (case.text, case.files))
                    self.assertEqual(wave.flags, (*case.flags, '--wavefront'))
                    self.assertNotEqual(wave.control, wave.contrast)
                if name.startswith('preview/'):
                    self.assertTrue(case.replay)
                    self.assertIn('--wavefront', case.flags)
            self.assertEqual(extra['camera/realistic/pupil'].mask.count('1'), 17 if fp64 else 16)
            self.assertEqual(extra['geometry/loopsubdiv/limit'].mask.count('1'), 216)
            preview = extra['preview/observatory/wavefront']
            self.assertTrue(preview.replay)
            self.assertIn('--wavefront', preview.flags)
            for name in ('chart', 'mist', 'orthographic', 'realistic', 'panorama'):
                case = extra['observatory/' + name]
                self.assertIn('Include "world.pbrt"', case.text)
                self.assertIn('"bool savefp16" false', case.text)
                files = dict(case.files)
                self.assertEqual(files['world.pbrt'], dict(preview.files)['world.pbrt'])
                for filename in ('atlas.png', 'winter.png', 'corona.png', 'luna.png', 'prism.ply'):
                    self.assertIn(f'"{filename}"', files['world.pbrt'])
                    self.assertTrue(files[filename])
                if case.control:
                    directive = ('Texture "print" "spectrum" "imagemap"' if name == 'chart' else
                                 'MakeNamedMedium "mist" "string type" "homogeneous"')
                    for value in (0, 1):
                        variant = files[f'scale{value}.pbrt']
                        scaled = f'{directive} "float scale" {value}'
                        self.assertEqual(variant.count(scaled), 1)
                        self.assertEqual(variant.replace(scaled, directive), files['world.pbrt'])

    def test_long_chain_budgets_and_signed_filters(self):
        bank = {c.name: c for c in cases() if c.name.startswith(('mlt-chain/', 'lanczos/'))}
        for case in bank.values():
            self.assertEqual(case.seeds, (0, 1, 2, 3))
            self.assertEqual(case.flags[0], '--spp')
            self.assertIn('"integer xresolution" %d "integer yresolution" %d' % case.size, case.text)
            self.assertIn('"bool savefp16" false', case.text)
        for name, size, budget in (('room', (24, 16), '512'), ('portal', (10, 10), '2048')):
            case = bank[f'mlt-chain/{name}']
            self.assertEqual(case.size, size)
            self.assertEqual(case.flags, ('--spp', budget))
            self.assertEqual(case.text.count('Integrator '), 1)
            self.assertIn('Integrator "mlt" "integer mutationsperpixel" 128', case.text)
            self.assertIn('"integer bootstrapsamples" 10000 "integer chains" 50 "integer maxdepth" 4', case.text)
        portal = bank['mlt-chain/portal']
        red_green = struct.pack('<6f', 10, .5, .5, .5, 10, .5)
        self.assertEqual(decode_pfm(dict(portal.files)['rg.pfm'], 2, 2), red_green * 2)
        self.assertIn('"point3 portal"', portal.text)
        for size in ((48, 32), (192, 128)):
            width, height = size
            low, high = (bank[f'lanczos/{width}x{height}/{spp}'] for spp in (8, 64))
            self.assertEqual(low.size, size)
            self.assertEqual(low.text, high.text)
            self.assertIn('PixelFilter "sinc" "float xradius" [3] "float yradius" [3]', low.text)
            self.assertEqual((low.flags, high.flags), (('--spp', '8'), ('--spp', '64')))

    def test_random_walk_boundary_and_deep_paths(self):
        bank = {c.name: c for c in cases() if c.name.startswith('integrator/randomwalk/')}
        boundary = bank['integrator/randomwalk/interface']
        self.assertIn('Material "interface"', boundary.text)
        self.assertIn('--disable-pixel-jitter', boundary.flags)
        self.assertEqual(boundary.mask, '101')
        deep = bank['integrator/randomwalk/shells']
        self.assertIn('Material "diffusetransmission"', deep.text)
        self.assertIn('"integer maxdepth" 34', deep.text)
        self.assertEqual(deep.text.count('Shape "sphere"'), 35)
        self.assertEqual(deep.mask, '111')
        self.assertTrue(boundary.replay and deep.replay)

    def test_ao_uses_the_film_illuminant(self):
        bank = {c.name: c for c in cases() if c.name.startswith('integrator/ao/')}
        glass = bank['integrator/ao/dispersion']
        self.assertIn('"spectrum eta"', glass.text)
        self.assertIn('"float amount" 0', glass.control)
        self.assertIn('"float eta" 1.5', glass.contrast)
        self.assertTrue(glass.replay)
        for cosine in ('true', 'false'):
            for distance in ('0.25', '8'):
                name = f'integrator/ao/{cosine}/{distance}'
                forced = bank[name + '/diffuse']
                self.assertEqual(forced.text, bank[name].text)
                self.assertEqual(forced.seeds, bank[name].seeds)
                self.assertEqual(forced.flags, ('--force-diffuse',))
                self.assertTrue(forced.replay)
                aces = bank[name + '/aces']
                self.assertEqual(aces.text, 'ColorSpace "aces2065-1"\n' + bank[name].text)
                self.assertTrue(aces.replay)
                self.assertIn(aces.seeds[0], bank[name].seeds)

    def test_photon_boundaries_and_materials(self):
        bank = [c for c in cases() if c.name.startswith('integrator/sppm/')]
        self.assertEqual(len(bank), 15)
        self.assertTrue(all(c.replay for c in bank))
        fixed = [c for c in bank if 'Sampler "sobol" "integer seed" 11' in c.text]
        self.assertEqual(len(fixed), 12)
        self.assertTrue(all(c.seeds == (7, 19) for c in fixed))
        for count in (63, 64, 65, 8191, 8192, 8197):
            self.assertTrue(any(f'"integer photonsperiteration" {count} ' in c.text for c in fixed))
        for name in ('conductor', 'dielectric', 'coateddiffuse'):
            forced = [c for c in fixed if f'Material "{name}"' in c.text]
            self.assertEqual(len(forced), 2)
            self.assertTrue(all('--force-diffuse' in c.flags for c in forced))
            dense, = (c for c in forced if '"float radius" 16' in c.text)
            self.assertEqual(dense.size, (60, 40))
            self.assertIn('"integer photonsperiteration" 259 ', dense.text)

    def test_measured_material_fixtures(self):
        bank = select(list(cases()), ['measured/*'])
        tables = {}
        for case in bank:
            self.assertIn('Material "measured"', case.text)
            (filename, data), = case.files
            self.assertIn(f'"{filename}"', case.text)
            self.assertEqual(data[:14], b'tensor_file\0\1\0')
            self.assertEqual(struct.unpack_from('<I', data, 14), (10,))
            family = case.name.split('/')[1]
            self.assertEqual(tables.setdefault(family, data), data)
        self.assertEqual(len(set(tables.values())), 5)

    def test_precision_specific_ray_inputs(self):
        a, b = list(cases()), list(cases(True))
        different = [c.name for c, d in zip(a, b, strict=True) if c.text != d.text]
        self.assertTrue(different)
        self.assertTrue(all(name.startswith(('slab/', 'instance/', 'instance-depth/', 'curve/',
                                             'shadow/', 'oblique/',
                                             'emitter/', 'photon-grid/', 'displacement/', 'nanovdb/'))
                            for name in different))
        for fp64, exponent in ((False, -130), (True, -1026)):
            case, = select(cases(fp64), ['slab/x/bvh/enter'])
            self.assertIn(str(2.0 ** exponent), case.text)

    def test_seed_contract_is_independent_of_renderer_output(self):
        groups = {
            'volpath': [0, 1, 2, 1, 1, 2, 3, 1, 2],
            'bdpt': [0, 1, 2, 1, 1, 2, 3, 1, 2],
            'wavefront': [0, 1, 2, 3, 3, 4, 5, 6, 7],
            'mlt': [0, 0, 0, 1, 1, 1, 2, 2, 2],
        }
        for mode, expected in groups.items():
            bank = select(cases(), [f'seed/{mode}/*'])
            self.assertEqual(seed_groups(c.seed_key for c in bank), expected)
            self.assertNotEqual(seed_groups([pixel(1)] * len(bank)), expected)

    def test_pattern_matching(self):
        chosen = select(cases(), ['mix/*', 'mix/amount/*'])
        self.assertEqual(len(chosen), 33)
        with self.assertRaisesRegex(ValueError, 'typo'):
            select(cases(), ['mix/*', 'typo'])
        with self.assertRaises(ValueError):
            select([], [])

    def test_map_generation_is_repeatable(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_maps(root)
            first = {p.name: p.read_bytes() for p in root.iterdir()}
            self.assertEqual(struct.unpack_from('>II', first['odd.png'], 16), (13, 7))
            self.assertEqual(struct.unpack_from('>II', first['alpha-tiles.png'], 16), (32, 128))
            self.assertEqual(struct.unpack_from('>4sIIBB', first['linear.qoi']), (b'qoif', 8, 8, 3, 1))
            self.assertEqual(first['linear.qoi'][14:18], bytes((0xfe, 17, 98, 143)))
            self.assertEqual(first['linear.qoi'][-8:], b'\0' * 7 + b'\1')
            decode_pfm(first['map.pfm'], 16, 16)
            write_maps(root)
            self.assertEqual(first, {p.name: p.read_bytes() for p in root.iterdir()})


class OutputTests(unittest.TestCase):
    @patch('check_mesh_cli.subprocess.run')
    def test_included_faces_require_location_and_preserve_old_images(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            defect = None
            checked = []

            def exercise(args, **kwargs):
                image = args[-2]
                source = (root / 'faces.pbrt').read_text()
                shape = source.split('"')[1]
                n = 3 if shape == 'trianglemesh' else 4
                faces = source.split('indices" [')[1].split(']')[0].split()
                self.assertIn('--quiet', args)
                self.assertIn('Include "faces.pbrt"', args[-1].read_text())
                if len(faces) == n + 1:
                    self.assertEqual(faces[-1], '-1')
                    image.write_bytes(b'PF\n2 2\n-1\n' + 4 * pixel(1))
                    return subprocess.CompletedProcess(args, 0, '', '')
                checked.append((shape, int(faces[-1]), image.exists()))
                error = f'faces.pbrt:2:3: {shape}: vertex index {faces[-1]} out of bounds for {n} vertices'
                if defect == 'location':
                    error = error.replace('faces.pbrt:2:', 'indices.pbrt:6:')
                if defect == 'remove' and image.exists():
                    image.unlink()
                if defect == 'save':
                    image.write_bytes(b'bad')
                return subprocess.CompletedProcess(args, -6 if defect == 'abort' else 1, '', error)

            run.side_effect = exercise
            check_mesh_indices(['renderer'], root)
            self.assertCountEqual(checked, [(kind, i, prior) for kind, n in [('trianglemesh', 3), ('bilinearmesh', 4)]
                                             for i in (-1, n) for prior in (False, True)])
            for defect in ('location', 'remove', 'save', 'abort'):
                with self.subTest(defect=defect), self.assertRaises(AssertionError):
                    check_mesh_indices(['renderer'], root)

    @patch('check_mesh_cli.render_probe')
    def test_disk_mask_rejects_swapped_samples_and_changed_weights(self, probe):
        def frame(args, path, source, size, **kwargs):
            self.assertEqual(size, (1, 1))
            if '"float alpha" 1' in source:
                return pixel(1)
            passes = 'Translate 0.375 1.25 2' in source
            if fault == 'inverted' and '--wavefront' in args:
                passes = not passes
            return pixel((0.5 if fault == 'weighted' else 1) if passes else 0)

        probe.side_effect = frame
        fault = None
        check_disk_emission(['renderer'], Path('.'))
        self.assertEqual(probe.call_count, 8)
        for fault in ('inverted', 'weighted'):
            with self.subTest(fault=fault), self.assertRaises(AssertionError):
                check_disk_emission(['renderer'], Path('.'))

    @patch('check_mesh_cli.render_probe')
    def test_emitter_hits_require_both_sides_of_the_threshold(self, probe):
        def frame(args, path, source, size, **kwargs):
            if '"float alpha" 1' in source:
                return pixel(1)
            if '"bdpt"' in source and fault == 'skip mask':
                return pixel(1)
            if '--wavefront' in args and fault == 'reject all':
                return pixel(0)
            return pixel(1 if '"float height" 0.875' in source else 0)

        probe.side_effect = frame
        fault = None
        check_emitter_hits(['renderer'], Path('.'))
        self.assertEqual(probe.call_count, 24)
        for fault in ('skip mask', 'reject all'):
            with self.subTest(fault=fault), self.assertRaises(AssertionError):
                check_emitter_hits(['renderer'], Path('.'))

    @patch('check_mesh_cli.subprocess.run')
    def test_mlt_mask_requires_a_bootstrap_error_and_two_lit_controls(self, run):
        def invoke(args, **kwargs):
            dst, src = args[-2:]
            text = src.read_text()
            self.assertIn('Integrator "mlt" "integer maxdepth" 0', text)
            self.assertFalse(dst.exists())
            rejected = '"float height" 2.25 "float alpha" 0.5' in text
            if rejected and fault != 'ignore':
                if fault == 'output':
                    dst.write_bytes(b'unexpected image')
                error = b'No light carrying paths found during bootstrap sampling'
                return subprocess.CompletedProcess(args, 1, b'', b'other' if fault == 'cause' else error)
            dst.write_bytes(b'PF\n1 1\n-1\n' + pixel(0 if fault == 'black' else 1))
            return subprocess.CompletedProcess(args, 0, b'', b'')

        run.side_effect = invoke
        with tempfile.TemporaryDirectory() as tmp:
            fault = None
            check_mlt_emitter_hits(['renderer'], Path(tmp))
            self.assertEqual(run.call_count, 3)
            for fault in ('ignore', 'output', 'cause', 'black'):
                error = ValueError if fault == 'black' else AssertionError
                with self.subTest(fault=fault), self.assertRaises(error):
                    check_mlt_emitter_hits(['renderer'], Path(tmp))

    @patch('check_film_cli.subprocess.run')
    def test_final_writes_require_the_target_and_cause_and_a_valid_retry(self, run):
        def save(args, **kwargs):
            dst = args[-2]
            self.assertIn('--quiet', args)
            if dst.is_dir() or dst.is_symlink():
                name = 'wrong.pfm' if fault == 'filename' else dst.name
                reason = '' if fault == 'reason' else ': disk full'
                err = f'failed to write image "{name}"{reason}'.encode()
                code = {'success': 0, 'abort': -6}.get(fault, 1)
                return subprocess.CompletedProcess(args, code, b'', err)
            if fault != 'missing':
                dst.write_bytes(b'PF\n2 2\n-1\n' + pixel(1) * 4)
            return subprocess.CompletedProcess(args, 0, b'', b'')

        run.side_effect = save
        for fault in ('success', 'abort', 'filename', 'reason', 'missing'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as tmp, self.assertRaises(ValueError):
                check_output_failures(Path('renderer'), Path(tmp))

    @patch('check_mesh_cli.subprocess.run')
    def test_mesh_inputs_and_editing_modes(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            existing = []
            damage = None

            def exercise(args, **kwargs):
                self.assertIn('--quiet', args)
                self.assertEqual(kwargs['cwd'], root.resolve())
                if '--outfile' not in args:
                    return subprocess.CompletedProcess(args, 0, 'Shape "plymesh" "missing.ply"', '')
                source = args[-1].read_text(encoding='ascii')
                if args[-2].exists():
                    self.assertEqual(args[-2].read_bytes(), b'previous render')
                    existing.append('include' if 'Include' in source else 'emitter')
                    if damage == 'truncate':
                        args[-2].write_bytes(b'')
                    elif damage == 'remove':
                        args[-2].unlink()
                name = next((file for file in ('broken.ply', 'empty.ply', 'unsupported.ply')
                             if file in source), 'missing.ply')
                if 'Include' in source:
                    self.assertIn(name, (root / 'piece.pbrt').read_text(encoding='ascii'))
                return subprocess.CompletedProcess(args, 1, '', 'Could not read ' + name)

            run.side_effect = exercise
            check_ply_inputs(['renderer'], root)
            self.assertEqual(run.call_count, 11)
            self.assertCountEqual(existing, ['include', 'emitter'])
            for damage in ('truncate', 'remove'):
                with self.subTest(damage=damage), self.assertRaisesRegex(AssertionError, 'existing output'):
                    check_ply_inputs(['renderer'], root)
            for code, error, saved in [(0, 'missing.ply', False), (-6, 'missing.ply', False),
                                       (0xc0000005, 'missing.ply', False),
                                       (1, '', False), (1, 'missing.ply', True)]:
                def fail(args, **kwargs):
                    if saved:
                        args[-2].touch()
                    return subprocess.CompletedProcess(args, code, '', error)

                run.side_effect = fail
                with self.subTest(code=code, error=error, saved=saved), self.assertRaises(AssertionError):
                    check_ply_inputs(['renderer'], root)

    @patch('check_mesh_cli.subprocess.run')
    def test_deep_traversal_compares_each_tree_to_its_own_control(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            modes = []
            fail = None

            def exercise(args, **kwargs):
                self.assertFalse(args[-2].exists())
                source = args[-1].read_text(encoding='ascii')
                kd = 'Accelerator "kdtree"' in source
                deep = source.count('Shape "trianglemesh"') == 2
                modes.append((kd, deep))
                if deep and fail == 'exit':
                    return subprocess.CompletedProcess(args, -11, '')
                value = 1 if kd else 2
                if deep and fail == 'wrong' and kd:
                    value = 3
                if fail == 'black':
                    value = 0
                args[-2].write_bytes(b'PF\n1 1\n-1\n' + pixel(value))
                return subprocess.CompletedProcess(args, 0, '')

            run.side_effect = exercise
            check_deep_traversal(['renderer'], Path(tmp))
            self.assertEqual(modes, [(False, False), (False, True), (True, False), (True, True)])
            for fail, error in [('exit', AssertionError), ('wrong', AssertionError), ('black', ValueError)]:
                with self.subTest(fail=fail), self.assertRaises(error):
                    check_deep_traversal(['renderer'], Path(tmp))

    @patch('check_mesh_cli.subprocess.run')
    def test_displacement_requires_all_rays_to_cross_the_emitter(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wrong_height = None

            def exercise(args, **kwargs):
                text = args[-1].read_text(encoding='ascii')
                height = 0.5 if '"float value" 0.5' in text else 0
                last = height != 0
                if height == wrong_height:
                    last = not last
                args[-2].write_bytes(b'PF\n3 3\n-1\n' + pixel(bool(height)) * 8 + pixel(last))
                return subprocess.CompletedProcess(args, 0, '')

            run.side_effect = exercise
            check_displacement_normals(['renderer'], root)
            header, data = (root / 'grid.ply').read_text(encoding='ascii').split('end_header\n')
            self.assertIn('element face 32768\n', header)
            self.assertNotIn('property float nz', header)
            self.assertEqual(len(data.splitlines()), 129**2 + 32768)
            self.assertEqual(run.call_count, 2)
            for wrong_height in (0, 0.5):
                with self.subTest(height=wrong_height), self.assertRaisesRegex(AssertionError, 'disk samples'):
                    check_displacement_normals(['renderer'], root)

    @patch('check_mesh_cli.subprocess.run')
    def test_filtered_ply_controls(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            modes = set()

            def exercise(args, **kwargs):
                source = args[-1].read_text(encoding='ascii')
                modes.add('"texture displacement"' in source)
                mesh = (root / 'mixed.ply').read_text(encoding='ascii')
                skipped = 'element face 3' in mesh
                if skipped:
                    self.assertIn('element vertex 12', mesh)
                    self.assertIn('5 7 8 9 10 11 0', mesh)
                reversed_ids = mesh.endswith('3 4 5 6 1\n')
                swapped = (skipped and keep_polygon) or (reversed_ids and use_ids)
                rgb = [pixel(1), pixel(2)]
                args[-2].write_bytes(b'PF\n2 1\n-1\n' + b''.join(rgb[::-1] if swapped else rgb))
                return subprocess.CompletedProcess(args, 0, '', '')

            run.side_effect = exercise
            keep_polygon, use_ids = False, True
            check_filtered_faces(['renderer'], root)
            self.assertEqual(run.call_count, 6)
            self.assertEqual(modes, {False, True})
            for keep_polygon, use_ids in [(True, True), (False, False)]:
                with self.subTest(keep=keep_polygon, ids=use_ids), self.assertRaises(AssertionError):
                    check_filtered_faces(['renderer'], root)

    @patch('check_mesh_cli.subprocess.run')
    def test_patch_map_failures_and_ignored_files(self, run):
        def exercise(args, **kwargs):
            source = args[-1].read_text(encoding='ascii')
            out = args[-2]
            self.assertFalse(out.exists())
            if '"point2 uv"' not in source:
                name = 'broken.pfm' if 'broken.pfm' in source else 'missing.pfm'
                return subprocess.CompletedProcess(args, 1, name)
            out.write_bytes(b'PF\n2 2\n-1\n' + pixel(1) * 4)
            return subprocess.CompletedProcess(args, 0, '')

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            run.side_effect = exercise
            check_patch_images(['renderer'], root)
            self.assertEqual(run.call_count, 4)
            for code in (0, -6):
                run.side_effect = None
                run.return_value = subprocess.CompletedProcess([], code, 'missing.pfm')
                with self.assertRaisesRegex(AssertionError, 'expected a file error'):
                    check_patch_images(['renderer'], root)

    def test_feature_controls_require_a_visible_response(self):
        scene = Case('observatory/mist', '', size=(100, 80))
        gray = pixel(0.5) * 8000
        other = pixel(1) * 8000
        check_feature_response(scene, gray, gray, other)
        for noise in (gray, pixel(.5001) * 8000, pixel(1) + gray[12:]):
            with self.assertRaisesRegex(ValueError, 'pixels responded'):
                check_feature_response(scene, gray, gray, noise)
        with self.assertRaisesRegex(ValueError, 'Equivalent scene'):
            check_feature_response(scene, gray, other, other)
        pupil = Case('camera/realistic/pupil', '', size=(1, 1), mask='1')
        with self.assertRaisesRegex(ValueError, 'hit mask'):
            check_feature_response(pupil, pixel(1), pixel(1), pixel(2))
        check_feature_response(pupil, pixel(1), pixel(1), pixel(0))

    def test_ptex_requires_independent_color_order(self):
        mesh = Case('ptex/ply/mixed', '', size=(2, 1), mask='11')
        red, green = struct.pack('<fff', 1, 0, 0), struct.pack('<fff', 0, 1, 0)
        check_feature_response(mesh, green + red, green + red, red + green)
        for image, contrast in ((red + green, green + red), (green + red, red + red)):
            with self.assertRaisesRegex(ValueError, 'Ptex color'):
                check_feature_response(mesh, image, image, contrast)

    def test_reject_bad_frames(self):
        header = b'PF\n1 1\n-1.0\n'
        data = pixel(1)
        self.assertEqual(decode_pfm(header + data, 1, 1), data)
        for bad in [b'', header.replace(b'PF', b'Pf') + data, header.replace(b'1 1', b'1 2') + data,
                    header.replace(b'-1', b'1') + data, header + data[:-1], header + data + b'x',
                    header + pixel(float('nan')), header + pixel(float('inf')), header + pixel(0)]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                decode_pfm(bad, 1, 1)

    def test_changed_bits_and_orientation(self):
        a = pixel(1) + pixel(0) + pixel(2) + pixel(3)
        b = pixel(1) + struct.pack('<fff', 0, -0., 0) + pixel(2) + pixel(4)
        self.assertIsNone(difference(a, a, 2, 2))
        msg = difference(a, b, 2, 2)
        self.assertIn('2/4 pixels', msg)
        self.assertIn('(1,1) G', msg)
        self.assertIn('0x80000000', msg)
        self.assertIn('(1,0) R', difference(a, a[:36] + b[12:24], 2, 2))
        with self.assertRaises(ValueError):
            difference(a, a[:-1], 2, 2)

    @patch('check_sppm.subprocess.run')
    def test_cannot_reuse_previous_render(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'out.pfm').write_bytes(b'PF\n1 1\n-1\n' + pixel(1))
            with self.assertRaises(FileNotFoundError):
                render(Path('fake.dll'), root, 1, 1, 1, flags=('--wavefront',))
            command = run.call_args.args[0]
            self.assertEqual(command[:3], ['dotnet', Path('fake.dll'), '--wavefront'])
            self.assertTrue(run.call_args.kwargs['check'])

    def test_masks_and_mixture_controls(self):
        a, b, c = pixel(.1), pixel(.5), pixel(.9)
        check_mask(a + pixel(0) + b, '101')
        with self.assertRaisesRegex(ValueError, 'hit mask'):
            check_mask(a + pixel(0) + b, '111')
        palette = [v * 4096 for v in (a, b, c)]
        probabilities = (.25, .25, .5)
        self.assertEqual(material_choices((a + b + c + c) * 1024, palette, probabilities),
                         bytes((0, 1, 2, 2)) * 1024)
        with self.assertRaisesRegex(ValueError, 'frequencies'):
            material_choices((a + c) * 2048, palette, probabilities)
        with self.assertRaisesRegex(ValueError, 'pure material'):
            material_choices(pixel(.7) * 4096, palette, probabilities)
        with self.assertRaisesRegex(ValueError, 'Coincident'):
            material_choices(a * 4096, [a * 4096] * 3, probabilities)
        with self.assertRaisesRegex(ValueError, 'frequencies'):
            material_choices(a * 4095 + b, palette, (1, 0, 0))

    @patch('check_render_parity.render')
    def test_shared_defects_fail_in_exact_mode(self, run):
        a, b, c = (pixel(v) for v in (1, 2, 3))
        case = Case('tie/probe', 'test', size=(1, 1))
        run.side_effect = [a, a, a, a]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('Cannot identify winning surface', failure)

        case = Case('mix/probe', 'test', size=(1, 1), probabilities=(.5, .5, 0))
        run.side_effect = [a, a, a, b, c, b, a, c]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('1/1 material choices differ', failure)

    @patch('check_render_parity.render')
    def test_integrators_require_seed_response(self, run):
        a, b = pixel(1), pixel(2)
        for group in ('integrator', 'measured', 'mlt-chain', 'lanczos'):
            case = Case(f'{group}/probe', 'test', (4, 37), size=(1, 1))
            run.side_effect = [a, a, a, a]
            failure, = compare(case, Path('v4'), Path('port'), 1)
            self.assertIn('Identical output', failure, group)
            run.side_effect = [a, a, b, b]
            self.assertFalse(compare(case, Path('v4'), Path('port'), 1), group)

    def test_preview_uses_latest_channels_and_flips_rows(self):
        create = b'\x04\0out\0' + struct.pack('<3i', 1, 2, 3) + b'R\0G\0B\0'

        def update(channel, top, bottom):
            return b'\x03\0out\0' + channel + b'\0' + struct.pack('<4i2f', 0, 0, 1, 2, top, bottom)

        packets = [create, update(b'R', 8, 9), update(b'G', 2, 5), update(b'B', 3, 6)]
        with self.assertRaisesRegex(ValueError, 'Invalid display preview'):
            preview_pixels(packets[:-1], 1, 2)
        packets.append(update(b'R', 1, 4))
        self.assertEqual(preview_pixels(packets, 1, 2), struct.pack('<6f', 4, 5, 6, 1, 2, 3))
        packets.append(update(b'G', float('nan'), 5))
        with self.assertRaisesRegex(ValueError, 'non-finite'):
            preview_pixels(packets, 1, 2)

    def test_display_budget_includes_first_packet_and_fragmented_payload(self):
        # Simulate a slow first update without sleeping in the test suite.
        original = io_select.select
        waits = []

        def delayed(readable, writable, exceptional, timeout):
            waits.append(timeout)
            if timeout < 16:
                return [], [], []
            return original(readable, writable, exceptional, timeout)

        def preview(address):
            host, port = address.split(':')
            with socket.create_connection((host, int(port)), timeout=2) as conn:
                conn.sendall(b'\x08\0')
                conn.sendall(b'\0\0test')
            return b'saved'

        with patch('check_cli_flags.select.select', side_effect=delayed):
            self.assertEqual(run_tev_preview(preview, 37), (b'saved', [b'test']))
        self.assertGreaterEqual(len(waits), 4)
        self.assertEqual(set(waits), {37})

    def test_display_truncated_stream_and_early_render_failure(self):
        def preview(address):
            host, port = address.split(':')
            with socket.create_connection((host, int(port)), timeout=2) as conn:
                conn.sendall(struct.pack('<I', 8) + b'bad')

        with self.assertRaisesRegex(ValueError, 'expected 4 bytes, got 3'):
            run_tev_preview(preview, 2)

        def failed(address):
            raise RuntimeError('renderer failed before connecting')

        with self.assertRaisesRegex(RuntimeError, 'renderer failed before connecting'):
            run_tev_preview(failed, 2)

    @patch('check_render_parity.preview_replay')
    @patch('check_render_parity.render')
    def test_shared_preview_mismatch(self, run, replay):
        case = Case('preview/test', 'room', size=(1, 1), replay=True)
        a, b = pixel(1), pixel(2)
        run.return_value = a
        replay.side_effect = [(a, b), (a, b)]
        errors = compare(case, Path('v4'), Path('port'), 1)
        self.assertEqual(len(errors), 2)
        self.assertEqual([c.args[-1] for c in replay.call_args_list], [1, 1])
        self.assertIn('reference display preview', errors[0])
        self.assertIn('candidate display preview', errors[1])
        replay.side_effect = [(a, a), (b, b)]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('candidate replay', failure)

    @patch('check_render_parity.render')
    def test_shutter_controls_reject_shared_time_loss(self, run):
        for name in ('subsurface/shadow/wavefront', 'boundary-time/wavefront'):
            with self.subTest(name=name):
                run.reset_mock()
                self.check_shutter_controls(run, name)

    def check_shutter_controls(self, run, name):
        group = name.partition('/')[0]
        case = Case(name, 'moving', size=(1, 1), control='lit', contrast='blocked')
        lit, black = pixel(1), pixel(0)
        run.side_effect = [lit, lit, lit, black, lit, black]
        self.assertFalse(compare(case, Path('v4'), Path('port'), 1))
        self.assertEqual([call.kwargs['allow_black'] for call in run.call_args_list],
                         [True, True, False, True, False, True])
        for wrong in (black, pixel(0.125)):
            run.side_effect = [wrong, wrong, lit, black, lit, black]
            errors = compare(case, Path('v4'), Path('port'), 1)
            self.assertEqual(len(errors), 2)
            for error, label in zip(errors, ('reference', 'candidate')):
                self.assertIn(f'{label} {group} shutter control', error)
        run.side_effect = [lit, lit, lit, black, lit, lit]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn(f'candidate {group} dark control', failure)

    @patch('check_render_parity.render')
    def test_photon_boundary_checks_each_renderer(self, run):
        case = Case('photon-grid/upper-face', 'edge', size=(1, 1), control='wide', contrast='narrow')
        # A camera term of 1 plus an indirect term of 4 at unit radius.
        run.side_effect = [pixel(v) for v in (5, 5, 2, 1, 2, 1)]
        self.assertFalse(compare(case, Path('v4'), Path('port'), 1))
        # Matching results should still fail on a shared missed boundary
        # or when only one renderer duplicates the wider-radius deposits.
        run.side_effect = [pixel(v) for v in (1, 1, 2, 1, 2, 1)]
        errors = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('reference SPPM radius boundary', errors[0])
        run.side_effect = [pixel(v) for v in (5, 5, 2, 1, 3, 1)]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('candidate SPPM radius boundary', failure)

    @patch('check_render_parity.render')
    def test_photon_grid_checks_shared_loss_of_camera_light(self, run):
        case = Case('photon-grid/test', 'room', size=(1, 1), control='direct')
        a, b = pixel(1), pixel(2)
        run.side_effect = [a, a, b, b]
        failures = compare(case, Path('v4'), Path('port'), 1)
        self.assertEqual(len(failures), 2)
        for msg, label in zip(failures, ('reference', 'candidate')):
            self.assertIn(f'{label} SPPM direct light control', msg)
        run.side_effect = [b, b, b, b]
        self.assertFalse(compare(case, Path('v4'), Path('port'), 1))

    @patch('check_render_parity.render')
    def test_force_diffuse_control_detects_ignored_flag(self, run):
        a, b = pixel(1), pixel(2)
        for mode, effect in (('sppm', 'photon response'), ('ao', 'AO sampler sequence')):
            case = Case(f'integrator/{mode}/forced-test', 'test', size=(1, 1),
                        flags=('--force-diffuse', '--disable-pixel-jitter'))
            for responses, label in (([a, a, a], 'reference'), ([a, a, b, a], 'candidate')):
                run.side_effect = responses
                failure, = compare(case, Path('v4'), Path('port'), 1)
                self.assertIn(f'{label} {effect} control', failure)
            run.side_effect = [a, a, b, b]
            self.assertFalse(compare(case, Path('v4'), Path('port'), 1))
            self.assertEqual(run.call_args.kwargs['flags'], ('--quiet', '--disable-pixel-jitter'))

    @patch('check_render_parity.render')
    def test_replay_identifies_failing_process(self, run):
        case = Case('probe', 'test', (7,), size=(1, 1), replay=True)
        a, b = pixel(1), pixel(1.5)
        for frames, name in (([a, b, a, b], 'candidate:'), ([a, a, b, a], 'reference replay'),
                             ([a, a, a, b], 'candidate replay')):
            run.side_effect = frames
            failure, = compare(case, Path('v4'), Path('port'), 1)
            self.assertIn(name, failure)
            self.assertIn('seed=7', failure)

    @patch('check_render_parity.render')
    def test_material_positions_even_when_histograms_match(self, run):
        case = Case('probe', 'test', (7,), size=(2, 1), probabilities=(.5, .5, 0))
        a, b, c = pixel(1), pixel(2), pixel(3)
        palette = [a + a, b + b, c + c]
        run.side_effect = [a + b, b + a, *palette, *palette]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'choices')
        self.assertIn('2/2 material choices differ', failure)

    @patch('check_render_parity.render')
    def test_tie_controls_do_not_require_shared_color_math(self, run):
        case = Case('tie/probe', 'test', size=(1, 1))
        a, b, c, d = (pixel(v) for v in (1, 2, 1.01, 2.01))
        run.side_effect = [a, c, a, b, c, d]
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1, 'ties'), [])
        run.side_effect = [a, d, a, b, c, d]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'ties')
        self.assertIn('Expected red surface, got green', failure)
        run.side_effect = [a, c, a, b, c, c]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'ties')
        self.assertIn('Cannot identify winning surface', failure)

    @patch('check_render_parity.render')
    def test_masks_also_check_closest_surface_within_each_renderer(self, run):
        case = Case('probe', 'test', size=(1, 1), control='control')
        a, b = pixel(1), pixel(2)
        run.side_effect = [a, b, a, b]
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1, 'hits'), [])
        run.side_effect = [a, b, a, a]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'hits')
        self.assertIn('candidate independent BVH', failure)

    @patch('check_render_parity.render')
    def test_displacement_needs_a_split_and_an_unblocked_control(self, run):
        case, = select(cases(), ['displacement/overflow'])
        split = pixel(1) + pixel(0) + pixel(1)
        coarse = 3 * pixel(1)
        run.side_effect = [split, split, split, coarse, split, coarse]
        self.assertFalse(compare(case, Path('v4'), Path('port'), 1))
        run.side_effect = [coarse]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('Expected hit mask 101', failure)
        run.side_effect = [split, split, split, coarse, split, split]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('candidate unsubdivided triangle', failure)

    @patch('check_render_parity.render')
    def test_nanovdb_controls_reject_shared_rounding_and_missing_medium(self, run):
        case = Case('nanovdb/test', 'offset', size=(1, 1), control='origin', contrast='vacuum')
        fog, air = pixel(.5), pixel(1)
        run.side_effect = [fog, fog, fog, air, fog, air]
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1), [])
        run.side_effect = [air, air, fog, air, fog, air]
        errors = compare(case, Path('v4'), Path('port'), 1)
        self.assertTrue(any('reference NanoVDB control' in e for e in errors))
        run.side_effect = [fog, fog, fog, air, fog, fog]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('candidate NanoVDB contrast', failure)

    @patch('check_render_parity.render')
    def test_spectrum_controls_reject_shared_truncation_and_missing_files(self, run):
        case = Case('spectrum/glass/tail', 'all', size=(1, 1), control='file', contrast='short')
        full, short = pixel(1), pixel(.5)
        run.side_effect = [full, full, full, short, full, short]
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1), [])
        run.side_effect = [short] * 6
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('reference spectrum contrast', failure)
        run.side_effect = [full, full, full, short, short, short]
        failure, = compare(case, Path('v4'), Path('port'), 1)
        self.assertIn('candidate spectrum control', failure)

    @patch('check_render_parity.render')
    def test_filtering_controls_check_cli_and_scene_precedence(self, run):
        case = Case('filtering/wavefront', 'base', flags=('--disable-texture-filtering', '--wavefront'),
                    size=(1, 1), control='off', contrast='on')
        disabled, enabled = pixel(1), pixel(.5)
        args = case, Path('v4'), Path('port'), 1
        valid = [disabled, disabled, enabled, enabled]
        run.side_effect = [disabled, disabled, *valid, *valid]
        self.assertEqual(compare(*args), [])
        flags = [call.kwargs['flags'] for call in run.call_args_list]
        self.assertTrue(all('--wavefront' in group for group in flags))
        self.assertEqual(['--disable-texture-filtering' in group for group in flags],
                         [True, True] + [True, False, True, False] * 2)
        run.side_effect = [disabled] * 6
        failure, = compare(*args)
        self.assertIn('reference filtering restored', failure)
        self.assertIn('did not affect', failure)
        run.side_effect = [disabled, disabled, *valid, disabled, enabled, enabled, enabled]
        failure, = compare(*args)
        self.assertIn('candidate filtering disabled', failure)
        run.side_effect = [disabled, disabled, *valid, disabled, disabled, enabled, disabled]
        failure, = compare(*args)
        self.assertIn('candidate filtering restored', failure)

    @patch('check_render_parity.render')
    def test_texel_controls_reject_both_wrong_color_and_no_effect(self, run):
        case = Case('texel/test', 'test', size=(1, 1), control='same', contrast='different')
        a, b, c, d = (pixel(v) for v in (1, 2, 1.01, 2.01))
        run.side_effect = [a, c, a, b, c, d]
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1, 'texels'), [])
        run.side_effect = [a, c, a, b, d, b]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'texels')
        self.assertIn('candidate texel control', failure)
        run.side_effect = [a, c, a, b, c, c]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'texels')
        self.assertIn('candidate texel contrast', failure)

    @patch('check_render_parity.render')
    def test_seed_groups_and_explicit_zero(self, run):
        a, b = pixel(1), pixel(2)
        self.assertEqual(seed_groups([a, b, b, a]), [0, 1, 1, 0])
        self.assertNotEqual(seed_groups([a, b]), seed_groups([a, a]))
        case = Case('seed/probe', 'test', (91,), size=(1, 1), control='control', control_seed=0)
        run.side_effect = [a, b, a, b]
        pairs = []
        self.assertEqual(compare(case, Path('v4'), Path('port'), 1, 'seeds', pairs), [])
        self.assertEqual([c.kwargs['seed'] for c in run.call_args_list], [91, 91, 0, 0])
        self.assertEqual(pairs, [(a, b)])
        run.side_effect = [a, b, a, a]
        failure, = compare(case, Path('v4'), Path('port'), 1, 'seeds')
        self.assertIn('candidate scene vs CLI seed', failure)

    @patch('check_render_parity.render')
    def test_failures_dont_skip_later_seeds(self, run):
        case = Case('probe', 'test', (1, 2, 3), size=(1, 1))
        run.side_effect = [subprocess.TimeoutExpired('v4', 1), pixel(1),
                           subprocess.CalledProcessError(2, 'port'), pixel(1), pixel(2)]
        failures = compare(case, Path('v4'), Path('port'), 1)
        self.assertEqual(len(failures), 3)
        for i, msg in enumerate(failures, 1):
            self.assertIn(f'seed={i}', msg)


if __name__ == '__main__':
    unittest.main()
