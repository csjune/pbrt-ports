"""No rendering, host power changes or training: use fake samples and tiny EXR headers."""

import contextlib
import io
import json
from pathlib import Path
import struct
import subprocess as sp
import tempfile
import unittest
from unittest.mock import Mock, patch

if __package__:
    from . import bench, bench_guard as guard
else:
    import bench
    import bench_guard as guard


def header(value=1.0):
    return (b'\x76\x2f\x31\x01\x02\0\0\0other\0int\0\x04\0\0\0xxxx'
            b'renderTimeSeconds\0float\0\x04\0\0\0' + struct.pack('<f', value) + b'\0')


def sample(t, idle=0, tasks=None, swap=0, throttles=0):
    return guard.Sample(t, 4 * guard.HZ * t, idle, 4 * guard.HZ * t - idle,
                        tasks or {}, swap, throttles, {})


class GuardTest(unittest.TestCase):
    def test_cpu_and_kernel_events(self):
        for pid, cpu, reason in [(42, 4, []), (42, 3, ['external CPU'])]:
            # Second case: a short-lived task is no longer in /proc.
            stats = guard.interval(sample(0), sample(1), pid, cpu)
            self.assertEqual(stats['reasons'], reason)
        busy = sample(1, tasks={(42, 19): (4, 8), (43, 17): (1, 64)})
        stats = guard.interval(sample(0, tasks={(43, 2): (15, 64)}), busy, 42)
        self.assertEqual(stats['top_cpu'][0]['pid'], 43)
        self.assertEqual(stats['reasons'], ['external CPU'])  # reused PID
        stats = guard.interval(busy, sample(2, swap=2, throttles=1), 42, 8)
        self.assertEqual(stats['reasons'], ['swap', 'throttle'])

    @patch.object(guard.time, 'sleep')
    def test_idle_must_be_consecutive_and_bounded(self, sleep):
        probe = Mock()
        probe.sample.side_effect = [sample(t, 4 * guard.HZ * i) for t, i in
                                    enumerate([0, 1, 1, 2, 3])]
        recorded = []
        guard.wait_idle(probe, recorded.append, required=2, timeout=5)
        self.assertEqual(len(recorded), 4)
        probe.sample.side_effect = [sample(t) for t in range(3)]
        with self.assertRaises(RuntimeError):
            guard.wait_idle(probe, recorded.append, required=2, timeout=2)

    @patch.object(guard.time, 'sleep')
    def test_idle_wait_respects_step_budget(self, sleep):
        probe = Mock()
        probe.sample.side_effect = [sample(0), sample(1)]
        with patch.object(guard.time, 'monotonic', side_effect=[59, 60]), self.assertRaises(guard.StepExpired):
            guard.wait_idle(probe, Mock(), deadline=60)
        sleep.assert_called_once()

    @patch.object(guard.time, 'sleep')
    def test_suspend_invalidates_render_and_restarts_idle(self, sleep):
        samples = [sample(i, i * 4 * guard.HZ) for i in range(5)]
        for item in samples[2:]:
            item.suspended_s = 8234.5
        self.assertEqual(guard.interval(*samples[1:3], pid=42)['reasons'], ['suspend'])
        self.assertFalse(guard.interval(*samples[2:4], pid=42)['reasons'])
        probe = Mock()
        probe.sample.side_effect = samples
        log = []
        guard.wait_idle(probe, log.append, required=2, timeout=5)
        self.assertEqual([item['reasons'] for item in log], [[], ['suspend'], [], []])
        self.assertEqual(log[1]['suspended_s'], 8234.5)

    @patch.object(guard, 'profile')
    @patch.object(guard.select, 'select')
    @patch.object(guard.sp, 'Popen')
    def test_inhibitor_must_be_ready_before_power_changes(self, popen, select, profile):
        proc = popen.return_value.__enter__.return_value
        for ready in [[], [proc.stdout]]:
            select.return_value = (ready, [], [])
            proc.stdout.read.return_value = b''
            with self.assertRaisesRegex(RuntimeError, 'inhibitor'), guard.performance({1}):
                self.fail('unprotected execution')
            proc.stdin.close.assert_called()
            proc.wait.assert_called()
            profile.assert_not_called()
        self.assertIn('--what=idle:sleep', popen.call_args.args[0])
        self.assertIn('--mode=block', popen.call_args.args[0])

    @patch.object(guard, 'profile', return_value='performance')
    @patch.object(guard.select, 'select', return_value=([1], [], []))
    @patch.object(guard.sp, 'Popen')
    def test_inhibitor_loss_and_cleanup(self, popen, select, profile):
        proc = popen.return_value.__enter__.return_value
        proc.stdout.read.return_value = b'!'
        proc.poll.side_effect = [None, 1]
        with self.assertRaisesRegex(RuntimeError, 'lost'), guard.inhibit_sleep():
            guard.check_power()
            proc.stdin.close.assert_not_called()
            guard.check_power()
        proc.stdin.close.assert_called_once()
        proc.wait.assert_called_once()
        guard.check_power()  # no stale helper outside the guard

    @patch.object(guard, 'inhibit_sleep', contextlib.nullcontext)
    @patch.object(guard.os, 'sched_getaffinity', side_effect=[{0, 1}, {1}])
    @patch.object(guard.os, 'sched_setaffinity')
    @patch.object(guard, 'profile', side_effect=['balanced', '', 'performance', '', 'balanced'])
    def test_restore_on_interrupt(self, profile, setmask, getmask):
        with self.assertRaises(KeyboardInterrupt), guard.performance({1}):
            raise KeyboardInterrupt
        self.assertEqual(setmask.call_args.args, (0, {0, 1}))
        self.assertEqual(profile.call_args_list[-2].args, ('set', 'balanced'))

    @patch.object(guard, 'check_power')
    def test_wait_and_timeout_quiet_child(self, power):
        # Exercise pidfd/wait4 and cleanup with no renderer or real sensors.
        probe = Mock()
        probe.sample.side_effect = [sample(0), sample(1, 4 * guard.HZ), sample(2)]
        with tempfile.TemporaryDirectory() as d:
            log = Path(d) / 'out'
            result = guard.measure(probe, ['/bin/true'], d, log)
            self.assertFalse(result['reasons'])
            self.assertGreater(result['peak_rss_kib'], 0)
            with self.assertRaises(TimeoutError):
                guard.measure(probe, ['/bin/sleep', '30'],
                              d, log, timeout=0.05)


class BenchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name) / 'out'
        # A developer may have real cooling configured. Never touch it from tests.
        self.enterContext(patch.object(bench.cooling, 'CONFIG', self.out.parent / 'cooling.json'))
        self.enterContext(patch.object(bench.cooling, 'PENDING', self.out.parent / 'restore.json'))
        self.argv = ['--scenes', tmp.name, '--out', str(self.out)]
        for port in bench.PORTS:
            self.argv.extend(['--' + port, port])

    def test_p_core_selection(self):
        mask = self.out.parent / 'cpus'
        mask.write_text('0-3,8,10-11\n')
        with (patch.object(guard, 'P_CORE_MASK', mask),
              patch.object(guard.os, 'sched_getaffinity', return_value={1, 2, 4, 8, 11})):
            self.assertEqual(guard.p_core_cpus(), {1, 2, 8, 11})
            mask.write_text('5-7')
            with self.assertRaises(ValueError):
                guard.p_core_cpus()
            mask.write_text('3-1')
            with self.assertRaises(ValueError):
                guard.p_core_cpus()
            mask.unlink()
            with self.assertRaises(ValueError):
                guard.p_core_cpus()

    def official_topology(self):
        root = self.out.parent / 'cpu'
        self.enterContext(patch.object(guard, 'CPU_ROOT', root))
        for i in range(8):
            path = root / f'cpu{i}/topology'
            path.mkdir(parents=True)
            (path / 'physical_package_id').write_text('0')
            (path / 'core_id').write_text(str(i * 4))
        return root

    @patch.object(guard, 'p_core_cpus', return_value=set(range(8)))
    @patch.object(bench, 'execute')
    def test_p_cores_and_mesh_flags_in_all_modes(self, execute, cores):
        self.official_topology()
        on, off = '--compact-meshes', '--no-compact-meshes'
        for extra, expected in (([], on), ([on], on), ([off], off), ([off, on], on), ([on, off], off)):
            with contextlib.redirect_stdout(io.StringIO()) as out:
                bench.main([*self.argv, *extra])
            plan = json.loads(out.getvalue())
            self.assertEqual(plan['cpus'], [0, 1, 2, 3, 6, 7])
            self.assertEqual(set(plan['commands']), set(bench.PORTS))
            for port, cmd in plan['commands'].items():
                self.assertEqual(cmd[cmd.index('--nthreads') + 1], '6')
                flags = [arg for arg in cmd if arg in (on, off)]
                self.assertEqual(flags, [] if port == 'v4' else [expected])
        for ids in ('0,8', '8', '1,1', '-1', '0,'):
            with self.subTest(ids=ids), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                bench.main([*self.argv, '--cpus', ids, '--execute'])
        execute.assert_not_called()
        self.assertFalse(self.out.exists())

    @patch.object(guard, 'p_core_cpus')
    @patch.object(bench, 'execute')
    def test_official_mask_fails_closed(self, execute, available):
        root = self.official_topology()
        # Do not silently fill in CPU 7 with a different available P-core.
        available.return_value = set(range(7))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            bench.main([*self.argv, '--execute'])
        available.return_value = {0, 1, 2, 3, 6, 7}  # systemd-restricted worker
        self.assertEqual(guard.benchmark_cpus(), (0, 1, 2, 3, 6, 7))
        core = root / 'cpu7/topology/core_id'
        for value in ('24', '-1', 'invalid', None):
            if value is None:
                core.unlink()
            else:
                core.write_text(value)
            with self.subTest(value=value), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                bench.main([*self.argv, '--execute'])
        execute.assert_not_called()
        self.assertFalse(self.out.exists())

    @patch.object(guard, 'p_core_cpus', return_value={0, 2, 4})
    @patch.object(bench, 'execute')
    def test_safe_plan(self, execute, cores):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            bench.main([*self.argv, '--cpus', '0,2', '--compact-meshes'])
        plan = json.loads(out.getvalue())
        self.assertEqual(set(plan['commands']), {'v4', 'v4o', 'cpp', 'cs', 'c', 'll', 'zig'})
        self.assertEqual(plan['warmups'], 133)
        self.assertEqual(plan['min_runs'], 665)
        for port, cmd in plan['commands'].items():
            self.assertEqual('--compact-meshes' in cmd, port != 'v4')
            self.assertEqual(cmd[cmd.index('--nthreads') + 1], '2')
        self.assertFalse(self.out.exists())
        execute.assert_not_called()
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            bench.main([*self.argv, '--runs', '3'])

    @patch.object(guard, 'p_core_cpus', return_value={1})
    @patch.object(bench, 'execute')
    def test_step_plan_is_read_only(self, execute, cores):
        def plan(*extra):
            with contextlib.redirect_stdout(io.StringIO()) as out:
                bench.main([*self.argv, '--cpus', '1', '--step', *extra])
            return json.loads(out.getvalue())

        start = plan()
        self.assertEqual(start['step_minutes'], 10)
        self.assertEqual(start['next_step'], dict(scene='pavilion-day', round=1, target=5,
                                                  warmups=7, remaining=list(bench.PORTS)))
        self.assertFalse(self.out.exists())
        (self.out / 'accepted').mkdir(parents=True)
        bench.save_json(self.out / 'results.json', {'scenes': {'pavilion-day': {}}})
        bench.save_json(self.out / 'accepted/pavilion-night.json', {'pavilion-night-v4-0': {}})
        resume = plan('4', '--resume')
        self.assertEqual(resume['step_minutes'], 4)
        self.assertEqual(resume['next_step'], dict(scene='pavilion-night', round=1, target=5,
                                                   warmups=7, remaining=list(bench.PORTS[1:])))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            plan('1', '--execute')
        execute.assert_not_called()

    def test_exr_header_and_nonfinite_rgb(self):
        self.out.write_bytes(header(2.75))
        self.assertEqual(bench.render_time(self.out), 2.75)
        self.out.write_bytes(header(float('nan')))
        with self.assertRaises(ValueError):
            bench.render_time(self.out)
        info = ''.join(f'  {c}: min 0 max 1 avg 1 (0 infinite, 0 not-a-number)\n' for c in 'BGR')
        with patch.object(sp, 'check_output', side_effect=[info, '', info.replace('0 not', '1 not')]):
            bench.check_rgb('imgtool', self.out)
            for _ in range(2):
                with self.assertRaises(ValueError):
                    bench.check_rgb('imgtool', self.out)

    def test_diff_distinguishes_errors_from_differences(self):
        with patch.object(sp, 'run', side_effect=[
                sp.CompletedProcess([], 1, 'avg = 2 / 1 (\x1b[1m100% delta\x1b[0m), MAE = 1', ''),
                sp.CompletedProcess([], 0, '', ''), sp.CompletedProcess([], 1, '', 'error')]):
            diff = bench.accuracy('imgtool', 'ref', 'image')
            self.assertEqual(diff, {'MAE': 1, 'FLIP': 0, 'avg_delta': 100})
            with self.assertRaises(ValueError):
                bench.accuracy('imgtool', 'ref', 'image')

    @patch.object(guard, 'wait_idle')
    def test_reject_and_retry(self, idle):
        self.out.mkdir()
        records = []

        def measure(*args):
            (self.out / 'pending.exr').write_bytes(header())
            return {'reasons': ['swap'] if not records else [], 'wall_s': 2 if records else 99}

        with patch.object(guard, 'measure', measure), contextlib.redirect_stdout(io.StringIO()):
            result = bench.attempt(None, records.append, 'll', [], self.out, 4, self.out)
        self.assertEqual(result['wall_s'], 2)
        self.assertEqual([r['retry'] for r in records], [0, 1])
        idle.assert_called_once()

    def test_checkpoint_requires_matching_inputs(self):
        root = self.out.parent
        args = Mock(scenes=root, out=self.out, runs=5, cpus={0, 1}, resume=False, step=None,
                    imgtool=root / 'imgtool')
        args.imgtool.touch()
        binaries = {}
        for port in bench.PORTS:
            setattr(args, port, root / port)
            getattr(args, port).touch()
            binaries[port] = [str(root / port)]
        scenes = {'first': ('a.pbrt', 4), 'second': ('b.pbrt', 2)}
        for rel, _ in scenes.values():
            (root / rel).touch()
        with (patch.object(bench, 'SCENES', scenes), patch.object(guard, 'Probe'),
              patch.object(guard, 'performance', return_value=contextlib.nullcontext('test')),
              patch.object(bench, 'scene_run', side_effect=[{}, KeyboardInterrupt, {}]) as run,
              contextlib.redirect_stdout(io.StringIO())):
            with self.assertRaises(KeyboardInterrupt):
                bench.execute(args, binaries)
            args.resume = True
            for path in (args.ll, args.cpp, args.zig):
                path.write_bytes(b'changed')
                with self.assertRaises(ValueError):
                    bench.execute(args, binaries)
                path.write_bytes(b'')
            args.cpus = {0}
            with self.assertRaises(ValueError):
                bench.execute(args, binaries)
            args.cpus = {0, 1}
            bench.execute(args, binaries)
            self.assertEqual([c.args[3] for c in run.call_args_list], ['first', 'second', 'second'])
            data = json.loads((self.out / 'results.json').read_text())
            self.assertEqual(list(data['scenes']), list(scenes))

    def test_one_round_steps_with_deadlines_extension_and_validation_only_resume(self):
        scenes = {'first': ('a.pbrt', 4), 'second': ('b.pbrt', 2)}
        args = Mock(scenes=self.out, out=self.out, cpus={0}, resume=False, runs=5, step=10)
        binaries = {p: [p] for p in bench.PORTS}
        measured = []
        profiles = []

        @contextlib.contextmanager
        def power(cpus):
            profiles.append('performance')
            try:
                yield 'balanced'
            finally:
                profiles.append('restored')

        def measure(probe, cmd, cwd, log):
            (self.out / 'pending.exr').write_bytes(header())
            if cmd[cmd.index('--spp') + 1] != '1':
                measured.append(cmd[0])
                # A slow valid sample crosses the budget mid-round, then later
                # between the last render of the scene and its validation.
                if len(measured) in (2, 7 * len(bench.PORTS)):
                    clock.return_value += 601
            return dict(wall_s=2 if log.stem == 'first-ll-3-0' else 1, peak_rss_kib=3, reasons=[])

        def step():
            bench.execute(args, binaries)
            self.assertEqual(profiles[-2:], ['performance', 'restored'])
            args.resume = True
            return bench.step_plan(self.out, args.runs)

        with (patch.object(bench, 'SCENES', scenes), patch.object(bench, 'manifest', return_value={}),
              patch.object(bench.time, 'monotonic', return_value=0) as clock,
              patch.object(guard, 'performance', power), patch.object(guard, 'Probe'),
              patch.object(guard, 'wait_idle') as idle, patch.object(guard, 'measure', measure),
              patch.object(bench, 'check_rgb') as rgb, patch.object(bench, 'accuracy', return_value={}) as diff,
              contextlib.redirect_stdout(io.StringIO())):
            self.assertEqual(step()['remaining'], list(bench.PORTS[2:]))
            for i in range(1, 7):
                work = step()
                self.assertEqual(work['round'], i + 1)
                self.assertEqual(work['remaining'], list(bench.order(i)))
                self.assertEqual(work['target'], 5 if i < 5 else 7)
            self.assertEqual(step()['remaining'], [])
            rgb.assert_not_called()
            self.assertFalse(json.loads((self.out / 'results.json').read_text())['scenes'])
            self.assertEqual(step()['scene'], 'second')  # validate only, no extra warmup or render
            self.assertEqual(idle.call_count, 8)
            self.assertEqual(measured, [p for i in range(7) for p in bench.order(i)])
            for i in range(5):
                work = step()
            self.assertIsNone(work)
            self.assertEqual(measured[7 * len(bench.PORTS):], [p for i in range(5) for p in bench.order(i)])
            self.assertEqual(rgb.call_count, 14)
            self.assertEqual(diff.call_count, 12)
            self.assertEqual(len(profiles), 2 * 14)
            self.assertIsNone(step())
            self.assertEqual(len(profiles), 2 * 14)  # finished: no further profile change

    @patch.object(bench, 'accuracy', return_value={})
    @patch.object(bench, 'check_rgb')
    @patch.object(guard, 'wait_idle')
    def test_balanced_rotation_and_extra_rounds(self, idle, check, accuracy):
        self.out.mkdir()
        args = Mock(out=self.out, scenes=self.out, runs=5)
        sequence = []

        def attempt(probe, record, name, port, scene, spp, out, *, deadline=None, check_cooling=None):
            (out / 'pending.exr').write_bytes(header())
            sequence.append(port)
            return dict(wall_s=2 if name == 'hair-c-2' else 1, render_s=1, peak_rss_kib=3)

        with patch.object(bench, 'attempt', attempt), contextlib.redirect_stdout(io.StringIO()):
            stats = bench.scene_run(args, None, None, 'hair', {p: p for p in bench.PORTS})
        n = len(bench.PORTS)
        self.assertEqual(len(sequence), n * (1 + 7))
        for i in range(n):
            self.assertEqual(set(sequence[n + i::n]), set(bench.PORTS))
        for port in bench.PORTS:
            self.assertEqual(len(stats[port]['wall_s']['samples']), 7)
        self.assertGreater(stats['c']['wall_s']['cv'], 0.03)
        self.assertEqual(stats['c']['wall_s']['median'], 1)

    @patch.object(bench, 'accuracy', return_value={})
    @patch.object(bench, 'check_rgb')
    @patch.object(guard, 'wait_idle')
    def test_resume_partial_round_without_recounting_or_timing_warmups(self, idle, check, diff):
        self.out.mkdir()
        args = Mock(out=self.out, scenes=self.out, runs=5)
        binaries = {p: p for p in bench.PORTS}
        accepted = []
        interrupted = False

        def render(probe, record, name, port, scene, spp, out, *, deadline=None, check_cooling=None):
            nonlocal interrupted
            if not name.endswith('-warm'):
                if len(accepted) == len(bench.PORTS) + 2 and not interrupted:
                    interrupted = True
                    (out / 'pending.exr').write_bytes(b'incomplete')
                    raise KeyboardInterrupt
                accepted.append(name)
            (out / 'pending.exr').write_bytes(header())
            return dict(wall_s=10 if name.endswith('-warm') else 1, render_s=1, peak_rss_kib=3)

        def run():
            return bench.scene_run(args, None, None, 'hair', binaries)

        with patch.object(bench, 'attempt', render), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(KeyboardInterrupt):
                run()
            self.assertEqual(len(json.loads((self.out / 'accepted/hair.json').read_text())),
                             len(bench.PORTS) + 2)
            stats = run()
            self.assertEqual(stats['cs']['wall_s']['samples'], [1] * 5)
            self.assertEqual(stats, run())  # interrupted after rendering but before validation
            self.assertEqual(idle.call_count, 2)
            self.assertEqual(accepted, [f'hair-{p}-{i}' for i in range(5) for p in bench.order(i)])
            (self.out / 'accepted/hair-v4-0.exr').write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'changed checkpoint image'):
                run()


if __name__ == '__main__':
    unittest.main()
