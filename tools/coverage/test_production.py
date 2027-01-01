"""Test production variants without the external scenes or a renderer."""

import contextlib
from hashlib import sha256
import io
import json
from pathlib import Path
import re
import struct
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import production as prod


HEADER = '''Film "rgb"
    "string filename" [ "original.exr" ]
    "integer yresolution" [ 850 ]
    "integer xresolution" 1600
    "float iso" 500
LookAt 0 1 -3 0 0 0 0 1 0
#Camera "perspective" "float fov" 60
Camera "perspective"
    "float fov" [ 45 ]
Sampler "halton"
    "integer pixelsamples" [ 256 ]
Integrator "volpath" "integer maxdepth" 50
'''
WORLD = '''
# "string filename" "unused.exr"
Include "geometry.pbrt"
'''
ASSETS = {
    'geometry.pbrt': b'Shape "plymesh" "string filename" [ "../landscape/mesh 1.ply" ]\n',
    '../landscape/mesh 1.ply': b'fixture',
}


class ProductionTest(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.scenes = self.root / 'scenes'
        self.source = self.scenes / 'ganesha' / 'ganesha.pbrt'
        self.source.parent.mkdir(parents=True)
        self.source.write_text(HEADER + 'WorldBegin' + WORLD)
        signature = sha256()
        for name, data in sorted(ASSETS.items()):
            path = self.source.parent / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            signature.update(name.encode() + b'\0' + sha256(data).digest())
        info = ('ganesha/ganesha.pbrt', sha256(self.source.read_bytes()).hexdigest(),
                signature.hexdigest())
        inputs = patch.dict(prod.SOURCES, ganesha=info)
        inputs.start()
        self.addCleanup(inputs.stop)

    def test_variants_preserve_world_and_view(self):
        self.assertEqual(len({case.name for case in prod.CASES}), 6)
        for case in prod.CASES:
            with self.subTest(case=case.name):
                source = HEADER if case.scene == 'bunny-cloud' else HEADER.split('Integrator')[0]
                header, body = prod.variant(case, source, WORLD).split('WorldBegin')
                self.assertEqual(body, WORLD)
                self.assertIn('LookAt 0 1 -3 0 0 0 0 1 0', header)
                self.assertIn('#Camera "perspective" "float fov" 60', header)
                self.assertIn('"float iso" 500', header)
                self.assertNotIn('original.exr', header)
                self.assertEqual(header.count('"bool savefp16" false'), 1)
                for name, value in [('Camera', case.camera), ('Sampler', case.sampler),
                                    ('Integrator', case.integrator)]:
                    self.assertEqual(re.findall(rf'(?m)^{name} "([^"]+)"', header), [value])
                for axis, value in zip('xy', case.size):
                    self.assertEqual(re.findall(rf'"integer {axis}resolution" (\d+)', header),
                                     [str(value)])
                if case.sampler == 'stratified':
                    self.assertIn('"integer xsamples" 2 "integer ysamples" 2', header)
                    self.assertEqual(case.spp, 4)
                else:
                    self.assertIn(f'"integer pixelsamples" {case.spp}', header)

    def test_inputs_checked(self):
        prod.load(self.scenes, 'ganesha')
        (self.scenes / 'landscape' / 'mesh 1.ply').write_bytes(b'altered')
        with self.assertRaisesRegex(ValueError, 'asset SHA-256'):
            prod.load(self.scenes, 'ganesha')
        self.source.write_text('different scene')
        with self.assertRaisesRegex(ValueError, 'root scene SHA-256'):
            prod.load(self.scenes, 'ganesha')

    def test_overlay_and_manifest(self):
        case = prod.CASES[0]
        pixels = struct.pack('<6f', 1, 0, 0, 0, 1, 0) * (96 * 64 // 2)
        manifest = self.root / 'result.json'
        renderer, reference = self.root / 'port', self.root / 'reference'
        renderer.touch()
        reference.touch()
        for name in ('scene.pbrt', 'out.pfm'):
            (self.source.parent / name).write_bytes(b'original')

        def fake_render(exe, root, threads, width, height, **kwargs):
            self.assertEqual((threads, width, height), (1, *case.size))
            self.assertEqual(kwargs['seed'], case.seed)
            self.assertFalse(root.is_relative_to(self.scenes))
            self.assertIn(WORLD, (root / 'scene.pbrt').read_text())
            for name, data in ASSETS.items():
                self.assertEqual((root / name).read_bytes(), data)
            (root / 'out.pfm').write_bytes(pixels)
            return pixels

        args = ['production.py', str(renderer), '--reference', str(reference), '--fp64',
                '--case', case.name, '--scenes', str(self.scenes), '--manifest', str(manifest)]
        with patch.object(sys, 'argv', args), patch.object(prod, 'render', side_effect=fake_render) as run:
            with contextlib.redirect_stdout(io.StringIO()):
                prod.main()
            self.assertEqual([call.args[0] for call in run.call_args_list], [renderer, reference])
        rows = [[case.name, case.seed, *case.size, sha256(pixels).hexdigest()]]
        build = {'entry': sha256(b'').hexdigest()}
        self.assertEqual(json.loads(manifest.read_text()), dict(
            precision=64, cases=1, frames=1, images=rows, rgb_sha256=prod.digest(rows),
            builds={'renderer': build, 'reference': build}))
        for name in ('scene.pbrt', 'out.pfm'):
            self.assertEqual((self.source.parent / name).read_bytes(), b'original')
        with patch.object(sys, 'argv', [*args[:-1], str(self.source)]), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                prod.main()
        self.assertEqual(self.source.read_text(), HEADER + 'WorldBegin' + WORLD)

    def test_empty_view_and_unequal_reference(self):
        case = prod.CASES[0]
        inputs = prod.load(self.scenes, case.scene)
        black, white = struct.pack('<3f', 0, 0, 0), struct.pack('<3f', 1, 1, 1)
        for blank in (white * 6144, white * 96 + black * (6144 - 96)):
            with patch.object(prod, 'render', return_value=blank):
                with self.assertRaisesRegex(RuntimeError, 'constant central view'):
                    prod.exercise(case, inputs, 'port', None, 5)
        pixels = (black + white) * 3072
        with patch.object(prod, 'render', side_effect=[pixels, white + pixels[12:]]):
            with self.assertRaisesRegex(RuntimeError, '1/6144 pixels differ'):
                prod.exercise(case, inputs, 'port', 'reference', 5)


if __name__ == '__main__':
    unittest.main()
