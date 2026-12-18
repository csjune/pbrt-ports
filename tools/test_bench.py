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

    @patch.object(guard, 'p_core_cpus', return_value={0, 1, 4, 5})
    @patch.object(bench, 'execute')
    def test_only_p_cores_in_default_and_compact_runs(self, execute, cores):
        for extra in ([], ['--compact-meshes']):
            with contextlib.redirect_stdout(io.StringIO()) as out:
                bench.main([*self.argv, *extra])
            plan = json.loads(out.getvalue())
            self.assertEqual(plan['cpus'], [0, 1, 4, 5])
            for cmd in plan['commands'].values():
                self.assertEqual(cmd[cmd.index('--nthreads') + 1], '4')
        for ids in ('0,2', '2', '1,1', '-1'):
            with self.subTest(ids=ids), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                bench.main([*self.argv, '--cpus', ids, '--execute'])
        execute.assert_not_called()
        self.assertFalse(self.out.exists())

    @patch.object(guard, 'p_core_cpus', return_value={0, 2, 4})
    @patch.object(bench, 'execute')
    def test_safe_plan(self, execute, cores):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            bench.main([*self.argv, '--cpus', '0,2', '--compact-meshes'])
        plan = json.loads(out.getvalue())
        self.assertEqual(plan['warmups'], 95)
        self.assertEqual(plan['min_runs'], 475)
        for port, cmd in plan['commands'].items():
            self.assertEqual('--compact-meshes' in cmd, port != 'v4')
            self.assertEqual(cmd[cmd.index('--nthreads') + 1], '2')
        self.assertFalse(self.out.exists())
        execute.assert_not_called()
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            bench.main([*self.argv, '--runs', '3'])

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
        args = Mock(scenes=root, out=self.out, runs=5, cpus={0, 1}, resume=False,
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
            args.ll.write_bytes(b'changed')
            with self.assertRaises(ValueError):
                bench.execute(args, binaries)
            args.ll.write_bytes(b'')
            args.cpus = {0}
            with self.assertRaises(ValueError):
                bench.execute(args, binaries)
            args.cpus = {0, 1}
            bench.execute(args, binaries)
            self.assertEqual([c.args[3] for c in run.call_args_list], ['first', 'second', 'second'])
            data = json.loads((self.out / 'results.json').read_text())
            self.assertEqual(list(data['scenes']), list(scenes))

    @patch.object(bench, 'accuracy', return_value={})
    @patch.object(bench, 'check_rgb')
    @patch.object(guard, 'wait_idle')
    def test_balanced_rotation_and_extra_rounds(self, idle, check, accuracy):
        self.out.mkdir()
        args = Mock(out=self.out, scenes=self.out, runs=5)
        sequence = []

        def attempt(probe, record, name, port, scene, spp, out):
            (out / 'pending.exr').write_bytes(header())
            sequence.append(port)
            return dict(wall_s=2 if name == 'hair-c-2' else 1, render_s=1, peak_rss_kib=3)

        with patch.object(bench, 'attempt', attempt), contextlib.redirect_stdout(io.StringIO()):
            stats = bench.scene_run(args, None, None, 'hair', {p: p for p in bench.PORTS})
        self.assertEqual(len(sequence), 5 * (1 + 7))
        for i in range(5):
            self.assertEqual(set(sequence[5 + i:30:5]), set(bench.PORTS))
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

        def render(probe, record, name, port, scene, spp, out):
            nonlocal interrupted
            if not name.endswith('-warm'):
                if len(accepted) == 7 and not interrupted:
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
            self.assertEqual(len(json.loads((self.out / 'accepted/hair.json').read_text())), 7)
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
