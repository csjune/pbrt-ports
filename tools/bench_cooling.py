"""Optional, host-local OpenLinkHub cooling for guarded CPU measurements."""

from contextlib import contextmanager
import hashlib
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import signal
import socket
import sys
import time


BENCHMARK_LOCK = '\0pbrt-ports-cpu-benchmark'
PROFILE = 'Benchmark'
# The API can be up before USB discovery completes after a system resume.
# Try immediately, then back off for a minute. Bound even a slow API by
# checking the deadline between passes, not between individual channels.
RESTORE_DELAYS = (0, 0.5, 1.5, 3, 5, 10, 10, 10, 10, 10)
CONFIG = Path.home() / '.config/pbrt-ports/openlinkhub.json'
PENDING = Path.home() / '.local/state/pbrt-ports/restore-cooling.json'


def configuration():
    """Only control explicitly enrolled hardware. Never discover arbitrary fans."""
    try:
        settings = json.loads(CONFIG.read_text())
    except FileNotFoundError:
        if PENDING.exists():
            raise RuntimeError(f'OpenLinkHub restore pending; missing {CONFIG}')
        return None
    device = settings['deviceId']
    channels = settings['channelIds']
    if (not isinstance(device, str) or not device.isascii() or not device.isalnum() or
            not isinstance(channels, list) or not channels or
            any(type(i) is not int or i < 0 for i in channels) or len(set(channels)) != len(channels)):
        raise ValueError(f'invalid OpenLinkHub device or channels in {CONFIG}')
    return dict(deviceId=device, channelIds=sorted(channels))


def manifest(settings):
    """Distinguish cooling conditions on resume without publishing a serial number."""
    return dict(profile=PROFILE, channelIds=settings['channelIds'],
                controller_sha256=hashlib.sha256(settings['deviceId'].encode()).hexdigest())


def request(path, payload=None):
    # Do not follow redirects, honor proxies or accept remote control endpoints.
    conn = HTTPConnection('127.0.0.1', 27003, timeout=2)
    try:
        if payload is None:
            conn.request('GET', path)
        else:
            conn.request('POST', path, json.dumps(payload), {'Content-Type': 'application/json'})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f'OpenLinkHub HTTP {response.status}')
        data = json.load(response)
        # List and device GETs return status 0 even on success in OpenLinkHub 0.9.7.
        if not isinstance(data, dict) or data.get('code') != 200 or (
                payload is not None and data.get('status') != 1):
            raise RuntimeError('OpenLinkHub rejected the request')
        return data
    finally:
        conn.close()


def assignments(settings, *, partial=False):
    device = settings['deviceId']
    hub = request('/api/devices/' + device).get('device')
    if (not isinstance(hub, dict) or hub.get('serial') != device or hub.get('Exit') or
            not isinstance(hub.get('devices'), dict)):
        raise RuntimeError('OpenLinkHub controller unavailable or changed')
    result = {}
    for number in settings['channelIds']:
        key = str(number)
        channel = hub['devices'].get(key)
        if (not isinstance(channel, dict) or channel.get('channelId') != number or
                channel.get('HasSpeed') is not True or channel.get('IsTemperatureProbe') or not channel.get('profile')):
            if partial:  # A missing fan must not prevent restoring the pump or other fans.
                continue
            raise RuntimeError(f'OpenLinkHub: invalid speed channel {key}')
        result[key] = channel['profile']
    return result


def snapshot(settings):
    profiles = request('/api/temperatures/')['data']
    if PROFILE not in profiles:
        raise RuntimeError('OpenLinkHub: missing Benchmark profile')
    target = profiles[PROFILE]
    rows = target['profiles']
    if (target['zeroRpm'] is not False or target.get('Hidden') or len(rows) != 1 or
            rows[0]['min'] != 0 or rows[0]['max'] < 100 or
            rows[0]['fans'] != 100 or rows[0]['pump'] != 100):
        raise RuntimeError('Benchmark must be a fixed 100% fan/pump profile without Zero RPM')
    previous = assignments(settings)
    for key, name in previous.items():
        if name not in profiles or profiles[name].get('Hidden'):
            raise RuntimeError(f'OpenLinkHub: cannot safely restore channel {key}')
    return previous


