"""Test renderer identity and profile separation without launching a renderer."""

from contextlib import redirect_stderr
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import production
import run
from render_cases import Case


class ReferenceTests(unittest.TestCase):
    def test_image_builds_include_the_renderer_behind_each_launcher(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            exe, ref = root / 'pbrt', root / 'Pbrt.Cmd.exe'
            for f in (exe, ref, root / 'Pbrt.Cmd.dll', root / 'Pbrt.dll',
                      root / 'instrumented', root / 'profile'):
                f.write_bytes(f.name.encode())
            out = root / 'images.json'
            builds = run.image_builds(exe, ref, out)
            self.assertNotIn(tmp, json.dumps(builds))
            self.assertEqual(builds['renderer'], {
                'entry': sha256(b'pbrt').hexdigest(),
                'instrumented': sha256(b'instrumented').hexdigest()})
            self.assertEqual(builds['reference'], {
                'entry': sha256(b'Pbrt.Cmd.exe').hexdigest(),
                'command': sha256(b'Pbrt.Cmd.dll').hexdigest(),
                'library': sha256(b'Pbrt.dll').hexdigest()})
            for name in ('instrumented', 'Pbrt.Cmd.dll', 'Pbrt.dll'):
                with self.assertRaisesRegex(ValueError, 'distinct'):
                    run.image_builds(exe, ref, root / name)
            library = root / 'Pbrt.dll'
            before = run.image_builds(root / 'Pbrt.Cmd.dll', None, out)
            library.write_bytes(b'rebuilt')
            self.assertNotEqual(before, run.image_builds(root / 'Pbrt.Cmd.dll', None, out))

    def test_changed_binary_does_not_replace_a_good_manifest(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            exe, out = root / 'pbrt', root / 'images.json'
            exe.write_bytes(b'first')
            out.write_bytes(b'previous result')
            builds = run.image_builds(exe, None, out)
            exe.write_bytes(b'next')
            with self.assertRaisesRegex(ValueError, 'changed'):
                run.write_manifest(out, exe, None, builds, {})
            self.assertEqual(out.read_bytes(), b'previous result')

    def test_precision_from_native_and_ir_builds(self):
        with TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'pbrt'
            exe.touch()
            run.check_precision(exe, True)  # ordinary build, no metadata
            build = exe.with_name('build.json')
            build.write_text(json.dumps(dict(port='cpp', build_id='id', bits=32,
                                             build=[sha256(b'').hexdigest()])))
            run.check_precision(exe, False)
            with self.assertRaisesRegex(ValueError, 'FP32, requested FP64'):
                run.check_precision(exe, True)
            exe.write_bytes(b'rebuilt')
            with self.assertRaisesRegex(ValueError, 'does not match'):
                run.check_precision(exe, False)
            build.unlink()
            exe.with_name('instrumented').touch()
            profile = exe.with_name('profile')
            profile.write_text('minst64-' + 'b' * 64 + ' 120 2\n')
            for path in (exe, exe.with_name('control')):
                run.check_precision(path, True)
                with self.assertRaisesRegex(ValueError, 'FP64, requested FP32'):
                    run.check_precision(path, False)
            profile.write_text('ll64-broken 2 2\n')
            with self.assertRaisesRegex(ValueError, 'profile key'):
                run.check_precision(exe, True)

    def test_precision_from_portable_symbols(self):
        with TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'Pbrt.Cmd'
            pdb = exe.with_name('Pbrt.pdb')
            pdb.write_bytes(b'options\0define\0TRACE,PBRT_FLOAT_AS_DOUBLE,RELEASE\0')
            for name in ('Pbrt.Cmd', 'Pbrt.Cmd.exe', 'Pbrt.Cmd.dll'):
                run.check_precision(exe.with_name(name), True)
                with self.assertRaisesRegex(ValueError, 'FP64, requested FP32'):
                    run.check_precision(exe.with_name(name), False)
            exe.with_name('Pbrt.Cmd.pdb').write_bytes(b'\0define\0NOT_PBRT_FLOAT_AS_DOUBLE,NET\0')
            with self.assertRaisesRegex(ValueError, 'FP32, requested FP64'):
                run.check_precision(exe, True)

    def test_drivers_check_candidate_and_reference_before_rendering(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'scenes').mkdir()
            fp32, fp64 = (root / p / 'pbrt' for p in ('single', 'double'))
            for exe, value in ((fp32, 'OFF'), (fp64, 'ON')):
                exe.parent.mkdir()
                exe.touch()
                exe.with_name('CMakeCache.txt').write_text(f'PBRT_FLOAT_AS_DOUBLE:BOOL={value}\n')
            for driver, flags in ((run, []), (production, ['--scenes', str(root / 'scenes')])):
                for candidate, reference in ((fp32, fp64), (fp64, fp32)):
                    for double in (False, True):
                        args = [driver.__name__, str(candidate), '--reference', str(reference),
                                '--manifest', str(root / 'output.json'), *flags]
                        if double:
                            args.append('--fp64')
                        with (self.subTest(args=args), patch.object(sys, 'argv', args),
                              patch.object(driver, 'select', side_effect=AssertionError('accepted')),
                              redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit)):
                            driver.main()
                        wrong = fp32 if double else fp64
                        self.assertIn(f'{wrong.resolve()} was built for FP', errors.getvalue())
                        self.assertFalse((root / 'output.json').exists())

    @patch('run.preview_replay')
    @patch('run.render')
    def test_preview_gets_renderer_timeout(self, render, replay):
        frame = struct.pack('<3f', 1, 2, 3)
        render.return_value = frame
        replay.return_value = frame, frame
        case = Case('preview/test', 'room', flags=('--wavefront',), size=(1, 1), replay=True)
        run.exercise(case, Path('pbrt'), None, 273)
        self.assertEqual(render.call_args.kwargs['timeout'], 273)
        self.assertEqual(replay.call_args.args[-1], 273)

    def test_reject_apphost_and_its_own_dll(self):
        with TemporaryDirectory() as tmp:
            directory = Path(tmp)
            dll = directory / 'Pbrt.Cmd.dll'
            dll.touch()
            for name in ('Pbrt.Cmd', 'Pbrt.Cmd.exe'):
                app = directory / name
                app.touch()
                for driver, flags in [(run, []), (production, ['--scenes', tmp])]:
                    for candidate, reference in [(app, dll), (dll, app)]:
                        args = [driver.__name__, str(candidate), '--reference', str(reference),
                                '--manifest', str(directory / 'output.json'), *flags]
                        with (self.subTest(args=args), patch.object(sys, 'argv', args),
                              patch.object(driver, 'select', side_effect=AssertionError('accepted alias'))):
                            with redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit):
                                driver.main()
                            self.assertIn('reference and candidate must be distinct', errors.getvalue())

    def test_distinct_builds_and_hard_links(self):
        with TemporaryDirectory() as tmp:
            app = Path(tmp) / 'Pbrt.Cmd'
            app.touch()
            dll = app.with_name('Pbrt.Cmd.dll')
            dll.touch()
            other = Path(tmp) / 'reference' / dll.name
            other.parent.mkdir()
            other.touch()
            self.assertFalse(run.same_renderer(app, other))
            other.unlink()
            other.hardlink_to(dll)
            self.assertTrue(run.same_renderer(app, other))
            self.assertTrue(run.same_renderer(dll, other))

    def test_ordinary_build_preserves_environment(self):
        with TemporaryDirectory() as tmp, patch.dict(os.environ, {'KEEP': 'yes'}, clear=True):
            self.assertIsNone(run.reference_env(Path(tmp)))
            self.assertFalse(list(Path(tmp).iterdir()))
            os.environ['PBRT_COVERAGE'] = 'candidate.raw'
            env = run.reference_env(Path(tmp))
            self.assertEqual(set(env), {'KEEP', 'PBRT_COVERAGE'})
            self.assertNotEqual(env['PBRT_COVERAGE'], 'candidate.raw')

    def test_reference_profiles_never_enter_candidate_results(self):
        original = {'KEEP': 'yes', 'LLVM_PROFILE_FILE': 'candidate/%m.profraw',
                    'PBRT_COVERAGE': 'candidate/native.raw', 'IR_COVERAGE_DIR': 'candidate'}
        scratch = []

        def launch(argv, *, cwd, env, **kwargs):
            self.assertEqual(dict(os.environ), original)
            if argv[0] == 'candidate':
                self.assertIsNone(env)
            else:
                self.assertEqual(argv[0], 'reference')
                self.assertEqual(env['KEEP'], 'yes')
                directory = Path(env['IR_COVERAGE_DIR'])
                self.assertTrue(directory.is_dir())
                self.assertEqual(directory.parent, cwd.resolve())
                self.assertEqual(Path(env['LLVM_PROFILE_FILE']), directory / '%m.profraw')
                self.assertEqual(Path(env['PBRT_COVERAGE']), directory / 'profile.raw')
                self.assertNotIn(directory, scratch)
                scratch.append(directory)
            pixels = struct.pack('<6f', 1, 0, 0, 0, 1, 0) * (96 * 64 // 2)
            argv[-2].write_bytes(b'PF\n96 64\n-1\n' + pixels)

        case = production.CASES[0]
        with (patch.dict(os.environ, original, clear=True),
              patch('check_sppm.subprocess.run', side_effect=launch)):
            run.exercise(Case('tiny', '', (1, 2), size=case.size), 'candidate', 'reference', 5)
            production.exercise(case, ('', '', {}), 'candidate', 'reference', 5)
        self.assertEqual(len(scratch), 3)
        self.assertFalse(any(path.exists() for path in scratch))


if __name__ == '__main__':
    unittest.main()
