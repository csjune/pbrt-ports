"""Linux telemetry and process isolation for the seven-way CPU benchmark."""

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
import os
from pathlib import Path
import re
import select
import signal
import subprocess as sp
import time


HZ = os.sysconf('SC_CLK_TCK')
PAGE_KIB = os.sysconf('SC_PAGE_SIZE') // 1024
P_CORE_MASK = Path('/sys/bus/event_source/devices/cpu_core/cpus')
CPU_ROOT = Path('/sys/devices/system/cpu')
# The sustained-load-tested mask on the reference host, not an assumption
# about CPU numbering. Other machines can explicitly supply their own mask.
OFFICIAL_CPUS = (0, 1, 2, 3, 6, 7)


def p_core_cpus():
    """Online Intel P-core logical CPUs within this process's affinity mask."""
    try:
        mask = P_CORE_MASK.read_text().strip()
    except OSError as exc:
        raise ValueError(f'cannot verify P-core CPUs via {P_CORE_MASK}: {exc}') from exc
    # Linux cpulist syntax, e.g. 0-7,16,18-19. Never assume the first N IDs
    # are P-cores, or silently fall back to all CPUs on missing topology.
    cpus = set()
    for group in mask.split(','):
        match = re.fullmatch(r'(\d+)(?:-(\d+))?', group)
        if not match or (match[2] and int(match[2]) < int(match[1])):
            raise ValueError(f'invalid P-core CPU list: {mask!r}')
        cpus.update(range(int(match[1]), int(match[2] or match[1]) + 1))
    cpus &= os.sched_getaffinity(0)
    if not cpus:
        raise ValueError('no P-core CPUs available in the current affinity mask')
    return cpus


def benchmark_cpus(requested=None):
    """Validate the fixed official mask or an explicit experimental subset."""
    cpus = OFFICIAL_CPUS if requested is None else tuple(requested)
    selected = set(cpus)
    if not selected or len(selected) != len(cpus):
        raise ValueError('require distinct CPU IDs')
    available = p_core_cpus()
    if not selected <= available:
        raise ValueError(f'CPUs {sorted(selected - available)} unavailable or not P-cores; '
                         f'use --cpus to select from {sorted(available)} for a separate run')
    if selected == set(OFFICIAL_CPUS):
        # A P-core mask can contain both SMT siblings. Six logical CPUs are
        # not sufficient for the official protocol unless physically distinct.
        physical = set()
        for cpu in cpus:
            topology = CPU_ROOT / f'cpu{cpu}/topology'
            try:
                package = int((topology / 'physical_package_id').read_text())
                core = int((topology / 'core_id').read_text())
            except (OSError, ValueError) as exc:
                raise ValueError(f'cannot verify topology of CPU {cpu}') from exc
            if min(package, core) < 0 or (package, core) in physical:
                raise ValueError('official benchmarks require six distinct physical P-cores')
            physical.add((package, core))
    return cpus


def profile(*args):
    return sp.check_output(['powerprofilesctl', *args], text=True, timeout=10).strip()


_inhibitor = ContextVar('benchmark_inhibitor', default=None)


@contextmanager
def inhibit_sleep():
    """Require logind's block lock before changing host settings, through rollback."""
    # systemd-inhibit starts cat only after acquiring the lock. Its echo is
    # our readiness handshake. EOF releases it even if Python is SIGKILLed;
    # isolate the helper from terminal signals while we restore the host.
    cmd = ['systemd-inhibit', '--what=idle:sleep', '--mode=block',
           '--who=PBRT Benchmark', '--why=CPU benchmark and profile restoration', '/bin/cat']
    with sp.Popen(cmd, stdin=sp.PIPE, stdout=sp.PIPE, bufsize=0, start_new_session=True) as proc:
        try:
            proc.stdin.write(b'!')
            if not select.select([proc.stdout], [], [], 10)[0] or proc.stdout.read(1) != b'!':
                raise RuntimeError('could not acquire idle/sleep inhibitor')
            token = _inhibitor.set(proc)
            try:
                print('[power] idle/sleep inhibitor acquired', flush=True)
                yield
            finally:
                _inhibitor.reset(token)
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=5)
            except sp.TimeoutExpired:
                proc.kill()
                raise