@contextmanager
def defer_stop():
    # Finish an in-flight POST before rollback, and do not let a second
    # stop signal interrupt the rollback of the first one.
    blocked = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM, signal.SIGHUP})
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, blocked)


def assign(settings, key, name):
    with defer_stop():
        request('/api/speed', dict(deviceId=settings['deviceId'], channelId=int(key), profile=name))


def restore(settings):
    """Also handles lost POST responses, partial application and interrupted cleanup."""
    if not PENDING.exists():
        return
    saved = json.loads(PENDING.read_text())
    if not settings or saved['settings'] != settings:
        raise RuntimeError(f'OpenLinkHub configuration changed; inspect {PENDING}')
    previous = saved['previous']
    if set(previous) != {str(i) for i in settings['channelIds']}:
        raise RuntimeError(f'invalid channel snapshot: {PENDING}')
    with defer_stop():
        deadline = time.monotonic() + sum(RESTORE_DELAYS)
        for delay in RESTORE_DELAYS:
            if delay:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                wait = min(delay, remaining)
                print(f'[cooling] restore pending, retrying in {wait:g}s', flush=True)
                time.sleep(wait)
            try:
                current = assignments(settings, partial=True)
                for key, name in previous.items():
                    if current.get(key) == PROFILE and name != PROFILE:
                        try:
                            assign(settings, key, name)
                        except (OSError, HTTPException, ValueError, RuntimeError):
                            pass  # Continue restoring other channels; verify by reading back.
                after = assignments(settings, partial=True)
                if len(after) != len(previous):
                    continue
            except (OSError, HTTPException, ValueError, RuntimeError, KeyError):
                continue
            # Do not overwrite a manual change or a controller safety override.
            if not any(after[k] == PROFILE and v != PROFILE for k, v in previous.items()):
                PENDING.unlink()
                if after != previous:
                    raise RuntimeError('OpenLinkHub: preserved external channel changes during restore')
                print('[cooling] restored previous channel profiles', flush=True)
                return
        raise RuntimeError(f'OpenLinkHub restore incomplete; saved assignments: {PENDING}')


def save_previous(settings, previous):
    PENDING.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temp = PENDING.with_suffix('.tmp')
    with open(temp, 'w', opener=lambda p, flags: os.open(p, flags, 0o600)) as f:
        json.dump(dict(settings=settings, previous=previous), f)
        f.flush()
        os.fsync(f.fileno())
    temp.replace(PENDING)


@contextmanager
def benchmark(settings):
    """Under the benchmark lock. Delay all I/O until the first pre-render idle wait."""
    if settings is None:
        yield None
        return
    started = saved = False

    def ensure():
        nonlocal started, saved
        if not started:
            # Never overwrite a pending restore with the temporary assignments.
            restore(settings)
            previous = snapshot(settings)
            if any(name != PROFILE for name in previous.values()):
                saved = True  # even a failed/timed-out POST may change hardware
                save_previous(settings, previous)
                for key, name in previous.items():
                    if name != PROFILE:
                        assign(settings, key, PROFILE)
        current = assignments(settings)
        if any(name != PROFILE for name in current.values()):
            raise RuntimeError('OpenLinkHub: Benchmark not active on all selected channels')
        if not started:
            started = True
            print(f'[cooling] {PROFILE} verified on {len(current)} channels', flush=True)

    try:
        yield ensure
    finally:
        if saved:
            restore(settings)


if __name__ == '__main__':
    # Also usable as the worker service's ExecStopPost after a hard kill.
    if sys.argv[1:] != ['--restore']:
        sys.exit('usage: bench_cooling.py --restore')
    if PENDING.exists():
        with socket.socket(socket.AF_UNIX) as lock:
            lock.bind(BENCHMARK_LOCK)
            restore(configuration())
