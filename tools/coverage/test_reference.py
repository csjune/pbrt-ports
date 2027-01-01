"""Test renderer identity and profile separation without launching a renderer."""

from contextlib import redirect_stderr
import io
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