def check_power():
    inhibitor = _inhibitor.get()
    if inhibitor is not None and inhibitor.poll() is not None:
        raise RuntimeError('lost idle/sleep inhibitor')
    if profile('get') != 'performance':
        raise RuntimeError('power profile is not performance')


@contextmanager
def performance(cpus):
    """Renderers inherit the requested affinity. Always undo our changes."""
    with inhibit_sleep():
        old_cpus = os.sched_getaffinity(0)
        old_power = profile('get')
        if not old_power:
            raise RuntimeError('cannot determine the original power profile')
        try:
            os.sched_setaffinity(0, cpus)
            if os.sched_getaffinity(0) != cpus:
                raise RuntimeError('requested CPUs are not all available')
            if old_power != 'performance':
                profile('set', 'performance')
            check_power()
            yield old_power
        finally:
            os.sched_setaffinity(0, old_cpus)
            if old_power != 'performance':
                profile('set', old_power)
                if profile('get') != old_power:
                    raise RuntimeError('failed to restore power profile')


def read_tasks():
    # No command lines or environment data. Include starttime to detect PID reuse.
    tasks = {}
    for path in Path('/proc').glob('[0-9]*/stat'):
        try:
            fields = path.read_bytes().rsplit(b') ', 1)[1].split()
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue  # short-lived or inaccessible tasks still count in /proc/stat
        key = int(path.parent.name), int(fields[19])
        tasks[key] = ((int(fields[11]) + int(fields[12])) / HZ, int(fields[21]) * PAGE_KIB)
    return tasks


def read_swap():
    counts = {}
    for row in Path('/proc/vmstat').read_text().splitlines():
        name, count = row.split()
        if name in ('pswpin', 'pswpout'):
            counts[name] = int(count)
    return counts['pswpin'] + counts['pswpout']


@dataclass
class Sample:
    at: float
    total: int
    idle: int
    busy: int
    tasks: dict
    swap: int
    throttles: int
    sensors: dict
    suspended_s: float = 0.0


class Probe:
    def __init__(self, cpus):
        self.clocks = [CPU_ROOT / f'cpu{i}/cpufreq/scaling_cur_freq' for i in sorted(cpus)]
        self.throttles = list(CPU_ROOT.glob('cpu[0-9]*/thermal_throttle/*_throttle_count'))
        self.temps = [p for d in Path('/sys/class/hwmon').glob('hwmon*')
                      if (d / 'name').read_text().strip() in {'coretemp', 'k10temp', 'zenpower'}
                      for p in d.glob('temp*_input')]
        if not self.throttles or not self.temps or not self.clocks:
            raise RuntimeError('CPU thermal counters, temperatures and clocks are required')

    def sample(self):
        tasks = read_tasks()
        with open('/proc/stat') as stats:
            cpu = [int(v) for v in stats.readline().split()[1:9]]  # exclude guest time
        at = time.monotonic()
        # BOOTTIME includes suspend, MONOTONIC does not. Wall clock changes
        # (e.g. NTP) must not cause a false rejection.
        suspended = time.clock_gettime(time.CLOCK_BOOTTIME) - at
        total = sum(cpu)
        clocks = [int(p.read_text()) / 1000 for p in self.clocks]
        mem = next(line for line in Path('/proc/meminfo').read_text().splitlines()
                   if line.startswith('MemAvailable:'))
        sensors = dict(max_temp_c=max(int(p.read_text()) for p in self.temps) / 1000,
                       min_mhz=min(clocks), max_mhz=max(clocks),
                       available_kib=int(mem.split()[1]))
        return Sample(at, total, cpu[3], total - cpu[3] - cpu[4], tasks, read_swap(),
                      sum(int(p.read_text()) for p in self.throttles), sensors, suspended)


