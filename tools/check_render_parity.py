#!/usr/bin/env python3
"""Compare tiny CPU and wavefront renders with a matching reference build."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from fnmatch import fnmatchcase
import math
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading

from check_cli_flags import check_tev_packets, run_tev_server
from check_sppm import render
from render_cases import cases, mix_scene, write_maps


SHUTTER_CASES = ('subsurface/', 'boundary-time/')
FEATURE_CONTROLS = ('geometry/loopsubdiv/', 'camera/realistic/', 'observatory/', 'ptex/', 'image/',
                    'patch-map/', 'wavelength-walk/')


def difference(expected, actual, width, height):
    """Identify the first unequal sample in file order, including signed zero."""
    if len(expected) != len(actual) or len(actual) != width * height * 12:
        raise ValueError('Mismatched frame sizes')
    if expected == actual:
        return None
    changed = sum(expected[i:i+12] != actual[i:i+12] for i in range(0, len(expected), 12))
    i = next(i for i in range(0, len(expected), 4) if expected[i:i+4] != actual[i:i+4])
    y, x = divmod(i // 12, width)
    channel = 'RGB'[i // 4 % 3]

    def value(image):
        f = struct.unpack_from('<f', image, i)[0]
        bits = struct.unpack_from('<I', image, i)[0]
        return f'{f:.9g} (0x{bits:08x})'

    return (f'{changed}/{width * height} pixels differ, first at ({x},{height - 1 - y}) '
            f'{channel}, expected {value(expected)}, got {value(actual)}')


def select(bank, patterns):
    selected = []
    remaining = set(patterns)
    for case in bank:
        matches = {pattern for pattern in patterns if fnmatchcase(case.name, pattern)}
        if matches or not patterns:
            selected.append(case)
        remaining -= matches
    if remaining:
        raise ValueError('Unknown case patterns: ' + ', '.join(sorted(remaining)))
    if not selected:
        raise ValueError('No cases selected')
    return selected


def material_choices(image, palette, probabilities):
    """Return one byte per hit after identifying its pure-material control."""
    if not palette or len(palette) != len(probabilities) or sum(probabilities) != 1:
        raise ValueError('Invalid mixture controls')
    if not image or len(image) % 12 or any(len(frame) != len(image) for frame in palette):
        raise ValueError('Mismatched mixture frame sizes')
    choices = bytearray()
    for i in range(0, len(image), 12):
        colors = [frame[i:i+12] for frame in palette]
        if len(set(colors)) != len(palette):
            raise ValueError('Coincident mixture controls')
        try:
            choices.append(colors.index(image[i:i+12]))
        except ValueError as err:
            raise ValueError(f'Not a pure material at sample {i // 12}') from err
    n = len(choices)
    counts = [choices.count(k) for k in range(len(palette))]
    for k, p in enumerate(probabilities):
        if not 0 <= p <= 1 or abs(counts[k] - n * p) > 6 * (n * p * (1 - p)) ** 0.5:
            raise ValueError(f'Unexpected mixture frequencies {counts} for {probabilities}')
    return choices


def tie_control(text, color):
    """Paint both overlapping surfaces the same color, preserving traversal."""
    for field in ('L', 'reflectance'):
        for original in ('1 0 0', '0 1 0'):
            text = text.replace(f'"rgb {field}" [{original}]', f'"rgb {field}" [{color}]')
    return text


def hit_mask(image):
    return ''.join('1' if max(pixel) > 0 else '0' for pixel in struct.iter_unpack('<fff', image))


def check_mask(image, expected):
    actual = hit_mask(image)
    if actual != expected:
        raise ValueError(f'Expected hit mask {expected}, got {actual}')


def check_feature_response(case, image, control, contrast):
    mismatch = difference(image, control, *case.size)
    if mismatch:
        raise ValueError(f'Equivalent scene: {mismatch}')
    if case.name.startswith('observatory/'):
        # Ignore roundoff and require a region of the image to change.
        changed = 0
        for a, b in zip(struct.iter_unpack('<3f', image), struct.iter_unpack('<3f', contrast),
                        strict=True):
            scale = max(1, *map(abs, a), *map(abs, b))
            changed += max(abs(x-y) for x, y in zip(a, b)) > 1e-3 * scale
        if changed * 1000 < math.prod(case.size):
            raise ValueError(f'Only {changed} pixels responded to the change')
    elif case.mask:
        if case.name.startswith('ptex/'):
            if image == contrast:
                raise ValueError('Changing face indices did not change the colors')
            if case.name.startswith('ptex/ply/'):
                # Reversing both palette and indices preserves a wrong face
                # permutation too. Check the quad and triangle independently.
                for data, expected in ((image, (1, 0)), (contrast, (0, 1))):
                    colors = tuple(struct.iter_unpack('<3f', data))
                    for rgb, channel in zip(colors, expected, strict=True):
                        if rgb[channel] <= max(rgb[1-channel], rgb[2], 0):
                            raise ValueError('Incorrect Ptex color for mixed PLY face')
        elif hit_mask(contrast) == case.mask:
            raise ValueError('Changing the boundary did not affect the hit mask')
    elif image == contrast:
        raise ValueError('Negative control had no effect')


def seed_groups(frames):
    """Group equal images in order, independent of RGB differences between ports."""
    groups = {}
    return [groups.setdefault(frame, len(groups)) for frame in frames]


def preview_pixels(packets, width, height):
    """Reconstruct a single-tile RGB preview in bottom-up PFM order."""
    try:
        check_tev_packets(packets, width, height)
        # The display protocol only sends channels whose contents changed.
        planes = {}
        for packet in packets[1:]:
            _, channel, payload = packet[2:].split(b'\0', 2)
            planes[channel] = payload[16:]  # Skip four int32 tile coordinates.
        return b''.join(planes[c][i:i + 4] for y in reversed(range(height))
                        for i in range(y * width * 4, (y + 1) * width * 4, 4)
                        for c in (b'R', b'G', b'B'))
    except (AssertionError, IndexError, KeyError, struct.error, ValueError) as err:
        raise ValueError(f'Invalid display preview: {err}') from err


def preview_replay(frame, exe, case):
    result = {'ready': threading.Event()}
    server = threading.Thread(target=run_tev_server, args=(*case.size, result), daemon=True)
    server.start()
    if not result['ready'].wait(5):
        raise ValueError('Display receiver did not start')
    flags = (*case.flags, '--display-server', f"127.0.0.1:{result['port']}")
    saved = frame(exe, 4, flags=flags)
    server.join(5)
    if server.is_alive() or 'error' in result:
        raise ValueError(f"Display receiver: {result.get('error', 'timed out')}")
    return saved, preview_pixels(result['packets'], *case.size)


def check_photon_boundary(edge, wide, narrow):
    # In one pass the two larger radii collect the same returned photons.
    # Doubling the radius divides indirect radiance by four. The smaller
    # radius excludes the patch and gives the camera contribution alone.
    for channel, a, b, direct in zip('RGB', *(struct.unpack('<3f', frame)
                                              for frame in (edge, wide, narrow))):
        if not (a > direct and math.isclose(a - direct, 4 * (b - direct), rel_tol=2e-5)):
            raise ValueError(f'{channel} at radius 1, 2 and 0.9999: {a}, {b}, {direct}')


def compare(case, reference, renderer, timeout, mode='rgb', seed_pairs=None):
    errors = []
    shutter = case.name.startswith(SHUTTER_CASES)
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / 'scene.pbrt'
        write_maps(root)
        for filename, data in case.files:
            (root / filename).write_bytes(data if isinstance(data, bytes) else data.encode('utf-8'))
        previous = {}
        for seed in case.seeds:
            def frame(exe, threads=1, scene=case.text, cli_seed=seed, flags=case.flags):
                source.write_text(scene, encoding='utf-8')
                return render(exe, root, threads, *case.size, seed=cli_seed,
                              flags=('--quiet', *flags), timeout=timeout,
                              allow_black=shutter and scene != case.control)

            def choices(exe, image):
                palette = [frame(exe, scene=mix_scene(f'NamedMaterial "{name}"'))
                           for name in ('ab', 'c', 'third')]
                return material_choices(image, palette, case.probabilities)

            def winner(exe, image):
                controls = [frame(exe, scene=tie_control(case.text, color))
                            for color in ('1 0 0', '0 1 0')]
                if controls[0] == controls[1] or image not in controls:
                    raise ValueError('Cannot identify winning surface from the two color controls')
                return ('red', 'green')[controls.index(image)]

            def check(stage, a, b):
                mismatch = difference(a, b, *case.size)
                if mismatch:
                    errors.append(f'{case.name} seed={seed} {stage}: {mismatch}')

            stage = 'reference'
            try:
                expected = frame(reference)
                if case.mask:
                    check_mask(expected, case.mask)
                stage = 'candidate'
                actual = frame(renderer)
                if case.mask:
                    check_mask(actual, case.mask)
                if mode == 'rgb':
                    check(stage, expected, actual)
                elif mode == 'hits':
                    check_mask(actual, hit_mask(expected))
                if case.name.startswith('tie/'):
                    stage = 'reference tie control'
                    original = winner(reference, expected)
                    stage = 'candidate tie control'
                    selected = winner(renderer, actual)
                    if original != selected:
                        raise ValueError(f'Expected {original} surface, got {selected}')
                results = ((reference, expected, 'reference'), (renderer, actual, 'candidate'))
                if case.name.startswith(('integrator/', 'measured/', 'mlt-chain/', 'lanczos/')):
                    for _, image, label in results:
                        stage = f'{label} integrator response'
                        if previous.get(label) == image:
                            raise ValueError('Identical output for different seeds')
                        previous[label] = image
                if case.replay:
                    for exe, image, label in results:
                        stage = f'{label} replay (4 threads)'
                        if case.name.startswith('preview/'):
                            stage = f'{label} display preview'
                            saved, preview = preview_replay(frame, exe, case)
                            check(stage, saved, preview)
                            check(f'{label} replay (4 threads)', image, saved)
                        else:
                            check(stage, image, frame(exe, 4))
                if (case.name.startswith(('integrator/ao/', 'integrator/sppm/')) and
                        '--force-diffuse' in case.flags):
                    other_flags = tuple(f for f in case.flags if f != '--force-diffuse')
                    effect = 'AO sampler sequence' if case.name.startswith('integrator/ao/') else 'photon response'
                    for exe, image, label in results:
                        stage = f'{label} {effect} control'
                        if image == frame(exe, flags=other_flags):
                            raise ValueError(f'--force-diffuse did not change the {effect}')
                if case.control:
                    group = case.name.partition('/')[0]
                    for exe, image, label in results:
                        if shutter:
                            # Require a lit endpoint and a black negative control
                            # even if both renderers lose time in exactly the same way.
                            stage = f'{label} {group} shutter control'
                            check(stage, frame(exe, scene=case.control), image)
                            stage = f'{label} {group} dark control'
                            check(stage, bytes(len(image)), frame(exe, scene=case.contrast))
                        elif group == 'filtering':
                            # A scene option overrides the CLI default. Check both
                            # directions independently on each executable.
                            plain = tuple(f for f in case.flags if f != '--disable-texture-filtering')
                            stage = f'{label} filtering disabled'
                            check(stage, image, frame(exe, scene=case.control))
                            check(stage, image, frame(exe, scene=case.control, flags=plain))
                            stage = f'{label} filtering restored'
                            enabled = frame(exe, scene=case.contrast)
                            check(stage, enabled, frame(exe, flags=plain))
                            if enabled == image:
                                raise ValueError('Disabling texture filtering did not affect the checkerboards')
                        elif case.name.startswith('photon-grid/') and case.contrast:
                            stage = f'{label} SPPM radius boundary'
                            check_photon_boundary(image, frame(exe, scene=case.control),
                                                  frame(exe, scene=case.contrast))
                        elif case.name.startswith('displacement/'):
                            stage = f'{label} unit-scale displacement'
                            check(stage, frame(exe, scene=case.control), image)
                            stage = f'{label} unsubdivided triangle'
                            check_mask(frame(exe, scene=case.contrast), '111')
                        elif case.name.startswith(FEATURE_CONTROLS) and case.contrast:
                            stage = f'{label} {group} feature control'
                            check_feature_response(case, image, frame(exe, scene=case.control),
                                                   frame(exe, scene=case.contrast))
                        elif case.contrast:
                            subject, what = {'nanovdb': ('NanoVDB', 'Density grid'),
                                             'cloud': ('cloud bounds', 'Cloud extinction'),
                                             'mix': ('mix footprint', 'Mix mask filtering'),
                                             'outer-scale': ('outer multiplier', 'Texture scaling'),
                                             'spectrum': ('spectrum', 'Spectrum'),
                                             'conductor': ('reflectance', 'Reflectance'),
                                             'terminal': ('final surface', 'Dispersion'),
                                             'integrator': ('AO mixture', 'Dispersion'),
                                             'invert': ('inversion', 'Inversion')}.get(group, ('texel', 'Texture'))
                            stage = f'{label} {subject} control'
                            check(stage, frame(exe, scene=case.control), image)
                            stage = f'{label} {subject} contrast'
                            if frame(exe, scene=case.contrast) == image:
                                raise ValueError(f'{what} does not affect the output')
                        elif case.name.startswith('photon-grid/'):
                            stage = f'{label} SPPM direct light control'
                            check(stage, frame(exe, scene=case.control), image)
                        elif case.name.startswith('shadow/quad/'):
                            stage = f'{label} triangle occluder control'
                            check(stage, frame(exe, scene=case.control), image)
                        elif case.name.startswith('sensor/'):
                            stage = f'{label} default vs explicit 6500 K'
                            check(stage, frame(exe, scene=case.control), image)
                        elif case.control_seed is None:
                            control = 'assembly control' if case.name.startswith('assembly/') else 'independent BVH control'
                            stage = f'{label} {control}'
                            check(stage, frame(exe, scene=case.control), image)
                        else:
                            stage = f'{label} scene vs CLI seed'
                            check(stage, frame(exe, scene=case.control, cli_seed=case.control_seed), image)
                if case.control_seed is not None and seed_pairs is not None:
                    seed_pairs.append((expected, actual))
                if case.probabilities:
                    stage = 'material choices'
                    selected = choices(renderer, actual)
                    original = choices(reference, expected)
                    count = sum(a != b for a, b in zip(original, selected, strict=True))
                    if count:
                        raise ValueError(f'{count}/{len(selected)} material choices differ')
            except (ValueError, OSError, subprocess.SubprocessError) as err:
                errors.append(f'{case.name} seed={seed} {stage}: {err}')
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('renderer', nargs='?', type=Path)
    parser.add_argument('--reference', type=Path, help='v4 or v4o executable with matching Float precision')
    parser.add_argument('--case', action='append', default=[], help='case name or shell glob (repeatable)')
    parser.add_argument('--fp64', action='store_true', help='use double-precision ray limits and extreme scales')
    projection = parser.add_mutually_exclusive_group()
    projection.add_argument('--material-choices', dest='mode', action='store_const', const='choices',
                            help='check mixed-material selection and replay independent of pure RGB differences')
    projection.add_argument('--tie-choices', dest='mode', action='store_const', const='ties',
                            help='compare the winning surface at equal depth using local color controls')
    projection.add_argument('--texel-controls', dest='mode', action='store_const', const='texels',
                            help='check channel selection, byte decoding and borders against independent controls')
    projection.add_argument('--hit-masks', dest='mode', action='store_const', const='hits',
                            help='check intersection masks and per-renderer BVH controls')
    projection.add_argument('--seed-behavior', dest='mode', action='store_const', const='seeds',
                            help='check equivalent seed directives and which outputs change together')
    parser.set_defaults(mode='rgb')
    parser.add_argument('--jobs', type=int, default=1, help='concurrent scenes (default: 1)')
    parser.add_argument('--timeout', type=int, default=60, help='timeout per render in seconds')
    parser.add_argument('--list', action='store_true', help='list selected cases and exit')
    args = parser.parse_args()
    try:
        bank = cases(args.fp64)
        if args.mode == 'choices':
            bank = (c for c in bank if c.probabilities)
        elif args.mode == 'ties':
            bank = (c for c in bank if c.name.startswith('tie/'))
        elif args.mode == 'texels':
            bank = (c for c in bank if c.contrast and
                    not c.name.startswith(('photon-grid/', 'displacement/', 'nanovdb/', 'cloud/',
                                           *SHUTTER_CASES, *FEATURE_CONTROLS)))
        elif args.mode == 'hits':
            bank = (c for c in bank if c.name.startswith(('edge/', 'slab/', 'instance/', 'curve/',
                                                          'shadow/', 'oblique/', 'emitter/')) or
                    (c.name.startswith(('displacement/', 'geometry/loopsubdiv/', 'camera/realistic/'))
                     and c.mask))
        elif args.mode == 'seeds':
            bank = (c for c in bank if c.control_seed is not None)
        bank = select(bank, args.case)
    except ValueError as err:
        parser.error(str(err))
    if args.list:
        for case in bank:
            print(case.name)
        return 0
    if not args.renderer or not args.reference:
        parser.error('renderer and --reference are required')
    if min(args.jobs, args.timeout) < 1:
        parser.error('--jobs and --timeout must be positive')
    if not args.renderer.is_file() or not args.reference.is_file():
        parser.error('renderer and reference must be files')
    if args.renderer.samefile(args.reference):
        parser.error('renderer and reference must be distinct executables')

    def run(case):
        pairs = []
        errors = compare(case, args.reference.resolve(), args.renderer.resolve(), args.timeout,
                         args.mode, pairs)
        return case.name, case.seed_key, errors, pairs

    failed = set()
    groups = {}
    with ThreadPoolExecutor(max_workers=args.jobs) as workers:
        for name, key, errors, pairs in workers.map(run, bank):
            for error in errors:
                print('FAIL', error, file=sys.stderr, flush=True)
            if errors:
                failed.add(name)
            if pairs:
                family = name.split('/')[1]
                groups.setdefault(family, []).extend((name, key, *pair) for pair in pairs)
    for family, entries in groups.items():
        names, keys, reference, actual = zip(*entries)
        expected = seed_groups(keys)
        for label, frames in (('reference', reference), ('candidate', actual)):
            groups_found = seed_groups(frames)
            if groups_found != expected:
                print(f'FAIL seed/{family}: expected groups {expected}, {label} groups '
                      f'{groups_found} for {names}', file=sys.stderr)
                failed.update(n for n, x, y in zip(names, expected, groups_found) if x != y)
    comparisons = sum(len(c.seeds) for c in bank)
    replays = sum(len(c.seeds) for c in bank if c.replay)
    metric = {'choices': 'material choices', 'hits': 'hit masks', 'seeds': 'seed behavior',
              'ties': 'equal-depth choices', 'texels': 'texel controls',
              'rgb': 'exact RGB'}[args.mode]
    checks = 'paired checks' if args.mode == 'texels' else 'reference comparisons'
    print(f'{len(bank)} cases, {comparisons} {checks} ({metric}), '
          f'{replays} replays per executable, {len(failed)} failed cases')
    return int(bool(failed))


if __name__ == '__main__':
    sys.exit(main())
