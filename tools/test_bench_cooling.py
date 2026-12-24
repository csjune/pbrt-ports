"""Test the OpenLinkHub transaction without any real controller, power or render calls."""

import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

if __package__:
    from . import bench, bench_cooling as cooling
else:
    import bench
    import bench_cooling as cooling


class CoolingTest(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(cooling, 'CONFIG', root / 'config.json'))
        self.enterContext(patch.object(cooling, 'PENDING', root / 'state' / 'restore.json'))
        self.sleep = self.enterContext(patch.object(cooling.time, 'sleep'))
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))
        self.http = self.enterContext(patch.object(cooling, 'HTTPConnection')).return_value
        self.http.request.side_effect = self.request
        self.config = dict(deviceId='FakeCore', channelIds=[0, 1, 2])
        cooling.CONFIG.write_text(json.dumps(self.config))
        self.previous = ['Normal', 'Quiet', 'Benchmark', 'Liquid']  # last one not enrolled
        self.active = self.previous.copy()
        self.profiles = {name: {} for name in self.active}
        self.profiles['Benchmark'] = dict(zeroRpm=False, profiles=[dict(min=0, max=200, fans=100, pump=100)])
        self.writes = []
        self.missing = None
        self.offline = False

    def request(self, method, path, body=None, headers=None):
        if self.offline:
            raise ConnectionRefusedError
        if method == 'GET' and path == '/api/temperatures/':
            result = dict(data=self.profiles, status=0)
        elif method == 'GET' and path == '/api/devices/FakeCore':
            channels = {str(i): dict(channelId=i, HasSpeed=True, profile=v)
                        for i, v in enumerate(self.active) if i != self.missing}
            result = dict(device=dict(serial='FakeCore', devices=channels), status=0)
        else:
            self.assertEqual((method, path), ('POST', '/api/speed'))
            data = json.loads(body)
            self.assertEqual(data['deviceId'], 'FakeCore')
            key, name = data['channelId'], data['profile']
            self.assertIn(key, (0, 1))  # never write to preselected or unlisted channels
            self.assertTrue(cooling.PENDING.exists())
            self.writes.append((key, name))
            self.active[key] = name
            result = dict(status=1)
        response = self.http.getresponse.return_value
        response.status = 200
        response.read.return_value = json.dumps(dict(code=200, **result)).encode()

    def test_plans_or_validation_only_never_contact_controller(self):
        argv = ['--scenes', '.', '--out', '.', '--cpus', '0', '--step']
        for port in bench.PORTS:
            argv.extend(['--' + port, port])
        with patch.object(bench.guard, 'p_core_cpus', return_value={0}):
            bench.main(argv)
        with cooling.benchmark(cooling.configuration()):
            pass
        cooling.CONFIG.unlink()
        with cooling.benchmark(cooling.configuration()) as check:
            self.assertIsNone(check)
        self.http.request.assert_not_called()
        self.assertFalse(cooling.PENDING.exists())

    def test_restore_per_channel_on_each_exit(self):
        for exc in (None, KeyboardInterrupt, SystemExit, bench.guard.StepExpired, RuntimeError):
            with self.subTest(exc=exc):
                self.writes.clear()
                with self.assertRaises(exc) if exc else contextlib.nullcontext():
                    with cooling.benchmark(self.config) as check:
                        check()
                        check()
                        self.assertEqual(self.active, ['Benchmark'] * 3 + ['Liquid'])
                        self.assertEqual(cooling.PENDING.stat().st_mode & 0o777, 0o600)
                        if exc:
                            raise exc
                self.assertEqual(self.active, self.previous)
                self.assertEqual(self.writes, [(0, 'Benchmark'), (1, 'Benchmark'), (0, 'Normal'), (1, 'Quiet')])
                self.assertFalse(cooling.PENDING.exists())

    def test_no_write_without_safe_profile_and_snapshot(self):
        self.profiles['Quiet']['Hidden'] = True
        with self.assertRaisesRegex(RuntimeError, 'safely restore'), cooling.benchmark(self.config) as check:
            check()
        self.profiles['Quiet']['Hidden'] = False
        self.profiles['Benchmark']['profiles'][0]['pump'] = 70
        with self.assertRaisesRegex(RuntimeError, '100%'), cooling.benchmark(self.config) as check:
            check()
        self.profiles.pop('Benchmark')
        with self.assertRaisesRegex(RuntimeError, 'missing'), cooling.benchmark(self.config) as check:
            check()
        self.assertEqual(self.writes, [])

    def test_post_failure_or_lost_reply_rolls_back_even_on_entry(self):
        for lost in (False, True):
            def fail_second(*args):
                self.request(*args)
                if self.writes[-1:] == [(1, 'Benchmark')] and args[0] == 'POST':
                    if lost:
                        raise TimeoutError  # applied before the response was lost
                    self.active[1] = 'Quiet'
                    self.http.getresponse.return_value.read.return_value = b'{"code":200,"status":0}'

            self.http.request.side_effect = fail_second
            with self.assertRaises(TimeoutError if lost else RuntimeError), cooling.benchmark(self.config) as check:
                check()
            self.assertEqual(self.active, self.previous)
            self.assertFalse(cooling.PENDING.exists())

    def test_restore_retry_and_preserve_safety_override(self):
        def transient(*args):
            if args[0] == 'POST' and json.loads(args[2])['profile'] == 'Normal':
                self.http.request.side_effect = self.request
                raise ConnectionResetError
            self.request(*args)

        self.http.request.side_effect = transient
        with cooling.benchmark(self.config) as check:
            check()
        self.assertEqual(self.active, self.previous)
        self.assertEqual(self.writes[-2:], [(1, 'Quiet'), (0, 'Normal')])
        with self.assertRaisesRegex(RuntimeError, 'external'), cooling.benchmark(self.config) as check:
            check()
            self.active[0] = 'aioCriticalTemperature'
            check()
        self.assertEqual(self.active, ['aioCriticalTemperature', *self.previous[1:]])

    def test_resume_waits_for_usb_rediscovery(self):
        # The HTTP server comes back before the controller and then its fans.
        elapsed = 0

        def advance(seconds):
            nonlocal elapsed
            elapsed += seconds

        def rediscover(*args):
            self.assertTrue(cooling.PENDING.exists())
            if elapsed < 2:
                raise ConnectionRefusedError
            if elapsed < 10:
                response = self.http.getresponse.return_value
                response.status = 200
                response.read.return_value = b'{"code":200,"status":0}'
                return
            self.missing = 1 if elapsed < 30 else None
            self.request(*args)

        self.sleep.side_effect = advance
        with cooling.benchmark(self.config) as check:
            check()
            self.http.request.side_effect = rediscover
        self.assertEqual(elapsed, 30)
        self.assertEqual(self.writes[2:], [(0, 'Normal'), (1, 'Quiet')])
        self.assertEqual(self.active, self.previous)
        self.assertFalse(cooling.PENDING.exists())

    def test_missing_channel_does_not_prevent_other_restores(self):
        self.missing = 1
        with self.assertRaisesRegex(RuntimeError, 'invalid speed'), cooling.benchmark(self.config) as check:
            check()
        self.assertFalse(self.writes)
        self.missing = None
        with self.assertRaisesRegex(RuntimeError, 'restore incomplete'), cooling.benchmark(self.config) as check:
            check()
            self.missing = 1
        self.assertEqual(self.active[:2], ['Normal', 'Benchmark'])
        self.missing = None
        # The next run must recover the old snapshot before taking its own.
        with cooling.benchmark(self.config) as check:
            check()
        self.assertEqual(self.active, self.previous)
        self.assertFalse(cooling.PENDING.exists())

    def test_already_selected_needs_no_writes(self):
        self.active[:3] = ['Benchmark'] * 3
        with cooling.benchmark(self.config) as check:
            check()
        self.assertEqual(self.writes, [])
        self.assertFalse(cooling.PENDING.exists())

    def test_failed_restore_is_recoverable(self):
        with self.assertRaisesRegex(RuntimeError, 'restore incomplete'), cooling.benchmark(self.config) as check:
            check()
            self.offline = True
        self.assertTrue(cooling.PENDING.exists())
        self.assertAlmostEqual(sum(c.args[0] for c in self.sleep.call_args_list), 60)
        self.offline = False
        with self.assertRaisesRegex(RuntimeError, 'configuration changed'):
            cooling.restore(dict(self.config, deviceId='AnotherCore'))
        cooling.restore(self.config)
        self.assertEqual(self.active, self.previous)
        self.assertFalse(cooling.PENDING.exists())

    def test_step_applies_before_idle_and_unwinds_on_interruption(self):
        args = Mock(scenes=cooling.CONFIG.parent, out=cooling.CONFIG.parent / 'out', cpus={0},
                    resume=False, runs=5, step=10)
        def check_active(*args, **kwargs):
            self.assertEqual(self.active[:3], ['Benchmark'] * 3)

        def interrupt(*args):
            check_active()
            raise KeyboardInterrupt

        with (patch.object(bench, 'manifest', side_effect=lambda *args: {}),
              patch.object(bench.guard, 'Probe'),
              patch.object(bench.guard, 'performance', return_value=contextlib.nullcontext('test')),
              patch.object(bench.guard, 'wait_idle', side_effect=check_active) as idle,
              patch.object(bench.guard, 'measure', side_effect=interrupt) as measure):
            with self.assertRaises(KeyboardInterrupt):
                bench.execute(args, {p: [p] for p in bench.PORTS})
            idle.assert_called_once()
            measure.assert_called_once()
            self.assertEqual(self.active, self.previous)
            args.resume = True
            cooling.CONFIG.unlink()
            with self.assertRaisesRegex(ValueError, 'cooling'):
                bench.execute(args, {})
            measure.assert_called_once()


if __name__ == '__main__':
    unittest.main()