def interval(before, after, pid=None, final_cpu=None):
    elapsed = after.at - before.at
    ticks = after.total - before.total
    if elapsed <= 0 or ticks <= 0:
        raise RuntimeError('insufficient CPU accounting data')
    idle = (after.idle - before.idle) / ticks
    other = []
    child = 0
    for key, (seconds, rss) in after.tasks.items():
        delta = max(0, seconds - before.tasks.get(key, (0, 0))[0])
        if key[0] == pid:
            child = delta
        elif key[0] != os.getpid():
            other.append((delta, key[0], rss))
    if final_cpu is not None:
        # wait4 includes all renderer threads even after the /proc entry is gone.
        previous = sum(val[0] for key, val in before.tasks.items() if key[0] == pid)
        child = max(0, final_cpu - previous)
    # Also catch short-lived work that was absent from both task snapshots.
    external = max(0, (after.busy - before.busy) / HZ - child)
    visible = sum(item[0] for item in other)
    reasons = []
    # A privileged or forced sleep can still bypass logind. Allow for skew
    # between the two clock reads, not for a suspend across an idle/render window.
    slept = max(0, after.suspended_s - before.suspended_s)
    if slept > 0.1:
        reasons.append('suspend')
    if after.swap != before.swap:
        reasons.append('swap')
    if after.throttles != before.throttles:
        reasons.append('throttle')
    if pid is None:
        if idle < 0.95:
            reasons.append('not idle')
    else:
        # Half of one logical CPU. Bound quantization noise on the last short
        # interval and allow 100 ms skew between host and task accounting.
        budget = 0.5 * max(elapsed, 0.25)
        if visible > budget or external > budget + 0.1:
            reasons.append('external CPU')
    return dict(seconds=elapsed, suspended_s=slept, idle=idle, external_cpu_s=external, visible_cpu_s=visible,
                top_cpu=[dict(pid=p, cpu_s=t, rss_kib=m) for t, p, m in sorted(other, reverse=True)[:5]],
                max_other_rss_kib=max((m for _, _, m in other), default=0),
                swap_pages=after.swap - before.swap, throttled=after.throttles != before.throttles,
                **after.sensors, reasons=reasons)


class StepExpired(Exception):
    """Stop between attempts, never censor a slow measurement."""


def check_deadline(deadline):
    if deadline is not None and time.monotonic() >= deadline:
        raise StepExpired


def wait_idle(probe, record, *, required=60, timeout=300, deadline=None):
    previous = probe.sample()
    start = quiet_since = previous.at
    check_deadline(deadline)
    while previous.at - start < timeout:
        time.sleep(1)
        current = probe.sample()
        stats = interval(previous, current)
        record(stats)
        check_deadline(deadline)
        if stats['reasons']:
            quiet_since = current.at
        if current.at - quiet_since >= required:
            return
        previous = current
    raise RuntimeError('no uninterrupted idle window; stop other workloads first')


def measure(probe, command, cwd, log, timeout=900):
    """Measure process wall time without blocking on renderer output or a polling sleep."""
    check_power()
    previous = probe.sample()
    trace = []
    with log.open('wb') as output:
        start = time.monotonic()
        proc = sp.Popen(command, cwd=cwd, start_new_session=True, stdin=sp.DEVNULL,
                        stdout=output, stderr=sp.STDOUT)
        try:
            with os.fdopen(os.pidfd_open(proc.pid), 'rb', buffering=0) as fd:
                while True:
                    left = start + timeout - time.monotonic()
                    if left <= 0:
                        raise TimeoutError(f'render timed out: {log}')
                    if select.select([fd], [], [], min(left, 1))[0]:
                        end = time.monotonic()
                        break
                    if left <= 1:
                        raise TimeoutError(f'render timed out: {log}')
                    current = probe.sample()
                    trace.append(interval(previous, current, proc.pid))
                    previous = current
            _, status, usage = os.wait4(proc.pid, 0)
            proc.returncode = os.waitstatus_to_exitcode(status)
        finally:
            if proc.returncode is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.wait()
    if proc.returncode:
        raise RuntimeError(f'renderer exited with {proc.returncode}: {log}')
    final = probe.sample()
    if final.total == previous.total:
        # A child can exit just after the last poll, before another kernel
        # tick. This wait is outside the measured interval.
        time.sleep(2 / HZ)
        final = probe.sample()
    last = interval(previous, final, proc.pid, usage.ru_utime + usage.ru_stime)
    trace.append(last)
    check_power()
    return dict(wall_s=end - start, peak_rss_kib=usage.ru_maxrss, trace=trace,
                reasons=sorted({r for item in trace for r in item['reasons']}))
