"""Independent negative controls for the camera transport checks."""

from pathlib import Path
import struct
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from check_camera_cli import CAMERAS, cases, check_camera_errors, check_projection, compare, run, scene, signal
from check_film_cli import check_camera_transforms
from check_minst_cli import check_renderer_suites


def spot(x, y, value=1., *, crop=False):
    frame = bytearray(12 * (64 if crop else 256))
    i = (7 - y) * 8 + (x - 8) if crop else (15 - y) * 16 + x
    struct.pack_into('<3f', frame, 12 * i, value, value, value)
    return bytes(frame)


class CameraRegressionTest(unittest.TestCase):
    @patch('check_minst_cli.subprocess.run')
    def test_minst_requests_one_based_camera_diagnostics(self, invoke):
        for fp64 in (False, True):
            invoke.reset_mock()
            check_renderer_suites('renderer', fp64=fp64)
            film = [c.args[0] for c in invoke.call_args_list
                    if Path(c.args[0][1]).name == 'check_film_cli.py']
            self.assertEqual(len(film), 1)
            self.assertIn('--check-camera-errors', film[0])
            self.assertNotIn('--transforms-only', film[0])

    def test_inventory(self):
        frames = list(cases())
        self.assertEqual(len(frames), 53)
        self.assertEqual(len(set(frames)), len(frames))
        self.assertEqual(len({scene(*case) for case in frames}), len(frames))
        for model in CAMERAS:
            modes = ('lightpath',) if model == 'perspective' else ('lightpath', 'bdpt', 'mlt')
            for mode in modes:
                self.assertIn((model, 'patch', mode, False), frames)
        for model in ('orthographic', 'perspective'):
            for target in ('triangle', 'patch'):
                self.assertIn((model, target, 'lightpath', True), frames)
        for target, size in (('gaussian', 10), ('fractional', 1), ('subpixel', 1)):
            for mode in ('path', 'mlt'):
                key = 'orthographic', target, mode, True
                self.assertIn(key, frames)
                self.assertEqual(scene(*key)[0], size)

    def test_environment_and_light_connections(self):
        frames = list(cases())
        for target in ('sky', 'mixed', 'shift', 'aperture', 'hidden', 'reflected', 'rejected'):
            modes = ('path', 'bdpt', 'mlt') if target == 'rejected' else ('path', 'lightpath')
            for mode in modes:
                key = 'endpoint', target, mode, False
                self.assertIn(key, frames)
                self.assertEqual(scene(*key)[0], 4)
        compare([0, 1, 1, 2] * 4, [0, 1, 1, 2] * 4, 'lightpath')
        for row in ([0, 0, 0, 2], [0, 1, 1, 3], [1, 0, 1, 2]):
            with self.assertRaises(ValueError):
                compare([0, 1, 1, 2] * 4, row * 4, 'lightpath')

    def test_identical_endpoint_errors(self):
        for target, row in [('sky', [1, 1, 1, 1]), ('mixed', [0, 0, 1, 2]),
                            ('shift', [1, 1, 1, 0]), ('hidden', [0, 0, 0, 1])]:
            frame = b''.join(struct.pack('<3f', x, x, x) for x in row * 4)
            case = ('endpoint', target, 'path', False)
            with self.subTest(target=target), patch('check_camera_cli.cases', return_value=[case]), \
                    patch('check_camera_cli.render', return_value=frame):
                with self.assertRaisesRegex(ValueError, f'endpoint/{target}/path'):
                    run('renderer')

    def test_upper_right_crop_rows(self):
        image = signal('finite', spot(10, 3), False)
        self.assertEqual(image, signal('finite', spot(10, 3, crop=True), True))
        for x, y in ((10, 10), (7, 3), (0, 15)):
            with self.assertRaises(ValueError):
                signal('finite', spot(x, y), False)

    def test_sensor_columns(self):
        for model, x in (('equalarea', 10), ('equirectangular', 14)):
            signal(model, spot(x, 5), False)
            with self.assertRaises(ValueError):
                signal(model, spot(24 - x, 5), False)

    def test_lost_energy_or_shifted_splats(self):
        forward = signal('orthographic', spot(10, 3), False)
        for mode in ('bdpt', 'mlt', 'lightpath'):
            compare(forward, forward, mode)
            for bad in (spot(10, 3, 0.25), spot(10, 3, 0), spot(11, 3)):
                with self.assertRaises(ValueError):
                    compare(forward, signal('orthographic', bad, False), mode)

    def test_wrong_mutation_count(self):
        for bad in ([0.], [1 / 1.875], [1.001], [0.5, 0.5]):
            with self.assertRaises(ValueError):
                compare([1.], bad, 'mlt')

    def test_same_wrong_projection_in_both_renderers(self):
        controls = {('perspective', 'patch'): [1.], ('orthographic', 'patch'): [1.],
                    ('finite', 'patch'): [2.25], ('equalarea', 'patch'): [.37290168],
                    ('equirectangular', 'patch'): [.54838283], ('realistic', 'patch'): [.2861]}
        check_projection(controls)
        for model in ('equalarea', 'equirectangular', 'finite', 'realistic'):
            with self.assertRaises(ValueError):
                check_projection(controls | {(model, 'patch'): [1.]})

    def test_camera_errors_reject_missing_location_or_output_changes(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)

            def response(args, **kwargs):
                # A parser failure after opening the output is still incorrect.
                Path(args[-2]).write_bytes(b'')
                return CompletedProcess(args, 1, stderr=b'camera-options.pbrt:3:3: shutterclose')

            for result in (CompletedProcess([], 1, stderr=b'shutterclose'),
                           CompletedProcess([], 1, stderr=b'rejected.pbrt:3:3: shutterclose'),
                           CompletedProcess([], 1, stderr=b'camera-options.pbrt:3:3: other error'),
                           CompletedProcess([], 0, stderr=b'camera-options.pbrt:3:3: shutterclose')):
                with patch('check_film_cli.subprocess.run', return_value=result), self.assertRaises(ValueError):
                    check_camera_errors('renderer', root)
            with patch('check_film_cli.subprocess.run', side_effect=response), self.assertRaises(ValueError):
                check_camera_errors('renderer', root)

    @patch('check_film_cli.render')
    @patch('check_film_cli.subprocess.run')
    def test_transform_diagnostics_and_final_camera(self, run_cli, render_frame):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for column in (2, 3):
                message = f'camera-options.pbrt:3:{column}: Invalid camera transform'.encode()
                run_cli.return_value = CompletedProcess([], 1, stderr=message)
                other_column = 3 if column == 2 else 2
                with self.assertRaises(ValueError):
                    check_camera_transforms('renderer', root, column=other_column)
                run_cli.return_value = CompletedProcess([], -6, stderr=message)
                with self.assertRaises(ValueError):
                    check_camera_transforms('renderer', root, column=column)
                run_cli.return_value = CompletedProcess([], 1, stderr=message)
                render_frame.side_effect = [b'a', b'b']
                with self.assertRaisesRegex(ValueError, 'replaced camera'):
                    check_camera_transforms('renderer', root, column=column)
                render_frame.side_effect = [b'a', b'a', b'a']
                check_camera_transforms('renderer', root, column=column)

    @patch('check_camera_cli.render', side_effect=ValueError('black'))
    def test_first_failure(self, _):
        with self.assertRaisesRegex(ValueError, 'perspective/patch/path: black'):
            run('renderer')


if __name__ == '__main__':
    unittest.main()
